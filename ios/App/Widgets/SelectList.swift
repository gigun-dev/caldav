import AppIntents
import CalDAVSync

/// 長押しの設定。
struct SelectList: WidgetConfigurationIntent {
	static let title: LocalizedStringResource = "リスト"
	static let description = IntentDescription("リマインダーのリストに素早くアクセスできます。")

	@Parameter(title: "リスト") var list: ListEntity?
}

struct ListEntity: AppEntity {
	static let typeDisplayRepresentation: TypeDisplayRepresentation = "リスト"
	static let defaultQuery = ListQuery()

	let id: String
	let name: String
	var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct ListQuery: EntityQuery {
	private var lists: [ListEntity] { WidgetLink.file.flatMap(WidgetContent.init(contentsOf:))?.lists.map { ListEntity(id: $0.href, name: $0.name) } ?? [] }

	/// なくなったリストも返す。返さないと選んでいないことになり、頼まれていない別のリストが出る。
	func entities(for identifiers: [String]) async throws -> [ListEntity] {
		let lists = lists
		return identifiers.map { id in lists.first { $0.id == id } ?? ListEntity(id: id, name: "なくなったリスト") }
	}

	func suggestedEntities() async throws -> [ListEntity] { lists }
	func defaultResult() async -> ListEntity? { lists.first }
}
