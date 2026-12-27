import CalDAVSync
import SwiftUI
import WidgetKit

struct ListWidget: Widget {
	var body: some WidgetConfiguration {
		AppIntentConfiguration(kind: "list", intent: SelectList.self, provider: ListProvider()) { ListWidgetView(entry: $0) }
			.configurationDisplayName("リスト")
			.description("リマインダーのリストに素早くアクセスできます。")
			.supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLargePortrait, .accessoryRectangular])
			// 小と中の行は、純正では標準の余白より端に近い。
			.contentMarginsDisabled()
	}
}

struct ListEntry: TimelineEntry {
	enum Content {
		case list(WidgetContent.List), noAccount, missing
	}

	let date = Date.now
	let content: Content

	init(_ content: Content) { self.content = content }

	init(_ selection: SelectList) {
		let lists = WidgetLink.file.flatMap(WidgetContent.init(contentsOf:))?.lists
		content = if let lists {
			(selection.list.map { chosen in lists.first { $0.href == chosen.id } } ?? lists.first).map(Content.list) ?? .missing
		} else { .noAccount }
	}

	/// アカウントを追加する前に、追加画面で見せる例。
	static let sample = ListEntry(.list(WidgetContent.List(href: "", name: "リマインダー", color: nil, isWritable: true, count: 3, hasClosed: false,
		rows: ["牛乳を買う", "図書館に本を返す", "歯医者を予約"].map { WidgetContent.Row(href: $0, title: $0, occurrence: nil) })))
}

/// 期日を出さないので、時刻で変わるところがない。描き直しは、内容が変わったときにアプリが頼む。
struct ListProvider: AppIntentTimelineProvider {
	func placeholder(in context: Context) -> ListEntry { .sample }

	func snapshot(for configuration: SelectList, in context: Context) async -> ListEntry {
		let entry = ListEntry(configuration)
		if context.isPreview, case .noAccount = entry.content { return .sample }
		return entry
	}

	func timeline(for configuration: SelectList, in context: Context) async -> Timeline<ListEntry> {
		Timeline(entries: [ListEntry(configuration)], policy: .never)
	}
}
