import CalDAVSync
import SwiftUI
import WidgetKit

/// 時計の上の 1 行に出す「今日が期限」。
struct DueTodayWidget: Widget {
	var body: some WidgetConfiguration {
		StaticConfiguration(kind: "dueToday", provider: DueTodayProvider()) { entry in
			Label(entry.text, systemImage: entry.isTimed ? "clock" : "list.bullet").widgetURL(entry.url).containerBackground(.clear, for: .widget)
		}
		.configurationDisplayName("今日が期限")
		.description("今日が期限の次のリマインダーを表示します。")
		.supportedFamilies([.accessoryInline])
	}
}

struct DueTodayEntry: TimelineEntry {
	let date: Date
	/// nil なら、アプリを開いてもらう。
	let due: DueToday?

	var isTimed: Bool { if case .reminder(let next) = due { next.hasTime } else { false } }

	var text: String {
		switch due {
		case .reminder(let next): next.hasTime ? "\(next.date.formatted(.dateTime.hour().minute())) \(next.title)" : next.title
		case .overdue(let all): "期限超過: \(all.count)件"
		case .nothing: "今日が期限: なし"
		case nil: "アプリを開いて更新"
		}
	}

	/// 純正は「今日」のリストを開く。このアプリにはまだないので、出しているものが 1 つのリストにあればそこを、なければ一覧を開く。
	var url: URL? {
		let lists: Set<String> = switch due {
		case .reminder(let next): [next.list]
		case .overdue(let all): Set(all.map(\.list))
		case .nothing, nil: []
		}
		return lists.count == 1 ? lists.first.flatMap(WidgetLink.url(list:)) : WidgetLink.lists
	}
}

struct DueTodayProvider: TimelineProvider {
	func placeholder(in context: Context) -> DueTodayEntry { Self.sample }

	func getSnapshot(in context: Context, completion: @escaping (DueTodayEntry) -> Void) {
		let entry = Self.entries().list[0]
		completion(context.isPreview && entry.due == nil ? Self.sample : entry)
	}

	func getTimeline(in context: Context, completion: @escaping (Timeline<DueTodayEntry>) -> Void) {
		let (entries, next) = Self.entries()
		completion(Timeline(entries: entries, policy: next.map { .after($0) } ?? .never))
	}

	/// `next` は、続きを求めに来てもらう時刻。書いた日を過ぎたら、アプリが書き直すまで変わらない。
	private static func entries() -> (list: [DueTodayEntry], next: Date?) {
		let now = Date.now
		guard let written = WidgetLink.file.flatMap(WidgetContent.init(contentsOf:))?.deadlines(), now < written.end else { return ([DueTodayEntry(date: now, due: nil)], nil) }
		let end = min(now.addingTimeInterval(48 * 3600), written.end)
		// 書いた日の終わりは、時間帯が変わると 0 時でなくなるので、別に足す。
		let dates = Set(DueToday.changes(written.all, from: now, until: end)).union([now]).union(end == written.end ? [end] : [])
		return (dates.sorted().map { date in
			DueTodayEntry(date: date, due: date < written.end ? DueToday(written.all, now: date) : nil)
		}, end == written.end ? nil : end)
	}

	private static var sample: DueTodayEntry { DueTodayEntry(date: .now, due: .reminder(WidgetContent.Deadline(list: "", title: "牛乳を買う", date: .now, hasTime: false))) }
}
