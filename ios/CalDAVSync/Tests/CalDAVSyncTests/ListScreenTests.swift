import Foundation
import Synchronization
import Testing
@testable import CalDAVSync

@Suite struct SortOrderTests {
	private func e(_ explicit: Int?, _ implied: Int?) -> ManualOrder.Entry { .init(explicit: explicit, implied: implied) }

	@Test func `実機と同じく、途中に挟んだ行と、ぶつかった次の行だけに値を付ける`() {
		// 819765685 の下に挟んだ行が 686、次の行が 687 になった(docs/modeling/16 の 4 節)。
		#expect(ManualOrder.renumber([e(819765685, 819765685), e(nil, 819766000), e(819765686, 819765686)]) == [1: 819765686, 2: 819765687])
	}

	@Test func `末尾に足しただけなら、何も付け直さない`() {
		#expect(ManualOrder.renumber([e(nil, 100), e(nil, 200), e(nil, 300)]) == [:])
		#expect(ManualOrder.renumber([e(5, 100), e(200, 200), e(300, 300)]) == [:])
	}

	@Test func `触らない末尾に届いてしまうなら、残りを 1 から振り直す`() {
		#expect(ManualOrder.renumber([e(100, 100), e(nil, 900), e(nil, 101)]) == [0: 1, 1: 2])
	}

	@Test func `後から値なしで足される項目より下に来る値は使わない`() {
		#expect(ManualOrder.renumber([e(500, 100), e(nil, 90)]) == [0: 1])
		#expect(ManualOrder.renumber([e(500, 100), e(400, 90)]) == [0: 1, 1: 2])
	}

	@Test func `同じ秒に続けて足しても、全体を振り直さない`() {
		#expect(ManualOrder.renumber([e(10, 10), e(100, 100), e(100, 100)]) == [1: 11])
	}

	@Test func `どんな並びでも、付け直した後は望んだ順になる`() {
		var random = SeededRandom(state: 7)
		for _ in 0 ..< 2000 {
			let entries = (0 ..< Int.random(in: 0 ... 7, using: &random)).map { _ in
				e(Bool.random(using: &random) ? Int.random(in: 1 ... 12, using: &random) : nil, Int.random(in: 0 ... 9, using: &random) == 0 ? nil : .random(in: 8 ... 20, using: &random))
			}
			let changes = ManualOrder.renumber(entries)
			let values = entries.indices.map { changes[$0] ?? entries[$0].value ?? .max }
			#expect(zip(values, values.dropFirst()).allSatisfy { $0 < $1 }, "\(entries) → \(values)")
		}
	}

	@Test func `作成日時を読む`() {
		#expect(TaskDocument(ics("a", "CREATED:20010102T000001Z")).sortEntry.implied == 86401)
		#expect(TaskDocument(ics("a", "CREATED:20010102")).sortEntry.implied == nil)
		#expect(TaskDocument(ics("a")).sortEntry.value == nil)
	}
}

private struct SeededRandom: RandomNumberGenerator {
	var state: UInt64
	mutating func next() -> UInt64 {
		state &+= 0x9E37_79B9_7F4A_7C15
		var z = state
		z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
		z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
		return z ^ (z >> 31)
	}
}

/// 表示の 2 秒を手で進める。
private final class Pause: Sendable {
	private let waiting = Mutex<[CheckedContinuation<Void, Never>]>([])
	var count: Int { waiting.withLock(\.count) }
	func sleep() async { await withCheckedContinuation { c in waiting.withLock { $0.append(c) } } }
	func finish() { for c in waiting.withLock({ let all = $0; $0 = []; return all }) { c.resume() } }
}

@MainActor @Suite struct ListModelTests {
	private let store: TaskStore
	private let model: ListModel
	private let pause = Pause()

	init() async throws {
		store = try TaskStore(path: ":memory:")
		try await store.replaceLists([TaskList(href: list, name: "Tasks")])
		let clock = Mutex(now), pause = pause
		model = ListModel(list: TaskList(href: list, name: "Tasks"), store: store, now: {
			clock.withLock { $0 += 10; return $0 }
		}, sleep: { _ in await pause.sleep() }, onEdit: {})
	}

	private func receive(_ name: String, _ lines: String..., etag: String = "1") async throws {
		try await store.apply([.changed(href: list + name, ServerCopy(text: ics(name, lines), etag: etag))], token: etag, present: nil, to: list)
	}
	private func titles() async throws -> [String] { try await store.rows(in: list).map(\.title) }
	private func href(_ title: String) throws -> String { try #require(model.rows.first { $0.title == title }).href }
	/// 末尾の改行は、文字とは別に押す。
	private func type(_ text: String) throws {
		let href = try #require(model.editing).href
		if text.hasSuffix("\n"), text.count > 1 { model[title: href] = String(text.dropLast()) }
		model[title: href] = text
	}
	private func settle() async { await model.waitUntilSaved(); await model.load() }

	@Test func `改行で保存して次の行を開き、空の行で改行すると終わる`() async throws {
		await model.load()
		model.addAtEnd()
		try type("A")
		try type("A\n")
		#expect(model.rows.map(\.title) == ["A", ""])
		#expect(model.focused == .title(try #require(model.editing).href))
		try type("B")
		model.submitTitle(try #require(model.editing).href)
		try type("\n")
		#expect(model.editing == nil)
		#expect(model.focused == nil)
		await settle()
		#expect(try await titles() == ["A", "B"])
		#expect(model.rows.map(\.title) == ["A", "B"])
	}

	@Test func `ボタンから書き始めるとき、空の新しい行があれば閉じずに使う`() async throws {
		await model.load()
		model.startNew()
		let first = try #require(model.editing).href
		model.startNew()
		#expect(model.editing?.href == first && model.focused == .title(first) && model.rows.count == 1)
		try type("A")
		model.startNew()
		#expect(model.rows.map(\.title) == ["A", ""] && model.editing?.href != first)
	}

	@Test func `次の行へ移った後に前の行の改行がもう一度届いても、次の行を閉じない`() async throws {
		await model.load()
		model.addAtEnd(); try type("A")
		let first = try #require(model.editing).href
		model.submitTitle(first)
		let second = try #require(model.editing).href
		model.submitTitle(first)
		#expect(second != first)
		#expect(model.editing?.href == second)
		#expect(model.focused == .title(second))
	}

	/// 前の行の入力欄に、1 文字ずつ届いた形。
	private func keep(typing text: String, in href: String, before: String, after: String = "") {
		for end in text.indices { model[title: href] = before + text[...end] + after }
	}

	@Test func `入力欄が移る前に前の行へ届いた文字は、次の行の題名になる`() async throws {
		await model.load()
		model.addAtEnd(); try type("A")
		let first = try #require(model.editing).href
		keep(typing: "\nBravo\nCh", in: first, before: "A")
		#expect(model.rows.count == 3 && model.editing?.title == "Ch")
		// 入力欄が移ると、前の行は元の題名に戻り、続きは次の行に届く。
		model[title: first] = "A"
		try type("Charlie")
		model[title: first] = "A\nBravo\nCh"
		model.focus(nil)
		await settle()
		#expect(try await titles() == ["A", "Bravo", "Charlie"])
		#expect(model.rows.map(\.title) == ["A", "Bravo", "Charlie"])
	}

	@Test func `入力欄が移る前でも、消した文字は残さず、空の行の改行で終わる`() async throws {
		await model.load()
		model.addAtEnd(); try type("A")
		let first = try #require(model.editing).href
		keep(typing: "\nBx", in: first, before: "A")
		model[title: first] = "A\nB"
		#expect(model.editing?.title == "B")
		keep(typing: "\n\n", in: first, before: "A\nB")
		#expect(model.editing == nil)
		keep(typing: "C", in: first, before: "A\nB\n\n")
		await settle()
		#expect(try await titles() == ["A", "B"])
	}

	@Test func `題名の途中で改行した後に届いた文字も、次の行の題名になる`() async throws {
		try await receive("a.ics", "SUMMARY:Alpha")
		await model.load()
		model.focus(.title(list + "a.ics"))
		keep(typing: "\nBravo", in: list + "a.ics", before: "Al", after: "pha")
		model.focus(nil)
		await settle()
		#expect(try await titles() == ["Alpha", "Bravo"])
	}

	@Test func `途中の行で改行すると、題名を分けずにすぐ下へ挟む`() async throws {
		await model.load()
		model.addAtEnd(); try type("A\n"); try type("C\n"); model.focus(nil)
		model.focus(.title(try href("A")))
		let href = try #require(model.editing).href
		model[title: href] = "\nA"
		try type("B")
		model.focus(nil)
		await settle()
		#expect(try await titles() == ["A", "B", "C"])
		#expect(model.rows.map(\.title) == ["A", "B", "C"])
	}

	@Test func `何も変えずに終えたら、何も保存しない`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		model.focus(.title(try href("A")))
		model.focus(nil)
		model.addAtEnd()
		model.addAtEnd()
		await settle()
		#expect(try await store.pendingHrefs(in: list).isEmpty)
		#expect(try await titles() == ["A"])
	}

	@Test func `貼り付けた文字の改行は、空白にする`() async throws {
		await model.load()
		model.addAtEnd()
		try type("A\nB")
		#expect(model.editing?.title == "A B")
	}

	@Test func `詳細を開いている間に届いた変更と、保存した変更を合わせる`() async throws {
		try await receive("a", "SUMMARY:Alpha")
		await settle()
		let opened = try #require(model.rows.first)
		var details = opened.details
		details.priority = .high
		details.due = Due(day: now)
		try await receive("a", "SUMMARY:Alpha-server", etag: "2")
		model.save(details, for: opened, in: list)
		#expect(model.rows.first?.priority == .high)
		await settle()
		let row = try #require(model.rows.first)
		#expect((row.title, row.priority, row.due) == ("Alpha-server", .high, details.due))
		#expect(!row.hasConflict)
	}

	@Test func `題名を空にすると消し、取り消すと同じ URL に戻す`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		model.focus(.title(list + "a.ics"))
		try type("")
		model.focus(nil)
		await settle()
		#expect(model.rows.isEmpty)
		#expect(model.undo == .deletion(list + "a.ics"))
		model.performUndo()
		await settle()
		#expect(model.rows.map(\.href) == [list + "a.ics"])
		#expect(try await titles() == ["A"])
	}

	@Test(arguments: ["DESCRIPTION:メモ", "DUE;VALUE=DATE:20270101", "PRIORITY:1", "RRULE:FREQ=DAILY"])
	func `中身のある項目は、題名を空にしても消さず、元の題名に戻す`(_ line: String) async throws {
		try await receive("a.ics", "SUMMARY:A", line)
		await model.load()
		model.focus(.title(list + "a.ics"))
		try type(" ")
		model.focus(nil)
		await settle()
		#expect(try await titles() == ["A"])
		#expect(model.undo == nil)
	}

	@Test func `完了した行は、最後の完了から時間を置いてまとめて消える`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		try await receive("b.ics", "SUMMARY:B", etag: "2")
		await model.load()
		model.toggleCompletion(list + "a.ics")
		await settle()
		// 保存は待たない。表示だけが残る。
		#expect(try await store.pendingHrefs(in: list) == [list + "a.ics"])
		#expect(model.rows.map(\.isCompleted) == [true, false])
		while pause.count < 1 { await Task.yield() }
		model.toggleCompletion(list + "b.ics")
		await settle()
		while pause.count < 2 { await Task.yield() }
		#expect(model.rows.count == 2)
		pause.finish()
		while !model.rows.isEmpty { await Task.yield() }
		model.performUndo()
		await settle()
		#expect(model.rows.map(\.title) == ["B"])
		#expect(try await store.rows(in: list).map(\.isCompleted) == [true, false])
	}

	@Test func `次の回を決められない繰り返しの完了は断り、画面も変えない`() async throws {
		try await receive("a.ics", "SUMMARY:A", "RRULE:FREQ=DAILY")
		await model.load()
		model.toggleCompletion(list + "a.ics")
		#expect(model.problem == .recurringCompletionUnsupported)
		#expect(model.undo == nil)
		#expect(model.rows.map(\.isCompleted) == [false])
	}

	@Test func `繰り返しを完了すると行は次の回になって残り、取り消すと控えも消えて元の回に戻る`() async throws {
		try await receive("a.ics", "SUMMARY:A", "DTSTART;VALUE=DATE:20270101", "DUE;VALUE=DATE:20270101", "RRULE:FREQ=DAILY")
		await model.load()
		let due = try #require(model.rows[0].due)
		model.toggleCompletion(list + "a.ics")
		// 保存を待たずに次の回を見せる。
		#expect(model.rows.map(\.isCompleted) == [false])
		#expect(try #require(model.rows[0].due).date > due.date)
		await settle()
		#expect(try await store.rows(in: list).map(\.isCompleted).sorted { !$0 && $1 } == [false, true])
		#expect(try await store.pendingHrefs(in: list).count == 2)
		#expect(model.rows.count == 1)

		// 取り消すまでに他の端末が変えた題名は残る。
		try await store.edit(list + "a.ics") { $0.setTitle("B", now: now) }
		model.performUndo()
		await settle()
		#expect(model.rows.map(\.title) == ["B"])
		#expect(model.rows[0].due == due)
		#expect(try await store.rows(in: list).count == 1)
	}

	@Test func `続けて 2 回完了したら、取り消しで戻るのは最後の 1 回だけ`() async throws {
		try await receive("a.ics", "SUMMARY:A", "DTSTART;VALUE=DATE:20270101", "DUE;VALUE=DATE:20270101", "RRULE:FREQ=DAILY")
		await model.load()
		model.toggleCompletion(list + "a.ics")
		let second = model.rows[0].due
		model.toggleCompletion(list + "a.ics")
		model.performUndo()
		await settle()
		#expect(model.rows.map(\.due) == [second])
		#expect(try await store.rows(in: list).count == 2)
	}

	@Test func `取り消しを閉じた後に、終わった行を戻しても、前の完了までは取り消さない`() async throws {
		try await receive("a.ics", "SUMMARY:A", "DTSTART;VALUE=DATE:20270101", "DUE;VALUE=DATE:20270101", "RRULE:FREQ=DAILY;COUNT=2")
		await model.load()
		model.toggleCompletion(list + "a.ics")
		await settle()
		model.dismissUndo()
		let second = model.rows[0].due
		// 編集している間に、他の端末が最後の回を終えた。
		model.focus(.title(list + "a.ics"))
		try await store.complete(list + "a.ics", now: now)
		await model.load()
		#expect(model.rows.map(\.isCompleted) == [true])
		model.toggleCompletion(list + "a.ics")
		await settle()
		#expect(model.rows.map(\.due) == [second])
		#expect(try await store.rows(in: list).count == 2)
	}

	@Test func `他の端末が最後の回まで終えていても、取り消すと未完了で戻る`() async throws {
		try await receive("a.ics", "SUMMARY:A", "DTSTART;VALUE=DATE:20270101", "DUE;VALUE=DATE:20270101", "RRULE:FREQ=DAILY;COUNT=2")
		await model.load()
		let first = model.rows[0].due
		model.toggleCompletion(list + "a.ics")
		await settle()
		try await store.complete(list + "a.ics", now: now)
		model.performUndo()
		await settle()
		let rows = try await store.rows(in: list)
		#expect(rows.map(\.due) == [first])
		#expect(rows.map(\.isCompleted) == [false])
	}

	@Test func `完了を断っても、前の削除は取り消せる`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		try await receive("b.ics", "SUMMARY:B", "RRULE:FREQ=DAILY")
		await model.load()
		model.delete(list + "a.ics")
		model.toggleCompletion(list + "b.ics")
		await settle()
		#expect(model.undo == .deletion(list + "a.ics"))
	}

	@Test func `画面に出した後で決められない内容が届いていたら、保存の失敗ではなく断ったと知らせる`() async throws {
		try await receive("a.ics", "SUMMARY:A", "DTSTART;VALUE=DATE:20270101", "DUE;VALUE=DATE:20270101", "RRULE:FREQ=DAILY")
		await model.load()
		try await store.edit(list + "a.ics") { $0.replace(["RRULE"], with: [.init("RRULE:FREQ=YEARLY;BYWEEKNO=20")]) }
		model.toggleCompletion(list + "a.ics")
		await settle()
		#expect(model.problem == .recurringCompletionUnsupported)
		#expect(model.undo == nil)
		#expect(try await store.rows(in: list).map(\.isCompleted) == [false])
	}

	@Test func `最後の回の完了は、残りの行と同じく消えて、取り消せる`() async throws {
		try await receive("a.ics", "SUMMARY:A", "DTSTART;VALUE=DATE:20270101", "DUE;VALUE=DATE:20270101", "RRULE:FREQ=DAILY;COUNT=1")
		await model.load()
		model.toggleCompletion(list + "a.ics")
		#expect(model.rows.map(\.isCompleted) == [true])
		model.performUndo()
		await settle()
		#expect(try await store.rows(in: list).map(\.isCompleted) == [false])
	}

	@Test func `書きかけのまま消して取り消すと、書いたメモも戻る`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		model.focus(.title(list + "a.ics"))
		model.focus(.notes(list + "a.ics"))
		model[notes: list + "a.ics"] = "1 行目\n2 行目"
		model.delete(list + "a.ics")
		await settle()
		#expect(model.rows.isEmpty)
		model.performUndo()
		await settle()
		#expect(model.rows.map(\.notes) == ["1 行目\n2 行目"])
	}

	@Test func `編集中に届いた変更は、入力も行の位置も変えず、確定したら合わせる`() async throws {
		try await receive("a.ics", "SUMMARY:A", "X-APPLE-SORT-ORDER:1")
		try await receive("b.ics", "SUMMARY:B", "X-APPLE-SORT-ORDER:2", etag: "2")
		await model.load()
		model.focus(.title(list + "a.ics"))
		try type("端末")
		try await receive("a.ics", "SUMMARY:サーバー", "DESCRIPTION:メモ", "X-APPLE-SORT-ORDER:9", etag: "3")
		await settle()
		#expect(model.rows.map(\.href) == [list + "a.ics", list + "b.ics"])
		#expect(model[title: list + "a.ics"] == "端末")
		model.focus(nil)
		await settle()
		#expect(model.rows.map(\.title) == ["B", "端末"])
		#expect(model.rows[1].notes == "メモ")
		#expect(model.rows[1].hasConflict)
		let conflicts = await model.conflicts(for: list + "a.ics")
		#expect(conflicts.map(\.summary) == [.title("サーバー")])
		model.resolve(try #require(conflicts.first), useAlternative: true)
		await settle()
		#expect(model.rows.map(\.title) == ["B", "サーバー"])
		#expect(!model.rows[1].hasConflict)
	}

	@Test func `端末で変えていなければ、確定したときにサーバーの題名を出す`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		model.focus(.title(list + "a.ics"))
		try await receive("a.ics", "SUMMARY:サーバー", etag: "2")
		await settle()
		model.focus(nil)
		await settle()
		#expect(model.rows.map(\.title) == ["サーバー"])
		#expect(try await store.pendingHrefs(in: list).isEmpty)
	}

	@Test func `編集中に他の端末で消されても、書いた内容を残す`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		model.focus(.title(list + "a.ics"))
		try type("書き直した")
		try await store.apply([.removed(href: list + "a.ics")], token: "2", present: nil, to: list)
		await settle()
		#expect(model.rows.count == 1)
		model.focus(nil)
		await settle()
		#expect(try await titles() == ["書き直した"])
	}

	@Test func `続けて同じ行を直しても、自分どうしの競合にしない`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		for text in ["B", "C", "D"] {
			model.focus(.title(list + "a.ics"))
			try type(text)
			model.focus(nil)
		}
		await settle()
		#expect(try await titles() == ["D"])
		#expect(model.rows.map(\.hasConflict) == [false])
	}

	@Test func `入力の途中で終了しても、開き直すと続きから書ける`() async throws {
		await model.load()
		model.addAtEnd(); try type("A\n"); try type("書きか")
		await model.waitUntilSaved()
		let next = ListModel(list: model.list, store: store, onEdit: {})
		await next.load()
		#expect(next.rows.map { next[title: $0.href] } == ["A", "書きか"])
		#expect(next.focused == .title(try #require(next.editing).href))
		next.focus(nil)
		await next.waitUntilSaved()
		#expect(try await titles() == ["A", "書きか"])
		#expect(try await store.draft(in: list) == nil)
	}

	@Test func `前からある行の書きかけは、開き直しても元の位置に出す`() async throws {
		await model.load()
		model.addAtEnd(); try type("A\n"); try type("B")
		model.focus(nil)
		await settle()
		model.focus(.title(try #require(model.rows.first).href)); try type("A2")
		await model.waitUntilSaved()
		let next = ListModel(list: model.list, store: store, onEdit: {})
		await next.load()
		#expect(next.rows.map { next[title: $0.href] } == ["A2", "B"])
	}

	@Test func `リストがサーバーから消えても、書きかけを残す`() async throws {
		await model.load()
		model.addAtEnd(); try type("A")
		await model.waitUntilSaved()
		try await store.replaceLists([])
		#expect(try await store.lists().map(\.isMissing) == [true])
		model.focus(nil)
		await settle()
		#expect(try await titles() == ["A"])
		#expect(model.problem == nil)
	}

	@Test func `削除の保存が終わる前に完了したら、取り消せるのは完了`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		try await receive("b.ics", "SUMMARY:B", etag: "2")
		try await receive("c.ics", "SUMMARY:C", etag: "3")
		await model.load()
		model.focus(.title(list + "a.ics")); try type("")
		model.focus(nil)
		model.delete(list + "b.ics")
		model.toggleCompletion(list + "c.ics")
		await settle()
		#expect(model.undo == .completion(list + "c.ics"))
	}

	@Test(arguments: [true, false])
	func `題名を空にした行をすぐ消しても完了しても、取り消すと元に戻る`(deletes: Bool) async throws {
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		model.focus(.title(list + "a.ics")); try type("")
		if deletes { model.delete(list + "a.ics") } else { model.toggleCompletion(list + "a.ics") }
		await settle()
		#expect(model.undo == .deletion(list + "a.ics"))
		model.performUndo()
		await settle()
		#expect(try await store.rows(in: list).map(\.title) == ["A"])
	}

	@Test func `選んだ文字の上で改行しても、次の行へ進む`() async throws {
		try await receive("a.ics", "SUMMARY:ABC")
		await model.load()
		model.focus(.title(list + "a.ics"))
		model[title: list + "a.ics"] = "A\nC"
		#expect(model.rows.map(\.title) == ["ABC", ""])
	}

	@Test func `1 文字を改行入りの文字に貼り替えても、改行の操作とみなさない`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		model.focus(.title(list + "a.ics"))
		model[title: list + "a.ics"] = "B\n"
		#expect(model.editing?.title == "B ")
	}

	@Test func `空の新しい行の下へ動かしても、先頭に飛ばさない`() async throws {
		await model.load()
		model.addAtEnd(); try type("A\n"); try type("B\n"); try type("C"); model.focus(nil)
		model.focus(.title(try href("A"))); model.submitTitle(try href("A"))
		model.move(try href("C"), after: try #require(model.editing).href)
		await settle()
		#expect(model.rows.map(\.title) == ["A", "C", "B"])
		#expect(try await titles() == ["A", "C", "B"])
	}

	@Test func `編集中に読み取り専用になったら、書いた分を残して編集を終える`() async throws {
		await model.load()
		model.addAtEnd(); try type("A")
		model.update(TaskList(href: list, name: "Tasks", isWritable: false))
		#expect(model.editing == nil)
		model.addAtEnd()
		#expect(model.editing == nil)
		await settle()
		#expect(try await titles() == ["A"])
	}

	@Test func `並べ替えると、その順で保存する`() async throws {
		await model.load()
		model.addAtEnd(); try type("A\n"); try type("B\n"); try type("C"); model.focus(nil)
		model.move(try href("C"), after: nil)
		await settle()
		#expect(try await titles() == ["C", "A", "B"])
		model.move(try href("C"), after: try href("A"))
		#expect(model.rows.map(\.title) == ["A", "C", "B"])
		await settle()
		#expect(try await titles() == ["A", "C", "B"])
	}

	@Test func `読み取り専用のリストでは、何も変えられない`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		var shared = TaskList(href: list, name: "共有")
		shared.isWritable = false
		let model = ListModel(list: shared, store: store, onEdit: {})
		await model.load()
		model.focus(.title(list + "a.ics")); model.addAtEnd(); model.toggleCompletion(list + "a.ics"); model.delete(list + "a.ics")
		await model.waitUntilSaved()
		#expect(model.editing == nil)
		#expect(try await store.pendingHrefs(in: list).isEmpty)
	}

	@Test func `行のボタンで変えた日時は、題名と一緒に確定し、途中で終了しても残る`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		let a = list + "a.ics"
		model.focus(.title(a))
		model.change(a) { $0.due = Due(day: now) }
		model.change(a) { $0.rule = RepeatRule(.weekly) }
		try type("B")
		#expect(model.editing?.details.due == Due(day: now) && model.focused == .title(a))
		await model.waitUntilSaved()
		#expect(try await store.draft(in: list) == model.editing)
		model.focus(nil)
		#expect(model.rows[0].due == Due(day: now) && model.rows[0].rule == RepeatRule(.weekly) && model.rows[0].title == "B")
		await settle()
		#expect(try await store.rows(in: list) == model.rows)
	}

	@Test func `ボタンができる前の下書きも読める`() throws {
		let old = #"{"href":"/a.ics","list":"/","title":"A","notes":""}"#
		#expect(try JSONDecoder().decode(Draft.self, from: Data(old.utf8)).title == "A")
	}

	@Test func `題名のない新しい行は日付を選んでも捨て、続きの画面で保存すれば残す`() async throws {
		await model.load()
		model.addAtEnd()
		var href = try #require(model.editing).href
		model.change(href) { $0.due = Due(day: now) }
		model.focus(nil)
		await settle()
		#expect(model.rows.isEmpty)
		#expect(try await titles().isEmpty)

		model.addAtEnd()
		href = try #require(model.editing).href
		model.change(href) { $0.due = Due(day: now) }
		let row = try #require(model.finishEditing(href))
		#expect(model.rows.isEmpty && row.due == Due(day: now))
		var details = row.details
		details.title = "新規"
		model.save(details, for: row, in: list)
		await settle()
		#expect(model.rows.map(\.title) == ["新規"] && model.rows[0].due == Due(day: now))
	}

	@Test func `途中に開いた題名のない行を続きの画面で保存したら、その位置に残す`() async throws {
		try await receive("a.ics", "SUMMARY:A\r\nX-APPLE-SORT-ORDER:1")
		try await receive("b.ics", "SUMMARY:B\r\nX-APPLE-SORT-ORDER:2")
		await model.load()
		model.focus(.title(list + "a.ics"))
		model.submitTitle(list + "a.ics")
		let href = try #require(model.editing).href, row = try #require(model.finishEditing(href))
		var details = row.details
		(details.title, details.due) = ("新規", Due(day: now))
		model.save(details, for: row, in: list)
		#expect(model.rows.map(\.title) == ["A", "新規", "B"] && model.editing == nil && model.focused == nil)
		await settle()
		#expect(model.rows.map(\.title) == ["A", "新規", "B"] && model.rows[1].due == Due(day: now))
	}

	@Test func `題名を空にして続きの画面を開いても、項目を消さない`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		model.focus(.title(list + "a.ics"))
		model[title: list + "a.ics"] = ""
		#expect(model.finishEditing(list + "a.ics")?.title == "A")
		await settle()
		#expect(try await titles() == ["A"] && model.undo == nil)
	}

	@Test func `ボタンで日時を変えた後に題名を空にしたら、元の題名に戻す`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		model.focus(.title(list + "a.ics"))
		model[title: list + "a.ics"] = "書きかけ"
		model.change(list + "a.ics") { $0.due = Due(day: now) }
		model[title: list + "a.ics"] = ""
		model.focus(nil)
		await settle()
		#expect(model.rows.map(\.title) == ["A"] && model.rows[0].due == Due(day: now))
	}

	@Test func `ボタンで選んだものを元に戻したら、何も保存しない`() async throws {
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		let text = model.rows[0].text
		model.focus(.title(list + "a.ics"))
		model.change(list + "a.ics") { $0.due = Due(day: now) }
		model.change(list + "a.ics") { $0.due = nil }
		model.focus(nil)
		await settle()
		#expect(model.rows[0].text == text)
	}

	@Test func `現在地を調べている間に編集を終えても、分かった場所を付ける`() async throws {
		let href = list + "a.ics"
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		let (answers, answer) = AsyncStream.makeStream(of: Place.self)
		model.focus(.title(href))
		model.locate(href) {
			for await place in answers { return place }
			return nil
		}
		model.focus(nil)
		#expect(model.isLocating(href))
		answer.yield(station)
		while model.isLocating(href) { await Task.yield() }
		await settle()
		#expect(model.rows[0].place == .alert(at: station, leaving: false))

		model.locate(href) { nil }
		while model.isLocating(href) { await Task.yield() }
		#expect(model.hasFailedToLocate)

		// 消した項目のことは知らせない。
		model.hasFailedToLocate = false
		model.locate(href) { nil }
		model.delete(href)
		while model.isLocating(href) { await Task.yield() }
		#expect(!model.hasFailedToLocate)
	}

	@Test(arguments: [true, false]) func `現在地を調べている間に別の場所を選んだら、現在地で上書きしない`(inDetails: Bool) async throws {
		let href = list + "a.ics"
		try await receive("a.ics", "SUMMARY:A")
		await model.load()
		let (answers, answer) = AsyncStream.makeStream(of: Place.self), (ended, end) = AsyncStream.makeStream(of: Void.self)
		model.focus(.title(href))
		model.locate(href) {
			// 取り消しに応じず、後から答える。
			let found = await Task.detached { () -> Place? in
				for await place in answers { return place }
				return nil
			}.value
			end.yield()
			return found
		}
		// 編集を終えて開き直しても、取り消せる。
		model.focus(nil)
		if inDetails {
			let row = model.rows[0]
			var details = row.details
			details.place = .enterCar
			model.save(details, for: row, in: list)
		} else {
			model.focus(.title(href))
			model.stopLocating(href)
			model.change(href) { $0.place = .enterCar }
			model.focus(nil)
		}
		#expect(!model.isLocating(href))
		answer.yield(station)
		for await _ in ended { break }
		await settle()
		#expect(model.rows[0].place == .enterCar && !model.hasFailedToLocate)
	}

	@Test func `続きの画面の保存は、その間に開いた別の行に触れない`() async throws {
		await model.load()
		model.addAtEnd()
		var href = try #require(model.editing).href
		let row = try #require(model.finishEditing(href))
		model.startNew()
		href = try #require(model.editing).href
		var details = row.details
		details.title = "新規"
		model.save(details, for: row, in: list)
		await settle()
		#expect(model.editing?.href == href && model.focused == .title(href))
		#expect(try await titles() == ["新規"])
	}

	private var station: Place { Place(title: "東京駅", address: "", latitude: 35.68, longitude: 139.77) }

	@Test func `届いた変更を、開いている画面にすぐ出す`() async throws {
		let running = Task { await model.run() }
		while !model.isLoaded { await Task.yield() }
		try await receive("a.ics", "SUMMARY:A")
		while model.rows.isEmpty { await Task.yield() }
		#expect(model.rows.map(\.title) == ["A"])
		running.cancel()
	}
}
