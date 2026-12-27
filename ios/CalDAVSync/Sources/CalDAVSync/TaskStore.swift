import Foundation

public struct ServerCopy: Equatable, Sendable {
	public var text: String
	public var etag: String
	public init(text: String, etag: String) {
		self.text = TaskDocument(text).text
		self.etag = etag
	}
}

/// 送ると決めた要求。結果が分かるまで保存しておき、終了しても同じものを送り直す。
public enum Outgoing: Equatable, Sendable {
	case create(text: String)
	case update(text: String, etag: String)
	case delete(etag: String)

	/// 送った全文。nil は削除。
	var text: String? {
		switch self {
		case .create(let text), .update(let text, _): text
		case .delete: nil
		}
	}
}

public struct Rejection: Equatable, Sendable {
	public var status: Int
	/// 拒否された内容(nil は削除)。今の内容がこれと違えば、編集し直されたので再び送る。
	var text: String?
}

/// 画面で知らせる、サーバーが受け付けなかった変更。
public struct Refusal: Hashable, Sendable {
	public let status: Int
	public let isDeletion: Bool
}

public struct StoredItem: Sendable {
	public let href: String
	public let list: String
	/// サーバーにあると最後に確かめた内容。新規なら nil。
	public internal(set) var confirmed: ServerCopy?
	/// 画面に出す内容。nil は削除。
	public internal(set) var current: String?
	public internal(set) var outgoing: Outgoing?
	public internal(set) var rejection: Rejection?

	var isEdited: Bool { !same(current, confirmed?.text) }
	var needsSending: Bool {
		if outgoing != nil { return true }
		// 断られた削除は、項目を戻してある。また消えているなら、利用者が消し直した。
		if let text = rejection?.text, same(text, current) { return false }
		return isEdited
	}
	/// 断られたままの変更。編集し直していれば、また送るので知らせない。
	var refusal: Refusal? {
		guard let rejection, outgoing == nil, same(current, rejection.text ?? confirmed?.text) else { return nil }
		return Refusal(status: rejection.status, isDeletion: rejection.text == nil)
	}
}

private func same(_ a: String?, _ b: String?) -> Bool {
	switch (a, b) {
	case (nil, nil): true
	case let (a?, b?): sameBytes(a, b)
	default: false
	}
}

public struct Conflict: Sendable, Identifiable {
	public let id: Int
	public let href: String
	public let alternative: Alternative
}

/// 繰り返しを 1 回分進めた記録。
public struct Advance: Sendable {
	let href: String, list: String, record: String, before: String, after: String
}

public enum RemoteChange: Sendable {
	case changed(href: String, ServerCopy)
	case removed(href: String)

	var href: String {
		switch self {
		case .changed(let href, _), .removed(let href): href
		}
	}
}

public enum StoreError: Error { case itemNotFound(String), unsupportedVersion(Int) }

public struct TaskList: Equatable, Sendable, Identifiable {
	public var id: String { href }
	public var href: String
	public var name: String
	/// サーバーの書き方のまま(`#RRGGBB` か `#RRGGBBAA`)。
	public var color: String?
	public var order: Int?
	public var isWritable = true
	/// 1 つの置き場所に、タスクと予定の両方を置けるサーバーもある。
	public var holdsTasks = true
	public var holdsEvents = false
	/// サーバーから消えたが、送っていない変更があるので残している。
	public internal(set) var isMissing = false
}

/// 端末の中の保存先。アカウントごとに別のファイルにする。アカウントを消すときはファイルを消せば済み、
/// 別のサーバーの同じパスとも混ざらない。公開するメソッドは 1 つが 1 トランザクションで、途中で終了しても半端な状態を残さない。
/// メソッドを async にしないのは、途中で中断して別の編集が割り込むのを防ぐため。
public actor TaskStore {
	private let db: Database
	private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]
	/// ウィジェットに見せる内容の置き場所。
	private var widgetFile: URL?

	public init(path: String, widgetFile: URL? = nil) throws {
		let db = try Database(path: path)
		try db.execute("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;")
		try Self.migrate(db)
		self.db = db
		self.widgetFile = widgetFile
	}

	private static func migrate(_ db: Database) throws {
		let version = try db.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
		// 新しい版のアプリが作った保存先を古い版で開くと、知らない列を壊しかねない。
		guard version <= 3 else { throw StoreError.unsupportedVersion(version) }
		try db.transaction {
			if version < 1 {
				try db.execute("""
				CREATE TABLE lists (
					href TEXT PRIMARY KEY, sync_token TEXT,
					name TEXT NOT NULL DEFAULT '', color TEXT, position INTEGER,
					writable INTEGER NOT NULL DEFAULT 1, missing INTEGER NOT NULL DEFAULT 0
				) STRICT;
				CREATE TABLE account (id INTEGER PRIMARY KEY CHECK (id = 1), failing_since INTEGER) STRICT;
				INSERT INTO account (id) VALUES (1);
				CREATE TABLE items (
					href TEXT PRIMARY KEY,
					list TEXT NOT NULL REFERENCES lists(href) ON DELETE CASCADE,
					confirmed_text TEXT, confirmed_etag TEXT,
					current_text TEXT,
					outgoing_kind TEXT, outgoing_text TEXT, outgoing_etag TEXT,
					rejected_status INTEGER NOT NULL DEFAULT 0, rejected_text TEXT
				) STRICT;
				CREATE INDEX items_by_list ON items(list);
				CREATE TABLE conflicts (
					id INTEGER PRIMARY KEY,
					href TEXT NOT NULL REFERENCES items(href) ON DELETE CASCADE,
					alternative TEXT NOT NULL
				) STRICT;
				CREATE TABLE drafts (
					list TEXT PRIMARY KEY REFERENCES lists(href) ON DELETE CASCADE,
					draft TEXT NOT NULL
				) STRICT;
				""")
			}
			if version < 2 {
				// 版 1 はタスクのリストだけを持つ。正しい値は、次の同期で一覧を読んだときに入る。
				try db.execute("""
				ALTER TABLE lists ADD COLUMN tasks INTEGER NOT NULL DEFAULT 1;
				ALTER TABLE lists ADD COLUMN events INTEGER NOT NULL DEFAULT 0;
				PRAGMA user_version = 2;
				""")
			}
			if version < 3 {
				// 別のリストへ移した項目の、移した先。
				try db.execute("ALTER TABLE items ADD COLUMN moved_to TEXT; PRAGMA user_version = 3;")
			}
		}
	}

	/// 内容が変わるたびに届く。続けて変わった分は 1 回にまとまる。
	public func changes() -> AsyncStream<Void> {
		let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
		let id = UUID()
		observers[id] = continuation
		continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
		return stream
	}

	private func removeObserver(_ id: UUID) { observers[id] = nil }

	/// トランザクションの途中で呼んでもよい。受け取った側が読めるのは、この actor の処理が終わった後になる。
	private func notify() { for observer in observers.values { observer.yield() } }

	// MARK: 画面から

	public func addList(_ href: String) throws {
		try db.run("INSERT OR IGNORE INTO lists (href) VALUES (?)", [.text(href)])
	}

	public func lists() throws -> [TaskList] {
		try db.query("SELECT href, name, color, position, writable, missing, tasks, events FROM lists ORDER BY position IS NULL, position, name, href") {
			TaskList(href: $0.text(0) ?? "", name: $0.text(1) ?? "", color: $0.text(2), order: $0.text(3).flatMap { Int($0) },
				isWritable: $0.int(4) != 0, holdsTasks: $0.int(6) != 0, holdsEvents: $0.int(7) != 0, isMissing: $0.int(5) != 0)
		}
	}

	/// 送れない状態が 1 日を超えたか。再送を待っている間は知らせず、これが真になったら画面で知らせる。
	public func isOverdue(now: Date) throws -> Bool {
		guard let since = try failingSince() else { return false }
		return now.timeIntervalSince(since) > 86400
	}

	/// 削除した項目は含まない。
	public func items(in list: String) throws -> [StoredItem] {
		try allItems(in: list).filter { $0.current != nil }
	}

	/// 並び順に並べた、画面の行。
	public func rows(in list: String) throws -> [TaskRow] {
		let conflicted = try conflictedHrefs()
		return try sorted(in: list).map { item, document in
			TaskRow(href: item.href, document: document, hasConflict: conflicted.contains(item.href), refusal: item.refusal)
		}
	}

	/// ウィジェットに見せる内容を書き直す。変わったときだけ真を返す。
	public func writeWidgetContent(_ schedule: WidgetContent.Schedule?) throws -> Bool {
		guard let widgetFile else { return false }
		let device = schedule.flatMap { TimeZone(identifier: $0.timeZone) } ?? .current
		var deadlines: [WidgetContent.Deadline] = []
		var content = WidgetContent(lists: try lists().filter(\.holdsTasks).map { list in
			let all = try sorted(in: list.href), open = all.filter { !$0.document.isClosed }
			if let schedule {
				deadlines += open.compactMap { item in
					guard let due = item.document.details(device: device).due, due.date < schedule.end else { return nil }
					return WidgetContent.Deadline(list: list.href, title: item.document.title, date: due.date, hasTime: due.hasTime)
				}
			}
			return WidgetContent.List(href: list.href, name: list.name, color: list.color, isWritable: list.isWritable, count: open.count, hasClosed: open.count < all.count,
				rows: open.prefix(WidgetContent.maxRows).map { WidgetContent.Row(href: $0.item.href, title: $0.document.title, occurrence: $0.document.occurrence) })
		}, schedule: schedule)
		if schedule != nil { content.deadlines = deadlines }
		guard content != WidgetContent(contentsOf: widgetFile) else { return false }
		try JSONEncoder().encode(content).write(to: widgetFile, options: .atomic)
		return true
	}

	/// アカウントを消すとき。残った処理が後から呼んでも、もう書かない。
	public func removeWidgetContent() {
		guard let file = widgetFile else { return }
		widgetFile = nil
		try? FileManager.default.removeItem(at: file)
	}

	private func sorted(in list: String) throws -> [(item: StoredItem, document: TaskDocument)] {
		// タスクと予定の両方を置けるリストでは、予定も届く。
		try items(in: list).map { ($0, TaskDocument($0.current ?? "")) }.filter { $0.1.isTask }
			.map { (pair: $0, key: $0.1.sortKey) }.sorted { $0.key < $1.key }.map(\.pair)
	}

	/// 予定を置ける場所にある全文。タスクも混ざる。
	func eventTexts() throws -> [(href: String, list: String, text: String)] { try texts(in: "events") }
	/// タスクを置ける場所にある全文。予定も混ざる。
	func taskTexts() throws -> [(href: String, list: String, text: String)] { try texts(in: "tasks") }

	private func texts(in kind: String) throws -> [(href: String, list: String, text: String)] {
		try db.query("""
		SELECT items.href, items.list, items.current_text FROM items JOIN lists ON lists.href = items.list
		WHERE lists.\(kind) = 1 AND items.current_text IS NOT NULL ORDER BY items.href
		""") { ($0.text(0) ?? "", $0.text(1) ?? "", $0.text(2) ?? "") }
	}

	/// 競合が残っている項目と、サーバーが受け付けず、送り直しもしない項目。
	func troubles() throws -> (conflicted: Set<String>, rejected: [String: Refusal]) {
		let rejected = try load("WHERE rejected_status != 0", [])
		return (try conflictedHrefs(), Dictionary(uniqueKeysWithValues: rejected.compactMap { item in item.refusal.map { (item.href, $0) } }))
	}

	private func conflictedHrefs() throws -> Set<String> { Set(try db.query("SELECT DISTINCT href FROM conflicts") { $0.text(0) ?? "" }) }

	public func draft(in list: String) throws -> Draft? {
		try db.query("SELECT draft FROM drafts WHERE list = ?", [.text(list)]) {
			try JSONDecoder().decode(Draft.self, from: Data(($0.text(0) ?? "").utf8))
		}.first
	}

	public func save(_ draft: Draft) throws {
		let json = String(decoding: try JSONEncoder().encode(draft), as: UTF8.self)
		try db.run("INSERT INTO drafts (list, draft) VALUES (?, ?) ON CONFLICT(list) DO UPDATE SET draft = excluded.draft", [.text(draft.list), .text(json)])
	}

	/// 入力を確定する。編集している間に届いた変更とは、項目ごとに合わせる(docs/modeling/16 の 5 節)。
	@discardableResult
	public func commit(_ draft: Draft, now: Date) throws -> CommitResult {
		try db.transaction {
			try db.run("DELETE FROM drafts WHERE list = ?", [.text(draft.list)])
			let edited = draft.edited(now: now)
			guard let base = draft.base else {
				if draft.hasBlankTitle, draft.notes.isEmpty { return .nothing }
				try save(StoredItem(href: draft.href, list: draft.list, current: edited.text))
				try place(draft.href, in: draft.list, now: now) { others in
					draft.after.flatMap { after in others.firstIndex { $0.item.href == after } }.map { $0 + 1 } ?? others.count
				}
				return .saved
			}
			if draft.hasBlankTitle, !TaskDocument(base).title.isEmpty, var item = try item(draft.href), let current = item.current,
				!edited.hasDetails, !TaskDocument(current).hasDetails {
				item.current = nil
				try save(item)
				return .deleted(text: current)
			}
			return try combine(edited.text, base: base, href: draft.href, list: draft.list)
		}
	}

	/// 詳細画面での編集を確定する。`base` は、開いたときに見えていた全文。
	@discardableResult
	public func commit(_ edited: String, base: String, href: String, in list: String) throws -> CommitResult {
		try db.transaction { try combine(edited, base: base, href: href, list: list) }
	}

	@discardableResult
	private func combine(_ edited: String, base: String, href: String, list: String) throws -> CommitResult {
		if sameBytes(edited, base) { return .nothing }
		var item = try item(href) ?? StoredItem(href: href, list: list)
		// 編集している間に他の端末が消していた。書いた内容を失わないよう、項目を残す。
		let merged = item.current == nil ? MergeResult(text: edited) : merge(base: base, local: edited, remote: item.current)
		item.current = merged.text
		try save(item)
		try record(merged.alternatives, for: item.href)
		return .saved
	}

	/// 詳細画面での編集を確定し、別のリストへ移す。純正と同じく、新しい番号で作って元を消す。
	/// 同じ番号のままだと、送る前に元のリストへ戻したとき、削除を待つ元の項目と名前がぶつかる。
	public func commit(_ edited: String, base: String, href: String, movingTo list: String) throws {
		try db.transaction {
			let old = try item(href), current = old?.current
			let merged = current.map { merge(base: base, local: edited, remote: $0) } ?? MergeResult(text: edited)
			let uid = UUID().uuidString
			func renewed(_ text: String) -> String {
				var document = TaskDocument(text)
				document.renew(uid: uid)
				// 元のリストでの順番は、移した先では意味がない。純正も外し、作った日時の順に置かれる。
				document.replace(["X-APPLE-SORT-ORDER"], with: [])
				return document.text
			}
			var new = StoredItem(href: list + uid + ".ics", list: list)
			new.current = merged.text.map(renewed)
			try save(new)
			// まだ選んでもらっていない競合も、一緒に移す。
			try record((conflicts(for: href).map(\.alternative) + merged.alternatives).map { if case .document(let text) = $0 { .document(renewed(text)) } else { $0 } }, for: new.href)
			guard var old else { return }
			// 削除が断られて元が戻ったときに、移した先で片付けた競合をもう一度出さない。
			try db.run("DELETE FROM conflicts WHERE href = ?", [.text(href)])
			old.current = nil
			try save(old)
			// 送る前にもう一度移したら、最初の元も、最後の移した先を待つ。
			try db.run("UPDATE items SET moved_to = ? WHERE href = ? OR moved_to = ?", [.text(new.href), .text(href), .text(href)])
		}
	}

	/// `after` の下へ動かす。nil は先頭。
	public func move(_ href: String, after: String?, in list: String, now: Date) throws {
		try db.transaction {
			try place(href, in: list, now: now) { others in
				after.flatMap { after in others.firstIndex { $0.item.href == after } }.map { $0 + 1 } ?? 0
			}
		}
	}

	private func place(_ href: String, in list: String, now: Date, at index: ([(item: StoredItem, document: TaskDocument)]) -> Int) throws {
		var pairs = try sorted(in: list)
		guard let old = pairs.firstIndex(where: { $0.item.href == href }) else { return }
		let moved = pairs.remove(at: old)
		pairs.insert(moved, at: index(pairs))
		for (i, order) in ManualOrder.renumber(pairs.map(\.document.sortEntry)) {
			var (item, document) = pairs[i]
			document.setSortOrder(order, now: now)
			item.current = document.text
			try save(item)
		}
	}

	public func item(_ href: String) throws -> StoredItem? {
		try load("WHERE href = ?", [.text(href)]).first
	}

	/// URL は UUID から決める。応答が届かず送り直しても、同じ URL なので二重にならない。
	@discardableResult
	public func create(title: String, in list: String, now: Date) throws -> String {
		let uid = UUID().uuidString
		let href = list + uid + ".ics"
		try save(StoredItem(href: href, list: list, current: TaskDocument.new(uid: uid, title: title, now: now).text))
		return href
	}

	public func edit(_ href: String, _ change: @Sendable (inout TaskDocument) throws -> Void) throws {
		try db.transaction {
			guard var item = try item(href), let current = item.current else { throw StoreError.itemNotFound(href) }
			var document = TaskDocument(current)
			try change(&document)
			item.current = document.text
			try save(item)
		}
	}

	/// 完了にする。次の回へ進んだときは、取り消しに要る内容を返す。控えと元の項目は一緒に保存し、片方だけが残らないようにする。
	@discardableResult
	public func complete(_ href: String, now: Date) throws -> Advance? {
		try db.transaction {
			guard var item = try item(href), let current = item.current else { throw StoreError.itemNotFound(href) }
			var document = TaskDocument(current)
			let record = try document.complete(now: now)
			item.current = document.text
			try save(item)
			guard let record else { return nil }
			let recordHref = item.list + record.uid + ".ics"
			try save(StoredItem(href: recordHref, list: item.list, current: record.text))
			return Advance(href: href, list: item.list, record: recordHref, before: current, after: document.text)
		}
	}

	/// 通知から完了にする。`due` は、知らせた回の期日。その間に終わったか次の回へ進んでいたら、何もしない。書けないリストでも同じ。
	public func complete(_ href: String, due: Date?, now: Date, device: TimeZone = .current) throws {
		guard try open(href, if: { $0.anyDue(device)?.date == due }) != nil else { return }
		try complete(href, now: now)
	}

	/// 通知を後で知らせ直す。その間に終わったか、期日か始まりが変わっていたら、何もしない。書けないリストでも同じ。
	public func snooze(_ target: AlertTarget, _ choice: Snooze, now: Date, device: TimeZone = .current) throws {
		try db.transaction {
			guard var item = try item(target.href), try isWritable(item.list), let text = item.current else { return }
			switch target.kind {
			case .task:
				guard var document = try open(target.href, if: { $0.anyDue(device)?.date == target.start }) else { return }
				document.snooze(alarm: target.alarm, until: choice.date(now: now, due: document.anyDue(device), device: device), now: now)
				item.current = document.text
			case .event:
				guard let new = snoozing(text, target, choice, now: now, device: device) else { return }
				item.current = new
			}
			try save(item)
		}
	}

	/// ウィジェットから完了にする。通知からと同じく、見せた回がもう残っていなければ何もしない。
	public func complete(_ href: String, occurrence: String?, now: Date) throws {
		guard try open(href, if: { $0.occurrence == occurrence }) != nil else { return }
		try complete(href, now: now)
	}

	private func isWritable(_ list: String) throws -> Bool { try lists().first { $0.href == list }?.isWritable == true }

	/// 書き込めるリストの、まだ終わっていない項目。
	private func open(_ href: String, if isSame: (TaskDocument) -> Bool) throws -> TaskDocument? {
		guard let item = try item(href), let text = item.current, try isWritable(item.list) else { return nil }
		let document = TaskDocument(text)
		return !document.isClosed && isSame(document) ? document : nil
	}

	/// 控えを消し、元の項目を前の回へ戻す。その間に他の端末が変えた所は残す。
	public func undo(_ advance: Advance, now: Date) throws {
		try db.transaction {
			if var record = try item(advance.record) {
				record.current = nil
				try save(record)
			}
			// 他の端末が元の項目を消していたら、取り消しで作り直さない。
			guard var item = try item(advance.href), let current = item.current else { return }
			// 他の端末が最後の回まで終えていた。前の回に戻すなら、終わった印も外す。
			var document = TaskDocument(current)
			document.reopen(now: now)
			item.current = document.text
			try save(item)
			var before = TaskDocument(advance.before)
			before.touch(now)
			try combine(before.text, base: advance.after, href: advance.href, list: advance.list)
		}
	}

	/// 予定の編集を確定する。繰り返しを分けたときは、元の予定と新しい予定を一緒に保存し、片方だけが残らないようにする。
	public func apply(_ change: EventChange) throws {
		try db.transaction {
			for new in change.created { try save(StoredItem(href: new.href, list: new.list, current: new.text)) }
			guard let (href, list, base, edited) = change.original else { return }
			if let edited { try combine(edited, base: base, href: href, list: list); return }
			guard var item = try item(href), let current = item.current else { return }
			// 開いている間に届いた変更は、消さずに残して知らせる。
			let merged = merge(base: base, local: nil, remote: current)
			item.current = merged.text
			try save(item)
			try record(merged.alternatives, for: href)
		}
	}

	/// 消す前の全文を返す。取り消すときに `restore` へ渡す。
	@discardableResult
	public func delete(_ href: String) throws -> String {
		try db.transaction {
			guard var item = try item(href), let text = item.current else { throw StoreError.itemNotFound(href) }
			item.current = nil
			try save(item)
			return text
		}
	}

	/// 削除の取り消し。削除がサーバーに届いた後なら、同じ URL に新規として送られる。
	public func restore(_ href: String, text: String, in list: String) throws {
		try db.transaction {
			var item = try item(href) ?? StoredItem(href: href, list: list)
			item.current = TaskDocument(text).text
			try save(item)
		}
	}

	public func conflicts(for href: String) throws -> [Conflict] {
		try db.query("SELECT id, alternative FROM conflicts WHERE href = ? ORDER BY id", [.text(href)]) {
			Conflict(id: $0.int(0), href: href, alternative: try JSONDecoder().decode(Alternative.self, from: Data(($0.text(1) ?? "").utf8)))
		}
	}

	/// 競合を片付ける。`useAlternative` なら、採らなかった方の内容に入れ替える(次の同期で送られる)。
	public func resolve(_ conflict: Conflict, useAlternative: Bool) throws {
		try db.transaction {
			try db.run("DELETE FROM conflicts WHERE id = ?", [.int(conflict.id)])
			notify()
			guard useAlternative, var item = try item(conflict.href) else { return }
			switch conflict.alternative {
			case .deletion: item.current = nil
			case .document(let text): item.current = text
			case .field(let name, let lines):
				guard let group = FieldGroup(rawValue: name), let current = item.current else { return }
				var document = TaskDocument(current)
				document.restore(group, lines, zonesFrom: item.confirmed.map { TaskDocument($0.text) })
				item.current = document.text
			}
			try save(item)
		}
	}

	// MARK: 同期から

	func recordOutcome(failed: Bool, now: Date) throws {
		notify()
		// 続けて失敗している間は、最初の時刻を保つ。
		try db.run(failed ? "UPDATE account SET failing_since = coalesce(failing_since, ?)" : "UPDATE account SET failing_since = NULL",
			failed ? [.int(Int(now.timeIntervalSince1970))] : [])
	}

	private func failingSince() throws -> Date? {
		try db.query("SELECT failing_since FROM account") { $0.text(0) }.first?.flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
	}

	/// サーバーの一覧に合わせる。消えたリストは端末からも消すが、送っていない変更があれば残す。
	/// `unknown` は、今回は読めなかったもの。消えたとはみなさず、そのまま残す。
	func replaceLists(_ remote: [TaskList], unknown: Set<String> = []) throws {
		notify()
		try db.transaction {
			for list in remote {
				try db.run("""
				INSERT INTO lists (href, name, color, position, writable, tasks, events) VALUES (?, ?, ?, ?, ?, ?, ?)
				ON CONFLICT(href) DO UPDATE SET name = excluded.name, color = excluded.color,
					position = excluded.position, writable = excluded.writable, tasks = excluded.tasks, events = excluded.events, missing = 0
				""", [.text(list.href), .text(list.name), .text(list.color), list.order.map { .int($0) } ?? .text(nil), .int(list.isWritable ? 1 : 0),
					.int(list.holdsTasks ? 1 : 0), .int(list.holdsEvents ? 1 : 0)])
			}
			let present = Set(remote.map(\.href)).union(unknown)
			for list in try lists() where !present.contains(list.href) {
				let unsent = try draft(in: list.href) != nil || allItems(in: list.href).contains { $0.isEdited || $0.outgoing != nil }
				try db.run(unsent ? "UPDATE lists SET missing = 1 WHERE href = ?" : "DELETE FROM lists WHERE href = ?", [.text(list.href)])
			}
		}
	}

	func pendingHrefs(in list: String) throws -> [String] {
		try allItems(in: list).filter { try $0.needsSending && !waitsForMove($0) }.map(\.href)
	}

	/// 移した元の削除は、移した先がサーバーに保存されるまで送らない。
	/// リストは順に送るので、先に消すと、移した先が断られたときや送る前に端末を失ったときに、サーバーのどこにも残らない。
	private func waitsForMove(_ item: StoredItem) throws -> Bool {
		guard item.current == nil, item.outgoing == nil else { return false }
		return try !db.query("""
		SELECT 1 FROM items AS old JOIN items AS new ON new.href = old.moved_to WHERE old.href = ? AND new.confirmed_text IS NULL
		""", [.text(item.href)]) { $0.int(0) }.isEmpty
	}

	/// 次に送る要求を決めて保存する。結果の分からない要求が残っていれば、それをそのまま返す。
	func beginSending(_ href: String) throws -> Outgoing? {
		try db.transaction {
			guard var item = try item(href), item.needsSending, try !waitsForMove(item) else { return nil }
			if let outgoing = item.outgoing { return outgoing }
			let outgoing: Outgoing
			switch (item.current, item.confirmed) {
			case let (text?, nil): outgoing = .create(text: text)
			case let (text?, copy?): outgoing = .update(text: text, etag: copy.etag)
			case let (nil, copy?): outgoing = .delete(etag: copy.etag)
			case (nil, nil): return nil
			}
			item.outgoing = outgoing
			item.rejection = nil
			try save(item)
			return outgoing
		}
	}

	/// サーバーが受け付けた。送っている間の編集は `current` に残り、次に送られる。
	func finishSending(_ href: String, etag: String?) throws {
		try db.transaction {
			guard var item = try item(href), let outgoing = item.outgoing else { return }
			item.confirmed = if let text = outgoing.text, let etag { ServerCopy(text: text, etag: etag) } else { nil }
			item.outgoing = nil
			try save(item)
		}
	}

	/// 受け付けたが、サーバーが内容を変えて保存した。送った内容を両方が知る内容として、保存された内容と合わせる。
	func finishSending(_ href: String, storedAs copy: ServerCopy?) throws {
		try db.transaction {
			guard var item = try item(href), let sent = item.outgoing?.text else { return }
			// ETag は次の行で決まる。同じトランザクションの中だけの仮の値。
			item.confirmed = ServerCopy(text: sent, etag: "")
			item.outgoing = nil
			try reconcile(item, with: copy)
		}
	}

	func rejectSending(_ href: String, status: Int) throws {
		try db.transaction {
			guard var item = try item(href), let outgoing = item.outgoing else { return }
			item.outgoing = nil
			// 送っている間に削除を取り消していたら、断られても知らせることはない。
			if outgoing.text != nil || item.current == nil { item.rejection = Rejection(status: status, text: outgoing.text) }
			// 消えたままにすると、サーバーに残っていることに気づけない。戻して、画面で知らせる。
			if outgoing.text == nil, item.current == nil { item.current = item.confirmed?.text }
			try save(item)
		}
	}

	/// 412 のあと取り直した内容と合わせる。nil はサーバーにない。
	func reconcile(_ href: String, with remote: ServerCopy?) throws {
		try db.transaction {
			guard let item = try item(href) else { return }
			try reconcile(item, with: remote)
		}
	}

	func syncToken(of list: String) throws -> String? {
		try db.query("SELECT sync_token FROM lists WHERE href = ?", [.text(list)]) { $0.text(0) }.first ?? nil
	}

	func confirmedETags(in list: String) throws -> [String: String] {
		Dictionary(uniqueKeysWithValues: try allItems(in: list).compactMap { item in item.confirmed.map { (item.href, $0.etag) } })
	}

	/// 受け取った変更と token を一緒に保存する。分けると、間で終了したときに変更を取りこぼす。
	/// `present` は全件を取り直したときの一覧。一覧にない確認済みの項目は、サーバーで消えたとみなす。
	func apply(_ changes: [RemoteChange], token: String, present: Set<String>?, to list: String) throws {
		try db.transaction {
			for change in changes {
				let existing = try item(change.href)
				switch change {
				case .changed(let href, let copy):
					if let existing { try reconcile(existing, with: copy) }
					else { try save(StoredItem(href: href, list: list, confirmed: copy, current: copy.text)) }
				case .removed:
					// 確認済みでない項目は、まだ送っていない新規。サーバーにないのは当然なので触らない。
					if let existing, existing.confirmed != nil { try reconcile(existing, with: nil) }
				}
			}
			if let present {
				for item in try allItems(in: list) where item.confirmed != nil && !present.contains(item.href) {
					try reconcile(item, with: nil)
				}
			}
			try db.run("UPDATE lists SET sync_token = ? WHERE href = ?", [.text(token), .text(list)])
		}
	}

	// MARK: 内側

	private func reconcile(_ original: StoredItem, with remote: ServerCopy?) throws {
		var item = original
		// 断られた削除の知らせは、項目が変わったら古い。
		if item.rejection?.text == nil { item.rejection = nil }
		let base: String
		switch (item.outgoing, item.confirmed) {
		case (.create(let sent), _):
			// 新規の 412 で、取り直しても無い。サーバーは同じリストへの同時の書き込みにも 412 を返すので、
			// 「作られてから消された」とは言えない。消さずに、もう一度新規として送る。
			guard remote != nil else {
				item.outgoing = nil
				return try save(item)
			}
			// この URL は端末が作ったものなので、あるのは前に送った自分の項目。それを両方が知る内容とする。
			base = sent
		case (.update(let sent, _), let confirmed?):
			// 前の送信は成功していて、応答だけが届かなかった。
			base = if let remote, sameBytes(remote.text, sent) { sent } else { confirmed.text }
		case (_, let confirmed?): base = confirmed.text
		// 送ったことのない URL に、サーバーの内容がある。端末の内容を残し、サーバーの全文も残す。
		case (_, nil):
			guard let remote else { return }
			item.confirmed = remote
			if let current = item.current, !sameBytes(current, remote.text) {
				try save(item)
				return try record([.document(remote.text)], for: item.href)
			}
			return try save(item)
		}
		let merged = merge(base: base, local: item.current, remote: remote?.text)
		item.confirmed = remote
		item.current = merged.text
		item.outgoing = nil
		try save(item)
		if item.current != nil { try record(merged.alternatives, for: item.href) }
	}

	private func record(_ alternatives: [Alternative], for href: String) throws {
		for alternative in alternatives {
			let json = String(decoding: try JSONEncoder().encode(alternative), as: UTF8.self)
			try db.run("INSERT INTO conflicts (href, alternative) VALUES (?, ?)", [.text(href), .text(json)])
		}
	}

	private func allItems(in list: String) throws -> [StoredItem] {
		try load("WHERE list = ? ORDER BY href", [.text(list)])
	}

	private func load(_ clause: String, _ values: [Database.Value]) throws -> [StoredItem] {
		try db.query("""
		SELECT href, list, confirmed_text, confirmed_etag, current_text,
			outgoing_kind, outgoing_text, outgoing_etag, rejected_status, rejected_text FROM items \(clause)
		""", values) { row in
			var item = StoredItem(href: row.text(0) ?? "", list: row.text(1) ?? "")
			if let text = row.text(2), let etag = row.text(3) { item.confirmed = ServerCopy(text: text, etag: etag) }
			item.current = row.text(4)
			item.outgoing = switch row.text(5) {
			case "create": .create(text: row.text(6) ?? "")
			case "update": .update(text: row.text(6) ?? "", etag: row.text(7) ?? "")
			case "delete": .delete(etag: row.text(7) ?? "")
			default: nil
			}
			if row.int(8) != 0 { item.rejection = Rejection(status: row.int(8), text: row.text(9)) }
			return item
		}
	}

	private func save(_ new: StoredItem) throws {
		notify()
		var item = new
		// 断られた編集をやめたか、サーバーが同じ内容になった。残すと、同じ編集をやり直しても送らない。
		if item.rejection?.text != nil, !item.isEdited { item.rejection = nil }
		// サーバーにも画面にもなく、結果待ちでもないものは残さない。
		if item.confirmed == nil, item.current == nil, item.outgoing == nil {
			return try db.run("DELETE FROM items WHERE href = ?", [.text(item.href)])
		}
		let outgoing: (String?, String?, String?) = switch item.outgoing {
		case nil: (nil, nil, nil)
		case .create(let text): ("create", text, nil)
		case .update(let text, let etag): ("update", text, etag)
		case .delete(let etag): ("delete", nil, etag)
		}
		// REPLACE は行を消してから入れるので、競合の行まで連鎖して消える。UPDATE にする。
		try db.run("""
		INSERT INTO items (href, list, confirmed_text, confirmed_etag, current_text,
			outgoing_kind, outgoing_text, outgoing_etag, rejected_status, rejected_text)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(href) DO UPDATE SET
			confirmed_text = excluded.confirmed_text, confirmed_etag = excluded.confirmed_etag,
			current_text = excluded.current_text, outgoing_kind = excluded.outgoing_kind,
			outgoing_text = excluded.outgoing_text, outgoing_etag = excluded.outgoing_etag,
			rejected_status = excluded.rejected_status, rejected_text = excluded.rejected_text
		""", [
			.text(item.href), .text(item.list), .text(item.confirmed?.text), .text(item.confirmed?.etag), .text(item.current),
			.text(outgoing.0), .text(outgoing.1), .text(outgoing.2), .int(item.rejection?.status ?? 0), .text(item.rejection?.text),
		])
	}
}
