/// 画面の 1 行。
public struct TaskRow: Equatable, Sendable, Identifiable {
	public var id: String { href }
	public let href: String
	public internal(set) var title: String
	public internal(set) var notes: String
	public internal(set) var isCompleted: Bool
	public let isRecurring: Bool
	public let priority: Priority
	public let due: Due?
	public let rule: RepeatRule?
	/// 他の端末と同じところを変えていて、採らなかった方の内容が残っている。
	public let hasConflict: Bool
	/// サーバーが受け付けなかったときの状態コード。
	public let rejectedStatus: Int?
	var text: String

	init(href: String, document: TaskDocument, hasConflict: Bool = false, rejectedStatus: Int? = nil) {
		self.href = href
		(title, notes, isCompleted, isRecurring) = (document.title, document.notes, document.isCompleted, document.isRecurring)
		let details = document.details()
		(priority, due, rule) = (details.priority, details.due, details.rule)
		(self.hasConflict, self.rejectedStatus) = (hasConflict, rejectedStatus)
		text = document.text
	}

	/// 詳細画面を開いたときの内容。
	public var details: TaskDetails { TaskDocument(text).details() }
}

extension Conflict {
	public enum Summary: Equatable, Sendable {
		case title(String), notes(String), location(String), url(String), schedule, deletion, wholeItem
	}

	/// 採らなかった方の内容を、画面で選べる形にしたもの。
	public var summary: Summary {
		switch alternative {
		case .deletion: .deletion
		case .document: .wholeItem
		case .field(let name, let lines):
			switch FieldGroup(rawValue: name) {
			case .title: .title(Self.text(lines))
			case .notes: .notes(Self.text(lines))
			case .location: .location(Self.text(lines.filter { TaskDocument.Line($0).name == "LOCATION" }))
			case .url: .url(lines.first.map { TaskDocument.Line($0).value } ?? "")
			case .schedule: .schedule
			default: .wholeItem
			}
		}
	}

	private static func text(_ lines: [String]) -> String {
		lines.first.map { TaskDocument.unescape(TaskDocument.Line($0).value) } ?? ""
	}
}
