import CalDAVSync
import SwiftUI
import WidgetKit

struct UpNextWidget: Widget {
	var body: some WidgetConfiguration {
		AppIntentConfiguration(kind: "upNext", intent: SelectCalendars.self, provider: UpNextProvider(showsNow: true)) { UpNextView(entry: $0) }
			.configurationDisplayName("次はこちら")
			.description("今後の予定とミーティングの最新情報を表示します。")
			.supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLargePortrait])
			// 時間割の線と行は、純正では標準の余白より端に近い。
			.contentMarginsDisabled()
	}
}

struct UpNextEntry: TimelineEntry {
	enum Content {
		case events(UpNext, tints: [String: Color]), noAccount, expired
	}

	let date: Date
	let content: Content
}

struct UpNextProvider: AppIntentTimelineProvider {
	/// 大と特大に、現在時刻の線があるか。
	let showsNow: Bool

	func placeholder(in context: Context) -> UpNextEntry { Self.sample }

	func snapshot(for configuration: SelectCalendars, in context: Context) async -> UpNextEntry {
		let schedule = Self.schedule
		if context.isPreview, schedule == nil { return Self.sample }
		return Self.entries(schedule, configuration, at: [.now])[0]
	}

	/// 時間割は現在時刻の線があるので 5 分ごとに、ほかは見せるものが変わるときだけ描く。
	/// 使い切ると iOS が次を求めに来る。書いた日を過ぎたら、アプリが書き直すまで変わらないので求めさせない。
	func timeline(for configuration: SelectCalendars, in context: Context) async -> Timeline<UpNextEntry> {
		let now = Date.now, hasTimetable = showsNow && context.family != .systemSmall && context.family != .systemMedium
		let written = Self.schedule
		guard let schedule = written, now < schedule.end else { return Timeline(entries: Self.entries(written, configuration, at: [now]), policy: .never) }
		let end = min(now.addingTimeInterval(hasTimetable ? 6 * 3600 : 48 * 3600), schedule.end)
		var dates = Set(UpNext.changes(schedule.events(in: configuration.shown(schedule.calendars)), from: now, until: end)).union([now])
		if hasTimetable {
			let step = 300.0, next = (now.timeIntervalSinceReferenceDate / step).rounded(.down) * step + step
			dates.formUnion(stride(from: next, through: end.timeIntervalSinceReferenceDate, by: step).map(Date.init(timeIntervalSinceReferenceDate:)))
		}
		if end == schedule.end { dates.insert(end) }
		return Timeline(entries: Self.entries(schedule, configuration, at: dates.sorted()), policy: end == schedule.end ? .never : .after(end))
	}

	private static var schedule: WidgetContent.Schedule? { WidgetLink.file.flatMap(WidgetContent.init(contentsOf:))?.schedule }

	private static func entries(_ schedule: WidgetContent.Schedule?, _ configuration: SelectCalendars, at dates: [Date]) -> [UpNextEntry] {
		guard let schedule else { return dates.map { UpNextEntry(date: $0, content: .noAccount) } }
		let events = schedule.events(in: configuration.shown(schedule.calendars))
		let tints = Dictionary(schedule.calendars.map { ($0.href, Color(listColor: $0.color)) }) { first, _ in first }
		return dates.map { date in
			// 書いていない日を「予定なし」と見せない。
			UpNextEntry(date: date, content: date < schedule.end ? .events(UpNext(events, now: date, hidesAllDay: configuration.hidesAllDay), tints: tints) : .expired)
		}
	}

	/// アカウントを追加する前に、追加画面で見せる例。
	private static var sample: UpNextEntry { UpNextEntry(date: .now, content: .events(UpNext(WidgetContent.Schedule.sample(at: .now), now: .now), tints: [:])) }
}
