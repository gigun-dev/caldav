import Foundation
import Testing
@testable import CalDAVSync

private let href = list + "a.ics"
private let timed = ["SUMMARY:A", "DTSTART;TZID=Asia/Tokyo:20261228T170000", "DUE;TZID=Asia/Tokyo:20261228T170000"]
private func alarm(_ id: String, _ time: String = "20261228T080000Z", _ more: String...) -> [String] {
	["BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER;VALUE=DATE-TIME:\(time)"] + (id.isEmpty ? [] : ["UID:\(id)"]) + more + ["END:VALARM"]
}
/// 17:00 の通知を 18:05 に知らせ直すことにしたもの。
private let snoozed = alarm("o", "20261228T080000Z", "ACKNOWLEDGED:20261228T080500Z") + alarm("s", "20261228T090500Z", "RELATED-TO;RELTYPE=SNOOZE:o")

private func makeStore(_ text: String, isWritable: Bool = true) async throws -> TaskStore {
	let store = try TaskStore(path: ":memory:")
	try await store.replaceLists([TaskList(href: list, name: "T", isWritable: isWritable)])
	try await store.restore(href, text: text, in: list)
	return store
}
private func document(_ store: TaskStore) async throws -> TaskDocument { TaskDocument(try #require(try await store.item(href)?.current)) }
private func plan(_ store: TaskStore, at now: String) async throws -> [PlannedAlert] { try await AlertPlanner(store: store).plan(now: date(now), device: tokyo).alerts }
private func value(_ alarm: [TaskDocument.Line], _ name: String) -> String? { alarm.first { $0.name == name }?.value }

@Suite struct SnoozeTests {
	/// 純正の `REMSnoozeTimeUtils` の規則に、日本語の時刻(5・13・19 時)を入れた答え。
	@Test(arguments: [
		("000000", Snooze.morning), ("034000", .morning), ("034100", .afternoon), ("050000", .afternoon), ("114000", .afternoon), ("114100", .evening),
		("133200", .evening), ("174000", .evening), ("174100", .tomorrowMorning), ("235900", .tomorrowMorning),
	]) func `次の区切りの時刻まで 80 分なければ、その次を出す`(time: String, clock: Snooze) {
		#expect(Snooze.choices(ringing: date("20261228T" + time), due: nil, device: tokyo) == [.hour, clock, .day])
	}

	@Test func `来週末は、期日が土日のときだけ出す`() {
		func choices(_ line: String) -> [Snooze] { Snooze.choices(ringing: date("20261228T120000"), due: Due(.init(line), device: tokyo), device: tokyo) }
		#expect(choices("DUE:20261227T170000") == [.hour, .evening, .day, .week] && choices("DUE;VALUE=DATE:20261226") == [.hour, .evening, .day, .week])
		#expect(choices("DUE:20261228T170000") == [.hour, .evening, .day])
	}

	@Test func `選択肢の組は、すべて前もって用意してある`() {
		for hour in 0 ..< 24 { for due in ["20261227T170000", "20261228T170000"] { for rings in [true, false] {
			#expect(Snooze.menus.contains(Snooze.choices(ringing: rings ? date("20261228T000000").addingTimeInterval(Double(hour) * 3600) : nil, due: Due(.init("DUE:" + due), device: tokyo), device: tokyo)))
		} } }
	}

	@Test func `知らせ直す時刻`() {
		let due = Due(.init("DUE:20261227T133200"), device: tokyo)
		func next(_ choice: Snooze, _ now: String, _ due: Due?) -> Date { choice.date(now: date(now), due: due, device: tokyo) }
		#expect(next(.hour, "20261227T133220", due) == date("20261227T143220"))
		#expect(next(.evening, "20261227T183000", due) == date("20261227T190000"))
		// 書いてある時刻を過ぎてから押した。
		#expect(next(.evening, "20261227T203000", due) == date("20261228T190000"))
		#expect(next(.tomorrowMorning, "20261227T203000", due) == date("20261228T050000"))
		#expect(next(.day, "20261227T140000", due) == date("20261228T133200") && next(.week, "20261227T140000", due) == date("20270103T133200"))
		// 期日より前に鳴ったもの、何日も過ぎてから押したもの。
		#expect(next(.day, "20261226T140000", due) == date("20261228T133200") && next(.day, "20261229T150000", due) == date("20261230T133200"))
		#expect(next(.day, "20261228T133200", due) == date("20261229T133200") && next(.week, "20270103T133200", due) == date("20270110T133200"))
		// 期日がないか、日付だけ。
		#expect(next(.day, "20261227T140000", nil) == date("20261228T140000"))
		#expect(next(.day, "20261227T140000", Due(.init("DUE;VALUE=DATE:20261227"), device: tokyo)) == date("20261228T140000"))
	}

	@Test func `夏時間に変わる日も、期日と同じ時刻に知らせる`() {
		let newYork = TimeZone(identifier: "America/New_York")!, due = Due(.init("DUE:20270313T090000"), device: newYork)
		#expect(Snooze.day.date(now: date("20270313T100000", newYork), due: due, device: newYork) == date("20270314T090000", newYork))
	}

	@Test func `元の通知を確認済みにし、期日を変えずに、知らせ直す通知を足す`() async throws {
		let store = try await makeStore(ics("a", timed + alarm("o")))
		let rung = try #require(try await plan(store, at: "20261228T160000").first)
		#expect(rung.snoozes == [.hour, .evening, .day])
		try await store.snooze(try #require(AlertTarget(rung.info, device: tokyo)), .hour, now: date("20261228T170500"), device: tokyo)
		let saved = try await document(store), alarms = saved.alarms
		#expect(alarms.count == 2 && saved.value("DUE") == "20261228T170000")
		#expect(value(alarms[0], "UID") == "o" && value(alarms[0], "ACKNOWLEDGED") == "20261228T080500Z")
		#expect(alarms[1].contains { $0.logical == "RELATED-TO;RELTYPE=SNOOZE:o" } && alarms[1].contains { $0.logical == "TRIGGER;VALUE=DATE-TIME:20261228T090500Z" })
		let next = try await plan(store, at: "20261228T170500")
		#expect(next.count == 1 && next[0].date == date("20261228T180500") && next[0].body == "今日 17:00" && next[0].level == .urgent)

		// もう一度後にすると、足した通知を入れ替え、元の通知を指し続ける(RFC 9074 §7.2 の例)。
		try await store.snooze(try #require(AlertTarget(next[0].info, device: tokyo)), .evening, now: date("20261228T180600"), device: tokyo)
		let again = try await document(store).alarms
		#expect(again.count == 2 && value(again[0], "ACKNOWLEDGED") == "20261228T090600Z" && again[1].snoozedID == "o")
		#expect(value(again[1], "TRIGGER") == "20261228T100000Z" && value(again[1], "UID") != value(alarms[1], "UID"))
	}

	@Test func `番号のない通知には番号を付け、消えた通知でも知らせ直す`() async throws {
		let store = try await makeStore(ics("a", timed + alarm("")))
		let rung = try #require(try await plan(store, at: "20261228T160000").first), target = try #require(AlertTarget(rung.info, device: tokyo))
		try await store.snooze(target, .hour, now: date("20261228T170500"), device: tokyo)
		let alarms = try await document(store).alarms
		#expect(alarms.count == 2 && alarms[0].alarmID != nil && alarms[1].snoozedID == alarms[0].alarmID)
		let gone = try await makeStore(ics("a", timed))
		try await gone.snooze(target, .hour, now: date("20261228T170500"), device: tokyo)
		#expect(try await plan(gone, at: "20261228T170500").map(\.date) == [date("20261228T180500")])
	}

	@Test func `済ませたか期日が変わったもの、書けないリストのものは、後にしない`() async throws {
		let target = try #require(AlertTarget(["kind": "task", "href": href, "list": list, "start": date("20261228T170000").timeIntervalSinceReferenceDate, "alarm": "o"], device: tokyo))
		for (text, isWritable) in [(ics("a", timed + ["STATUS:COMPLETED"] + alarm("o")), true), (ics("a", ["DUE;TZID=Asia/Tokyo:20261229T170000"] + alarm("o")), true), (ics("a", timed + alarm("o")), false)] {
			let store = try await makeStore(text, isWritable: isWritable)
			try await store.snooze(target, .hour, now: date("20261228T170500"), device: tokyo)
			#expect(try await store.item(href)?.current == text)
		}
	}

	@Test func `日付だけの通知と書けないリストでは選べず、場所の通知では時刻を選べない`() async throws {
		let day = ics("a", "DTSTART;VALUE=DATE:20261228", "DUE;VALUE=DATE:20261228")
		#expect(try await plan(makeStore(day), at: "20261228T080000").map(\.snoozes) == [[]])
		#expect(try await plan(makeStore(ics("a", timed + alarm("o")), isWritable: false), at: "20261228T080000").map(\.snoozes) == [[]])
		let place = ics("a", alarm("p", "19760401T005545Z", "X-APPLE-PROXIMITY:ARRIVE", "X-APPLE-STRUCTURED-LOCATION;VALUE=URI;X-APPLE-RADIUS=100;X-TITLE=駅:geo:35.5,139.5"))
		let store = try await makeStore(place), rung = try #require(try await plan(store, at: "20261228T080000").first)
		#expect(rung.snoozes == [.hour, .day])
		// 知らせ直した後も、場所の通知は残る。
		try await store.snooze(try #require(AlertTarget(rung.info, device: tokyo)), .hour, now: date("20261228T090000"), device: tokyo)
		let next = try await plan(store, at: "20261228T090000")
		#expect(next.count == 2 && next.last?.date == date("20261228T100000") && next.first?.trigger == rung.trigger)
	}

	@Test func `期日を変えるか次の回へ進むと、知らせ直す通知を消す`() throws {
		var moved = TaskDocument(ics("a", timed + snoozed)), details = moved.details(device: tokyo)
		details.title = "B"
		moved.apply(details, now: now, device: tokyo)
		#expect(moved.alarms.count == 2)
		details.due = Due(date: date("20261230T170000"), hasTime: true, timeZone: tokyo)
		moved.apply(details, now: now, device: tokyo)
		#expect(moved.alarms.map(\.alarmID) == ["o"] && value(moved.alarms[0], "TRIGGER") == "20261230T080000Z" && value(moved.alarms[0], "ACKNOWLEDGED") == nil)

		var repeating = TaskDocument(ics("a", timed + ["RRULE:FREQ=DAILY"] + snoozed))
		let record = try #require(try repeating.complete(now: date("20261228T171000"), device: tokyo))
		#expect(repeating.alarms.map { value($0, "TRIGGER") } == ["20261229T080000Z"] && record.alarms.count == 1)
	}

	@Test func `別の項目に写しても、写した側の元の通知を指す`() {
		var copy = TaskDocument(ics("a", timed + snoozed))
		copy.renew(uid: "b")
		#expect(copy.alarms[0].alarmID != "o" && copy.alarms[1].snoozedID == copy.alarms[0].alarmID)
	}

	@Test func `他の端末の変更と合わせても、知らせ直す通知を失わず、競合にもしない`() {
		func lines(_ title: String, _ alarms: [String], due: String = "20261228T170000") -> String { ics("a", ["SUMMARY:\(title)", "DUE;TZID=Asia/Tokyo:\(due)"] + alarms) }
		let base = lines("A", alarm("o")), mine = lines("A", snoozed)
		for (local, remote) in [(mine, lines("B", alarm("o"))), (lines("B", alarm("o")), mine)] {
			let merged = merge(base: base, local: local, remote: remote), result = TaskDocument(merged.text ?? "")
			#expect(result.title == "B" && result.alarms.count == 2 && merged.alternatives.isEmpty)
			#expect(result.alarms.first.flatMap { value($0, "ACKNOWLEDGED") } == "20261228T080500Z")
		}
		// 期日を変えた方を採り、前の期日の約束は捨てる。
		let moved = lines("A", alarm("o", "20261230T080000Z"), due: "20261230T170000")
		for (local, remote) in [(mine, moved), (moved, mine)] {
			let merged = merge(base: base, local: local, remote: remote), result = TaskDocument(merged.text ?? "")
			#expect(result.value("DUE") == "20261230T170000" && result.alarms.map(\.alarmID) == ["o"] && merged.alternatives.isEmpty)
		}
		// 後にしただけなら、他の端末での削除を通す。
		#expect(merge(base: base, local: mine, remote: nil).text == nil)
	}

	@Test func `番号のない通知が 2 つあっても、鳴った方だけを確認済みにする`() async throws {
		let store = try await makeStore(ics("a", timed + ["BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER:PT0S", "END:VALARM", "BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER:-PT15M", "END:VALARM"]))
		let rung = try #require(try await plan(store, at: "20261228T160000").first), target = try #require(AlertTarget(rung.info, device: tokyo))
		try await store.snooze(target, .hour, now: date("20261228T164600"), device: tokyo)
		let alarms = try await document(store).alarms
		#expect(alarms.count == 3 && value(alarms[0], "ACKNOWLEDGED") == nil && value(alarms[1], "ACKNOWLEDGED") != nil && alarms[2].snoozedID == alarms[1].alarmID)
		#expect(try await plan(store, at: "20261228T164600").map(\.date) == [date("20261228T170000"), date("20261228T174600")])
	}

	@Test func `番号のない通知を後にしても、日時を変えたことにしない`() async throws {
		let base = ics("a", timed + alarm("")), store = try await makeStore(base)
		let rung = try #require(try await plan(store, at: "20261228T160000").first), target = try #require(AlertTarget(rung.info, device: tokyo))
		try await store.snooze(target, .hour, now: date("20261228T170500"), device: tokyo)
		let mine = try await document(store).text
		#expect(merge(base: base, local: mine, remote: nil).text == nil)
		let moved = base.replacing("T170000", with: "T200000").replacing("T080000Z", with: "T110000Z"), merged = merge(base: base, local: mine, remote: moved)
		#expect(merged.text == moved && merged.alternatives.isEmpty)
	}

	@Test func `場所の通知を後にした約束は、他の端末の変更と合わせても残り、場所を替えたら消える`() {
		func place(_ id: String, _ latitude: String = "35.5", _ more: [String] = []) -> [String] {
			alarm(id, "19760401T005545Z", "X-APPLE-PROXIMITY:ARRIVE", "X-APPLE-STRUCTURED-LOCATION;VALUE=URI;X-APPLE-RADIUS=100;X-TITLE=S:geo:\(latitude),139.5").dropLast() + more + ["END:VALARM"]
		}
		func text(_ title: String, _ alarms: [String]) -> String { ics("a", ["SUMMARY:\(title)"] + alarms) }
		let base = text("A", place("p")), mine = text("A", place("p", "35.5", ["ACKNOWLEDGED:20261228T080500Z"]) + alarm("s", "20261228T090500Z", "RELATED-TO;RELTYPE=SNOOZE:p"))
		let titled = TaskDocument(merge(base: base, local: mine, remote: text("B", place("p"))).text ?? "")
		#expect(titled.title == "B" && titled.alarms.count == 2 && titled.alarms.contains { value($0, "ACKNOWLEDGED") != nil })
		for replaced in [text("A", place("q", "36.5")), text("A", [])] {
			for (local, remote) in [(mine, replaced), (replaced, mine)] {
				let merged = merge(base: base, local: local, remote: remote)
				#expect(TaskDocument(merged.text ?? "").alarms.map(\.alarmID) == TaskDocument(replaced).alarms.map(\.alarmID) && merged.alternatives.isEmpty)
			}
		}
		var document = TaskDocument(mine)
		document.setPlaceAlert(nil)
		#expect(document.alarms.isEmpty)
	}

	@Test func `引用符の付いた書き方も読み、項目どうしの関係は書き換えない`() {
		var copy = TaskDocument(ics("a", timed + ["RELATED-TO:o"] + alarm("o") + alarm("s", "20261228T090500Z", "RELATED-TO;RELTYPE=\"SNOOZE\":o")))
		copy.renew(uid: "b")
		#expect(copy.alarms[1].snoozedID == copy.alarms[0].alarmID && copy.value("RELATED-TO") == "o")
	}

	@Test func `別々の通知への操作は、合わせてどちらも残す`() {
		let place = alarm("q", "19760401T005545Z", "X-APPLE-PROXIMITY:ARRIVE", "X-APPLE-STRUCTURED-LOCATION;VALUE=URI;X-APPLE-RADIUS=100;X-TITLE=S:geo:35.5,139.5")
		let early = alarm("e", "20261228T070000Z"), earlySnoozed = alarm("e", "20261228T070000Z", "ACKNOWLEDGED:20261228T070500Z") + alarm("t", "20261228T100500Z", "RELATED-TO;RELTYPE=SNOOZE:e")
		func ids(_ lines: [String]) -> [String] { TaskDocument(ics("a", lines)).alarms.compactMap(\.alarmID).sorted() }
		// 片方で場所の通知を足し、もう片方で時刻の通知を後にした。片方ずつ別の通知を後にした。
		for (base, one, other, all) in [(alarm("o"), place + alarm("o"), snoozed, place + snoozed), (early + alarm("o"), earlySnoozed + alarm("o"), early + snoozed, earlySnoozed + snoozed)] {
			for (local, remote) in [(one, other), (other, one)] {
				let merged = merge(base: ics("a", timed + base), local: ics("a", timed + local), remote: ics("a", timed + remote)), result = TaskDocument(merged.text ?? "")
				#expect(result.alarms.compactMap(\.alarmID).sorted() == ids(all) && merged.alternatives.isEmpty)
				#expect(result.alarms.first { $0.alarmID == "o" }.flatMap { value($0, "ACKNOWLEDGED") } == "20261228T080500Z")
			}
		}
	}

	@Test func `繰り返しの規則だけを変えても、他の端末が後にした約束は残る`() {
		func text(_ alarms: [String], _ rule: String) -> String { ics("a", timed + ["RRULE:FREQ=\(rule)"] + alarms) }
		let ruled = text(alarm("o"), "WEEKLY"), mine = text(snoozed, "DAILY")
		for (local, remote) in [(ruled, mine), (mine, ruled)] {
			let merged = merge(base: text(alarm("o"), "DAILY"), local: local, remote: remote), result = TaskDocument(merged.text ?? "")
			#expect(result.value("RRULE") == "FREQ=WEEKLY" && result.alarms.compactMap(\.alarmID).sorted() == ["o", "s"] && merged.alternatives.isEmpty)
			#expect(result.alarms.first { $0.alarmID == "o" }.flatMap { value($0, "ACKNOWLEDGED") } == "20261228T080500Z")
		}
		// 同じ通知を両方で後にしたら、端末の方を採る。
		let later = alarm("o", "20261228T080000Z", "ACKNOWLEDGED:20261228T080600Z") + alarm("t", "20261228T100600Z", "RELATED-TO;RELTYPE=SNOOZE:o")
		#expect(TaskDocument(merge(base: text(alarm("o"), "DAILY"), local: text(later, "WEEKLY"), remote: mine).text ?? "").alarms.compactMap(\.alarmID).sorted() == ["o", "t"])
	}

	@Test func `元の通知が消えた後の約束も、合わせて残し、もう一度後にでき、期日を変えると消える`() async throws {
		let target = try #require(AlertTarget(["kind": "task", "href": href, "list": list, "start": date("20261228T170000").timeIntervalSinceReferenceDate, "alarm": "o"], device: tokyo))
		let base = ics("a", timed), store = try await makeStore(base)
		try await store.snooze(target, .hour, now: date("20261228T170500"), device: tokyo)
		var mine = try await document(store)
		#expect(mine.alarms.map(\.snoozedID) == ["o"])
		let titled = base.replacing("SUMMARY:A", with: "SUMMARY:B")
		for (local, remote) in [(mine.text, titled), (titled, mine.text)] {
			let result = TaskDocument(merge(base: base, local: local, remote: remote).text ?? "")
			#expect(result.title == "B" && result.alarms.map(\.snoozedID) == ["o"])
		}
		// 端末で通知を消した後に押し、まだ送っていない。
		let unsent = merge(base: ics("a", timed + alarm("o")), local: mine.text, remote: ics("a", ["SUMMARY:B"] + timed.dropFirst() + alarm("o")))
		#expect(TaskDocument(unsent.text ?? "").alarms.map(\.snoozedID) == ["o"])

		let rung = try #require(try await plan(store, at: "20261228T170500").first)
		try await store.snooze(try #require(AlertTarget(rung.info, device: tokyo)), .hour, now: date("20261228T180600"), device: tokyo)
		mine = try await document(store)
		#expect(mine.alarms.count == 1 && mine.alarms[0].snoozedID == "o" && value(mine.alarms[0], "TRIGGER") == "20261228T100600Z")
		var details = mine.details(device: tokyo)
		details.due = Due(date: date("20261230T170000"), hasTime: true, timeZone: tokyo)
		mine.apply(details, now: now, device: tokyo)
		#expect(mine.alarms.allSatisfy { $0.snoozedID == nil && value($0, "TRIGGER") != "20261228T100600Z" })
	}

	@Test func `元の通知がない約束を片方で消したら、合わせても戻さない`() {
		func text(_ title: String, _ alarms: [String], _ rule: String = "DAILY") -> String { ics("a", ["SUMMARY:\(title)"] + timed.dropFirst() + ["RRULE:FREQ=\(rule)"] + alarms) }
		let left = alarm("s", "20261228T090500Z", "RELATED-TO;RELTYPE=SNOOZE:o"), again = alarm("t", "20261228T100500Z", "RELATED-TO;RELTYPE=SNOOZE:o")
		func ids(_ local: String, _ remote: String) -> [String] { TaskDocument(merge(base: text("A", left), local: local, remote: remote).text ?? "").alarms.compactMap(\.alarmID) }
		for other in [text("B", left), text("A", left, "WEEKLY")] {
			#expect(ids(text("A", []), other).isEmpty && ids(other, text("A", [])).isEmpty)
		}
		// 両方で変えたら、端末の方を採る。
		#expect(ids(text("A", []), text("A", again)).isEmpty && ids(text("A", again), text("A", [])) == ["t"])
	}

	@Test func `長さで決まる通知を後にした間に期日が動いたら、約束を捨てる`() {
		let relative = ["BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER:PT0S", "UID:o", "END:VALARM"], base = ics("a", timed + relative)
		let mine = ics("a", timed + relative.dropLast() + ["ACKNOWLEDGED:20261228T080500Z", "END:VALARM"] + alarm("s", "20261228T090500Z", "RELATED-TO;RELTYPE=SNOOZE:o"))
		let moved = base.replacing("T170000", with: "T200000")
		#expect(merge(base: base, local: mine, remote: moved).text == moved)
	}
}
