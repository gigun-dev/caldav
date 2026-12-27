import AppIntents
import CalDAVSync

nonisolated protocol CalendarSelection {
	var mirrorsApp: Bool { get }
	var calendars: [CalendarEntity]? { get }
}

nonisolated extension CalendarSelection {
	/// 予定を出すカレンダー。まだ選んでいなければ、すべて出す。
	/// 純正は、すべてにチェックを付けて始める。`defaultResult` で配列を返しても、設定の画面には入らなかった(iOS 27.3)。
	func shown(_ all: [WidgetContent.Schedule.Calendar]) -> Set<String> {
		if mirrorsApp { return Set(all.filter { !$0.isHidden }.map(\.href)) }
		return Set(calendars?.map(\.id) ?? all.map(\.href))
	}
}

/// 長押しの設定。
struct SelectCalendars: WidgetConfigurationIntent, CalendarSelection {
	static let title: LocalizedStringResource = "次はこちら"
	static let description = IntentDescription("今後の予定とミーティングの最新情報を表示します。")

	@Parameter(title: "カレンダーアプリを反映", default: true) var mirrorsApp: Bool
	@Parameter(title: "カレンダー") var calendars: [CalendarEntity]?
	@Parameter(title: "すべての終日の予定を非表示", default: false) var hidesAllDay: Bool

	static var parameterSummary: some ParameterSummary {
		When(\.$mirrorsApp, .equalTo, true) {
			Summary { \.$mirrorsApp; \.$hidesAllDay }
		} otherwise: {
			Summary { \.$mirrorsApp; \.$calendars; \.$hidesAllDay }
		}
	}
}

struct CalendarEntity: AppEntity {
	static let typeDisplayRepresentation: TypeDisplayRepresentation = "カレンダー"
	static let defaultQuery = CalendarQuery()

	let id: String
	let name: String
	var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct CalendarQuery: EntityQuery {
	private var calendars: [CalendarEntity] {
		WidgetLink.file.flatMap(WidgetContent.init(contentsOf:))?.schedule?.calendars.map { CalendarEntity(id: $0.href, name: $0.name) } ?? []
	}

	/// なくなったカレンダーも返す。返さないと選んでいないことになり、すべてのカレンダーが出る。
	func entities(for identifiers: [String]) async throws -> [CalendarEntity] {
		let calendars = calendars
		return identifiers.map { id in calendars.first { $0.id == id } ?? CalendarEntity(id: id, name: "なくなったカレンダー") }
	}

	func suggestedEntities() async throws -> [CalendarEntity] { calendars }
}
