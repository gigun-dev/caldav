import Foundation

/// ウィジェットに見せる内容。アプリが共有のフォルダに書き、ウィジェットは読むだけにする(docs/modeling/22)。
/// 保存先そのものを共有しないのは、2 つのプログラムが同じ SQLite を開くと、iOS が鍵を持ったまま止めたアプリを終わらせるため。
public struct WidgetContent: Codable, Equatable, Sendable {
	public struct List: Codable, Equatable, Sendable, Identifiable {
		public var id: String { href }
		public let href: String, name: String, color: String?, isWritable: Bool
		/// 残りの件数。`rows` には始めの分しか入れない。
		public let count: Int
		/// 1 つもないのか、全部済ませたのかで、文を変える。
		public let hasClosed: Bool
		public let rows: [Row]

		public init(href: String, name: String, color: String?, isWritable: Bool, count: Int, hasClosed: Bool, rows: [Row]) {
			(self.href, self.name, self.color, self.isWritable, self.count, self.hasClosed, self.rows) = (href, name, color, isWritable, count, hasClosed, rows)
		}
	}

	public struct Row: Codable, Equatable, Sendable, Identifiable {
		public var id: String { href }
		public let href: String, title: String
		/// 出したときの期日。押されたときに、同じ回がまだ残っているかを確かめる。
		public let occurrence: String?

		public init(href: String, title: String, occurrence: String?) { (self.href, self.title, self.occurrence) = (href, title, occurrence) }
	}

	/// いちばん大きいウィジェットに入る行の数。
	public static let maxRows = 12

	public var lists: [List]

	public init(lists: [List]) { self.lists = lists }

	/// アカウントがないときは nil。
	public init?(contentsOf file: URL) {
		guard let data = try? Data(contentsOf: file), let content = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
		self = content
	}
}

extension TaskDocument {
	/// どの回かを表す値。端末の時間帯で変わる日時に直さず、書かれているまま比べる。
	var occurrence: String? { (taskLines(["DUE"]).first ?? taskLines(["DTSTART"]).first)?.value }
}
