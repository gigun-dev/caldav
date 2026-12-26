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
	public let place: PlaceAlert?
	/// 他の端末と同じところを変えていて、採らなかった方の内容が残っている。
	public let hasConflict: Bool
	/// サーバーが受け付けなかったときの状態コード。
	public let refusal: Refusal?
	var text: String

	init(href: String, document: TaskDocument, hasConflict: Bool = false, refusal: Refusal? = nil) {
		self.href = href
		(title, notes, isCompleted, isRecurring) = (document.title, document.notes, document.isCompleted, document.isRecurring)
		let details = document.details()
		(priority, due, rule, place) = (details.priority, details.due, details.rule, details.place)
		(self.hasConflict, self.refusal) = (hasConflict, refusal)
		text = document.text
	}

	/// 詳細画面を開いたときの内容。
	public var details: TaskDetails { TaskDocument(text).details() }
}

extension Conflict {
	public enum Summary: Equatable, Sendable {
		case title(String), notes(String), location(String), url(String), schedule, place(String), deletion, wholeItem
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
			case .place: .place(lines.lazy.compactMap { [TaskDocument.Line].placeAlert(in: $0) }.first?.text ?? (lines.isEmpty ? "" : "このアプリでは表示できない場所の通知"))
			default: .wholeItem
			}
		}
	}

	private static func text(_ lines: [String]) -> String {
		lines.first.map { TaskDocument.unescape(TaskDocument.Line($0).value) } ?? ""
	}
}
