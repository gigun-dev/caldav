import Foundation

/// 入力の途中の 1 行。アプリが途中で終わっても失わないよう、確定する前から保存する。
public struct Draft: Equatable, Sendable, Codable {
	/// 新しい行でも、開いたときに決める。確定の前後で同じ行として扱えるので、入力欄が作り直されない。
	public let href: String
	public let list: String
	/// 編集を始めたときに見えていた全文。新しい行なら nil。
	let base: String?
	/// 新しい行を挟む位置。nil は末尾。
	let after: String?
	public var title: String
	public var notes: String
	/// 行のボタンで日時や場所を変えた全文。変えていなければ nil。
	private var changed: String?

	/// 新しい行。
	init(newIn list: String, after: String?) {
		href = list + UUID().uuidString + ".ics"
		(self.list, self.after, base, title, notes) = (list, after, nil, "", "")
	}

	init(href: String, list: String, text: String) {
		let document = TaskDocument(text)
		(self.href, self.list, after, base) = (href, list, nil, text)
		(title, notes) = (document.title, document.notes)
	}

	public var isNew: Bool { base == nil }
	var hasBlankTitle: Bool { title.allSatisfy(\.isWhitespace) }

	/// 行のボタンに出す内容。
	public var details: TaskDetails { (changed ?? base).map { TaskDocument($0).details() } ?? TaskDocument.new(uid: "", title: "", now: .now).details() }

	mutating func change(now: Date, _ edit: (inout TaskDetails) -> Void) {
		// 入力中の題名とメモは混ぜない。混ぜると、題名を空にしたときに元の題名へ戻せない。
		let original = base.map(TaskDocument.init) ?? new(title: "", now: now)
		var document = changed.map(TaskDocument.init) ?? original, details = document.details()
		edit(&details)
		document.apply(details, now: now)
		changed = document.details() == original.details() ? nil : document.text
	}

	private func new(title: String, now: Date) -> TaskDocument {
		TaskDocument.new(uid: String(href.dropFirst(list.count).dropLast(".ics".count)), title: title, now: now)
	}

	/// 元の内容に、入力したものとボタンで選んだものを当てたもの。
	func edited(now: Date) -> TaskDocument {
		guard let base = changed ?? base else {
			var document = new(title: title, now: now)
			document.setNotes(notes, now: now)
			return document
		}
		var document = TaskDocument(base)
		// 題名を書き直そうとして空にしただけのときに、メモや期日まで消さない。
		if !hasBlankTitle { document.setTitle(title, now: now) }
		document.setNotes(notes, now: now)
		return document
	}
}

public enum CommitResult: Equatable, Sendable {
	/// 新しい行を空のまま終えたか、何も変えていない。サーバーには何も送らない。
	case nothing
	case saved
	/// 題名を空にしたので消した。取り消しに使う全文を持つ。
	case deleted(text: String)
}
