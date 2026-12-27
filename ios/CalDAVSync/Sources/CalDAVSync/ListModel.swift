import Foundation
import Observation

/// 1 つのリストの画面の状態。振る舞いの根拠は docs/modeling/16。
///
/// 操作はまず画面の状態を変え、保存は後ろで順に行う。保存を待って画面を変えると、
/// 改行で次の行を開くときにキーボードが一度閉じる。
@MainActor @Observable
public final class ListModel {
	public enum Field: Hashable, Sendable {
		case title(String), notes(String)
		public var href: String {
			switch self { case .title(let href), .notes(let href): href }
		}
	}

	public enum Undo: Equatable, Sendable { case completion(String), deletion(String) }

	public enum Problem: Error, Equatable, Sendable {
		case recurringCompletionUnsupported
		/// 端末に保存できなかった(空き容量など)。
		case notSaved
	}

	public private(set) var list: TaskList
	public private(set) var rows: [TaskRow] = []
	public private(set) var isLoaded = false
	public private(set) var editing: Draft?
	/// 入力欄の位置。変えるときは `focus(_:)` を使う。
	public private(set) var focused: Field?
	public private(set) var undo: Undo?
	public var problem: Problem?

	@ObservationIgnored private let store: TaskStore
	@ObservationIgnored private let now: () -> Date
	@ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
	@ObservationIgnored private let onEdit: () -> Void
	/// 改行で次の行を開いてから、入力欄が移るまで。
	@ObservationIgnored private var handoff: Handoff?
	/// 現在地を調べている項目。編集を終えて行の表示が変わっても続けるので、ここで持つ。
	private var searches: [String: Task<Void, Never>] = [:]
	public var hasFailedToLocate = false
	/// 空のまま一覧から消し、続きの画面で編集している新しい行。
	@ObservationIgnored private var continued: Draft?
	@ObservationIgnored private var lastSave: Task<Void, Never>?
	@ObservationIgnored private var unsaved = 0
	/// 完了したが、まだ表示している行。
	@ObservationIgnored private var lingering: Set<String> = []
	@ObservationIgnored private var lingerTimer: Task<Void, any Error>?
	@ObservationIgnored private var deletedText: [String: String] = [:]
	/// 最後の完了で次の回へ進んだなら、その記録。
	@ObservationIgnored private var advanced: Advance?
	/// 最後に完了した行の、完了する前の姿。
	@ObservationIgnored private var completedRow: TaskRow?
	/// 削除の取り消しは保存の後に出すので、その間に始まった新しい操作の取り消しを上書きしないよう数える。
	public private(set) var undoRevision = 0

	/// `onEdit` は、送るべき変更を保存した後に呼ばれる。
	public init(
		list: TaskList, store: TaskStore, now: @escaping () -> Date = { Date() },
		sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }, onEdit: @escaping () -> Void
	) {
		(self.list, self.store, self.now, self.sleep, self.onEdit) = (list, store, now, sleep, onEdit)
	}

	/// 画面が出ている間、動かし続ける。
	public func run() async {
		let changes = await store.changes()
		await load()
		for await _ in changes { await reload() }
	}

	func load() async {
		if editing == nil, list.isWritable, let draft = try? await store.draft(in: list.href) {
			editing = draft
			focused = .title(draft.href)
		}
		await reload()
		isLoaded = true
	}

	/// 開いている間に、リストの権限や名前が変わった。
	public func update(_ latest: TaskList) {
		// 書けなくなる前の入力は、確定して端末に残す。
		if !latest.isWritable { focus(nil) }
		list = latest
	}

	// MARK: 編集

	public subscript(title href: String) -> String {
		get { if let editing, editing.href == href { editing.title } else { rows.first { $0.href == href }?.title ?? "" } }
		set {
			if href == handoff?.source { return receive(newValue) }
			guard editing?.href == href, editing?.title != newValue else { return }
			handoff = nil
			// 改行は題名に入らない。改行だけが増えたのは、次の行へ進む操作。貼り付けた文字の中の改行は空白にする。
			if newValue.contains(where: \.isNewline) {
				if newValue.isReturn(from: editing?.title ?? ""), let line = newValue.firstIndex(where: \.isNewline) {
					let next = newValue.index(after: line)
					return advance(from: href, before: String(newValue[..<next]), after: String(newValue[next...]))
				}
				editing?.title = newValue.joinedLines
			} else {
				editing?.title = newValue
			}
			saveDraft()
		}
	}

	public subscript(notes href: String) -> String {
		get { if let editing, editing.href == href { editing.notes } else { rows.first { $0.href == href }?.notes ?? "" } }
		set {
			guard editing?.href == href, editing?.notes != newValue else { return }
			editing?.notes = newValue
			saveDraft()
		}
	}

	/// 入力欄を移す。nil は編集を終える。
	public func focus(_ field: Field?) {
		guard list.isWritable else { return }
		if field?.href != editing?.href {
			commit()
			if let href = field?.href, let row = rows.first(where: { $0.href == href }) {
				editing = Draft(href: href, list: list.href, text: row.text)
			}
		}
		focused = editing == nil ? nil : field
	}

	/// 行のボタンで、日時や場所を変える。
	public func change(_ href: String, _ edit: (inout TaskDetails) -> Void) {
		guard list.isWritable else { return }
		if editing?.href == href {
			editing?.change(now: now(), edit)
			return saveDraft()
		}
		// 現在地を調べている間に、編集を終えていた。
		guard let row = rows.first(where: { $0.href == href }) else { return }
		var details = row.details
		edit(&details)
		if details != row.details { save(details, for: row, in: list.href) }
	}

	public func isLocating(_ href: String) -> Bool { searches[href] != nil }

	/// 現在地が分かったら、項目に付ける。
	public func locate(_ href: String, find: @escaping @MainActor () async -> Place?) {
		guard list.isWritable, searches[href] == nil else { return }
		searches[href] = Task {
			let found = await find()
			// 調べている間に、別の場所を選んでいた。
			guard !Task.isCancelled else { return }
			searches[href] = nil
			if let found {
				change(href) { $0.place = .alert(at: found, leaving: false) }
			} else if rows.contains(where: { $0.href == href }) {
				hasFailedToLocate = true
			}
		}
	}

	public func stopLocating(_ href: String) { searches.removeValue(forKey: href)?.cancel() }

	/// 編集を終え、別の画面で続きを編集するための行を返す。空の新しい行は一覧からは消えるが、続きの画面で保存すれば残る。
	public func finishEditing(_ href: String) -> TaskRow? {
		guard let draft = editing, draft.href == href else { return rows.first { $0.href == href } }
		let row = TaskRow(href: href, document: draft.edited(now: now()))
		// 題名を空にしていても、続きの画面を開くだけで項目を消さない。
		if !draft.isNew, draft.hasBlankTitle { editing?.title = row.title }
		focus(nil)
		if isBlankNew(draft) { continued = draft }
		return rows.first { $0.href == href } ?? row
	}

	/// 末尾に新しい行を開く。空の新しい行を開いているときは、それを閉じるだけ。
	public func addAtEnd() {
		guard list.isWritable else { return }
		let wasBlank = editing.map(isBlankNew) ?? false
		commit()
		focused = nil
		if !wasBlank { open(Draft(newIn: list.href, after: nil)) }
	}

	/// 書き始められるようにする。`addAtEnd()` と違い、空の新しい行が開いていれば、そのまま使う。
	public func startNew() {
		if let editing, isBlankNew(editing) { focused = .title(editing.href) } else { addAtEnd() }
	}

	/// 題名の改行。保存して、すぐ下に次の行を開く。別の行に移った後に届いたものは捨てる。
	public func submitTitle(_ href: String) {
		guard let draft = editing, draft.href == href else { return }
		commit()
		focused = nil
		if !draft.hasBlankTitle { open(Draft(newIn: list.href, after: draft.href)) }
	}

	/// 次の行の入力欄は、行が画面に出るまで選べない。それまでに打った文字は、前の行の入力欄に「題名、改行、続き」の形で届く。
	private struct Handoff {
		let source: String
		/// 次の行の題名より前と後ろにある、前の行の文字。
		let before: String, after: String
	}

	private func advance(from source: String, before: String, after: String) {
		guard let editing else { return }
		submitTitle(editing.href)
		if self.editing != nil { handoff = Handoff(source: source, before: before, after: after) }
	}

	private func receive(_ text: String) {
		// 入力欄が移ると、前の行の入力欄は元の題名に戻る。その知らせは、続きではない。
		guard let handoff, text.hasPrefix(handoff.before), text.hasSuffix(handoff.after), text.count >= handoff.before.count + handoff.after.count else { return }
		let typed = text.dropFirst(handoff.before.count).dropLast(handoff.after.count), title = typed.prefix { !$0.isNewline }
		if editing?.title != String(title) {
			editing?.title = String(title)
			saveDraft()
		}
		// ここでは、続けて打った改行と貼り付けた改行を見分けられない。打った文字を失わないほうを採り、行を分ける。
		guard title.endIndex < typed.endIndex else { return }
		advance(from: handoff.source, before: handoff.before + typed[...title.endIndex], after: handoff.after)
		receive(text)
	}

	private func isBlankNew(_ draft: Draft) -> Bool { draft.isNew && draft.hasBlankTitle && draft.notes.isEmpty }

	private func open(_ draft: Draft) {
		editing = draft
		insert(draft)
		focused = .title(draft.href)
	}

	private func insert(_ draft: Draft) {
		let index = draft.after.flatMap { after in rows.firstIndex { $0.href == after } }.map { $0 + 1 } ?? rows.count
		rows.insert(TaskRow(href: draft.href, document: draft.edited(now: now())), at: index)
	}

	/// 詳細画面での編集を保存する。`row` は開いたときの行。`target` がこのリストでなければ、そちらへ移す。
	public func save(_ details: TaskDetails, for row: TaskRow, in target: String) {
		guard list.isWritable else { return }
		if var draft = continued, draft.href == row.href, target == list.href {
			// 開いていた位置に戻して、新しい行として保存する。
			(draft.title, draft.notes) = (details.title, details.notes)
			draft.change(now: now()) { $0 = details }
			continued = nil
			insert(draft)
			return commit(draft)
		}
		if details.place != row.details.place { stopLocating(row.href) }
		var document = TaskDocument(row.text)
		document.apply(details, now: now())
		let (edited, list) = (document.text, list.href)
		guard target == list else {
			rows.removeAll { $0.href == row.href }
			return save { [store] in
				try await store.commit(edited, base: row.text, href: row.href, movingTo: target)
				return true
			}
		}
		if let i = rows.firstIndex(where: { $0.href == row.href }) { rows[i] = TaskRow(href: row.href, document: document, hasConflict: rows[i].hasConflict) }
		save { [store] in try await store.commit(edited, base: row.text, href: row.href, in: list) != .nothing }
	}

	private func commit() {
		handoff = nil
		guard let draft = editing else { return }
		editing = nil
		commit(draft)
	}

	private func commit(_ draft: Draft) {
		let (date, revision) = (now(), undoRevision)
		if let i = rows.firstIndex(where: { $0.href == draft.href }) {
			if isBlankNew(draft) {
				rows.remove(at: i)
			} else {
				// すぐに同じ行を編集し直しても、これを元の内容にできるよう、全文も進めておく。
				rows[i] = TaskRow(href: draft.href, document: draft.edited(now: date), hasConflict: rows[i].hasConflict, refusal: rows[i].refusal)
			}
		}
		save { [store] in
			let result = try await store.commit(draft, now: date)
			if case .deleted(let text) = result { self.didDelete(draft.href, text, revision) }
			return result != .nothing
		}
	}

	private func saveDraft() {
		guard let draft = editing else { return }
		save { [store] in
			try await store.save(draft)
			return false
		}
	}

	// MARK: 完了、削除、並べ替え、取り消し

	public func toggleCompletion(_ href: String) {
		guard list.isWritable else { return }
		if editing?.href == href { focus(nil) }
		guard let i = rows.firstIndex(where: { $0.href == href }) else { return }
		if rows[i].isCompleted {
			undoRevision += 1
			undo = nil
			return reopen(href)
		}
		let (date, row) = (now(), rows[i])
		var document = TaskDocument(row.text)
		do {
			if try document.complete(now: date) != nil {
				// 次の回になった行は、消えずにその場に残る。
				rows[i] = TaskRow(href: href, document: document, hasConflict: row.hasConflict)
			} else {
				rows[i].isCompleted = true
				lingering.insert(href)
				startLingering()
			}
		} catch { return problem = .recurringCompletionUnsupported }
		undoRevision += 1
		undo = .completion(href)
		completedRow = row
		save { [store] in
			self.advanced = nil
			do { self.advanced = try await store.complete(href, now: date) } catch is TaskEditError {
				// 画面に出した後で、次の回を決められない内容が届いていた。
				if self.undo == .completion(href) { self.undo = nil }
				self.problem = .recurringCompletionUnsupported
				return false
			}
			return true
		}
	}

	/// `undoing` は、最後の完了の取り消し。次の回へ進んでいたら、前の回へ戻す。
	private func reopen(_ href: String, undoing: Bool = false) {
		if let i = rows.firstIndex(where: { $0.href == href }) {
			if undoing, let completedRow, completedRow.href == href { rows[i] = completedRow } else { rows[i].isCompleted = false }
		}
		lingering.remove(href)
		startLingering()
		let date = now()
		save { [store] in
			// 次の回へ進んだかどうかは、完了を保存したときに決まる。保存は順に行うので、ここでは決まっている。
			if undoing, let advance = self.advanced, advance.href == href {
				self.advanced = nil
				try await store.undo(advance, now: date)
			} else {
				try await store.edit(href) { $0.reopen(now: date) }
			}
			return true
		}
	}

	/// 遅らせるのは表示だけ。続けて完了したら数え直し、まとめて消す。
	private func startLingering() {
		lingerTimer?.cancel()
		lingerTimer = Task { [sleep] in
			try await sleep(.seconds(2))
			try Task.checkCancellation()
			lingering = []
			rows.removeAll { $0.isCompleted && $0.href != editing?.href }
		}
	}

	public func delete(_ href: String) {
		guard list.isWritable, rows.contains(where: { $0.href == href }) else { return }
		if let editing, editing.href == href, isBlankNew(editing) { return focus(nil) }
		// 確定より先に数える。題名を空にした行は確定だけで消えるので、その取り消しも活かす。
		undoRevision += 1
		undo = nil
		let revision = undoRevision
		// 書きかけも確定してから消す。取り消したときに、書いたメモも戻る。
		if editing?.href == href { focus(nil) }
		rows.removeAll { $0.href == href }
		save { [store] in
			self.didDelete(href, try await store.delete(href), revision)
			return true
		}
	}

	private func didDelete(_ href: String, _ text: String, _ revision: Int) {
		// 題名を空にした行を完了にすると、確定で消える。消えた項目の完了は取り消せないので、削除の取り消しに替える。
		guard revision == undoRevision || undo == .completion(href) else { return }
		deletedText = [href: text]
		undo = .deletion(href)
	}

	/// `after` の下へ動かす。nil は先頭。
	public func move(_ href: String, after: String?) {
		guard list.isWritable, href != after else { return }
		var after = after
		// 空の新しい行は、編集を終えると消える。その下へ動かすなら、1 つ上の行を目印にする。
		if let editing, isBlankNew(editing), after == editing.href {
			after = rows.prefix { $0.href != editing.href }.last { $0.href != href }?.href
		}
		focus(nil)
		guard let old = rows.firstIndex(where: { $0.href == href }) else { return }
		let row = rows.remove(at: old)
		rows.insert(row, at: after.flatMap { after in rows.firstIndex { $0.href == after } }.map { $0 + 1 } ?? 0)
		let (date, list) = (now(), list.href)
		save { [store, after] in
			try await store.move(href, after: after, in: list, now: date)
			return true
		}
	}

	/// 最後の操作 1 件だけを戻す。
	public func performUndo() {
		guard let action = undo else { return }
		undo = nil
		switch action {
		case .completion(let href): reopen(href, undoing: true)
		case .deletion(let href):
			guard let text = deletedText.removeValue(forKey: href) else { return }
			let list = list.href
			save { [store] in
				try await store.restore(href, text: text, in: list)
				return true
			}
		}
	}

	public func dismissUndo() { undo = nil }

	// MARK: 競合

	public func conflicts(for href: String) async -> [Conflict] {
		await waitUntilSaved()
		return (try? await store.conflicts(for: href)) ?? []
	}

	public func resolve(_ conflict: Conflict, useAlternative: Bool) {
		save { [store] in
			try await store.resolve(conflict, useAlternative: useAlternative)
			return useAlternative
		}
	}

	// MARK: 保存と読み込み

	/// 保存は呼んだ順に行う。`work` は、サーバーへ送る変更があれば true を返す。
	private func save(_ work: @escaping () async throws -> Bool) {
		unsaved += 1
		let previous = lastSave
		lastSave = Task {
			await previous?.value
			var needsSync = false
			do { needsSync = try await work() } catch StoreError.itemNotFound {
				// 操作と同時に、他の端末での削除が届いた。読み直せば画面も合う。
			} catch { problem = .notSaved }
			unsaved -= 1
			await reload()
			if needsSync { onEdit() }
		}
	}

	/// ここまでの操作がすべて保存されるのを待つ。
	public func waitUntilSaved() async { await lastSave?.value }

	private func reload() async {
		// 保存待ちがある間に読むと、画面が操作の前に戻って見える。最後の保存が終わったときに読む。
		guard unsaved == 0, let stored = try? await store.rows(in: list.href), unsaved == 0 else { return }
		var next = stored.filter { !$0.isCompleted || lingering.contains($0.href) || $0.href == editing?.href }
		if let editing {
			// 編集している行は、届いた内容で順番が変わっても、消されていても、その場に残す。
			let storedIndex = next.firstIndex { $0.href == editing.href }
			let latest = storedIndex.map { next.remove(at: $0) }
			let index = rows.firstIndex { $0.href == editing.href } ?? storedIndex
				?? editing.after.flatMap { after in next.firstIndex { $0.href == after } }.map { $0 + 1 } ?? next.count
			let row = latest ?? rows.first { $0.href == editing.href } ?? TaskRow(href: editing.href, document: editing.edited(now: now()))
			next.insert(row, at: min(index, next.count))
		}
		if next != rows { rows = next }
	}
}
