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

	/// 元の内容に、入力した題名とメモだけを当てたもの。
	func edited(now: Date) -> TaskDocument {
		guard let base else {
			let uid = String(href.dropFirst(list.count).dropLast(".ics".count))
			var document = TaskDocument.new(uid: uid, title: title, now: now)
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
