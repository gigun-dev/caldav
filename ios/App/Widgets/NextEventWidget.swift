import AppIntents
import CalDAVSync
import SwiftUI
import WidgetKit

/// ロック画面の「次の予定」。
struct NextEventWidget: Widget {
	var body: some WidgetConfiguration {
		AppIntentConfiguration(kind: "nextEvent", intent: SelectNextEventCalendars.self, provider: NextEventProvider()) { NextEventView(entry: $0) }
			.configurationDisplayName("次の予定")
			.description("次に行われる予定を表示します。")
			.supportedFamilies([.accessoryInline, .accessoryCircular, .accessoryRectangular])
	}
}

/// 終日の予定は出さないので、「次はこちら」と違って隠す設定がない。
struct SelectNextEventCalendars: WidgetConfigurationIntent, CalendarSelection {
	static let title: LocalizedStringResource = "次の予定"
	static let description = IntentDescription("次に行われる予定を表示します。")

	@Parameter(title: "カレンダーアプリを反映", default: true) var mirrorsApp: Bool
	@Parameter(title: "カレンダー") var calendars: [CalendarEntity]?

	static var parameterSummary: some ParameterSummary {
		When(\.$mirrorsApp, .equalTo, true) {
			Summary { \.$mirrorsApp }
		} otherwise: {
			Summary { \.$mirrorsApp; \.$calendars }
		}
	}
}

struct NextEventEntry: TimelineEntry {
	let date: Date
	/// nil なら、アプリを開いてもらう。
	let next: NextEvent?
}

struct NextEventProvider: AppIntentTimelineProvider {
	private static var schedule: WidgetContent.Schedule? { WidgetLink.file.flatMap(WidgetContent.init(contentsOf:))?.schedule }

	func placeholder(in context: Context) -> NextEventEntry { Self.sample }

	func snapshot(for configuration: SelectNextEventCalendars, in context: Context) async -> NextEventEntry {
		let schedule = Self.schedule
		if context.isPreview, schedule == nil { return Self.sample }
		return Self.entry(schedule, configuration, at: .now)
	}

	func timeline(for configuration: SelectNextEventCalendars, in context: Context) async -> Timeline<NextEventEntry> {
		let now = Date.now, written = Self.schedule
		guard let schedule = written, now < schedule.end else { return Timeline(entries: [Self.entry(written, configuration, at: now)], policy: .never) }
		let end = min(now.addingTimeInterval(48 * 3600), schedule.end)
		// 書いた日の終わりは、時間帯が変わると 0 時でなくなるので、別に足す。
		let dates = Set(NextEvent.changes(schedule.events(in: configuration.shown(schedule.calendars)), from: now, until: end)).union([now]).union(end == schedule.end ? [end] : [])
		return Timeline(entries: dates.sorted().map { Self.entry(schedule, configuration, at: $0) }, policy: end == schedule.end ? .never : .after(end))
	}

	private static func entry(_ schedule: WidgetContent.Schedule?, _ configuration: SelectNextEventCalendars, at date: Date) -> NextEventEntry {
		// 書いていない日を「予定なし」と見せない。
		guard let schedule, date < schedule.end else { return NextEventEntry(date: date, next: nil) }
		return NextEventEntry(date: date, next: NextEvent(schedule.events(in: configuration.shown(schedule.calendars)), now: date))
	}

	/// 夜に見ても「予定なし」にならないよう、これからの予定を直に渡す。
	private static var sample: NextEventEntry { NextEventEntry(date: .now, next: .events(Array(WidgetContent.Schedule.sample(at: .now).prefix(1)))) }
}

private struct NextEventView: View {
	let entry: NextEventEntry
	@Environment(\.widgetFamily) private var family

	var body: some View {
		Group {
			switch family {
			case .accessoryInline: Label(line, systemImage: "calendar")
			case .accessoryCircular: circle
			default: rectangle.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
			}
		}
		.widgetURL(url)
		.containerBackground(.clear, for: .widget)
	}

	private var events: [EventOccurrence] { if case .events(let events) = entry.next { events } else { [] } }
	private var url: URL? { events.count == 1 ? WidgetLink.url(event: events[0]) : WidgetLink.today }
	private func clock(_ date: Date) -> String { date.formatted(.dateTime.hour().minute()) }

	private var line: String {
		switch entry.next {
		case .events(let events): events.count == 1 ? "\(clock(events[0].start)) \(events[0].displayTitle)" : "\(clock(events[0].start))に\(events.count)件の予定"
		case .nothing(let isOver): isOver ? "以後予定なし" : "今日の予定なし"
		case nil: "アプリを開いて更新"
		}
	}

	private var circle: some View {
		ZStack {
			AccessoryWidgetBackground()
			VStack(spacing: 0) {
				Image(systemName: "calendar").font(.system(size: 14, weight: .semibold)).widgetAccentable()
				Text(events.first.map { clock($0.start) } ?? (entry.next == nil ? "–" : "なし")).font(.system(size: 16, weight: .medium)).minimumScaleFactor(0.7).lineLimit(1)
			}
			.padding(.horizontal, 4)
		}
		.accessibilityElement().accessibilityLabel(line)
	}

	@ViewBuilder private var rectangle: some View {
		switch entry.next {
		case .events(let events) where events.count == 1:
			Barred {
				Text(time(events[0])).fontWeight(.semibold).foregroundStyle(.secondary)
				Text(events[0].displayTitle)
				if !events[0].location.isEmpty { Text(events[0].location).foregroundStyle(.secondary) }
			}
		case .events(let events):
			VStack(alignment: .leading, spacing: 0) {
				Text(clock(events[0].start)).fontWeight(.semibold).widgetAccentable()
				// 2 件は並べ、3 件からは 1 件と残りの件数にする。
				ForEach(events.prefix(events.count == 2 ? 2 : 1)) { event in Barred { Text(event.displayTitle) } }
				if events.count > 2 { Barred(parts: 2) { Text("その他\(events.count - 1)件の予定").foregroundStyle(.secondary) } }
			}
			.lineLimit(1)
		case .nothing(let isOver):
			VStack(alignment: .leading, spacing: 0) {
				Text(entry.date.formatted(.dateTime.month().day().weekday())).fontWeight(.semibold).widgetAccentable()
				Text(isOver ? "以後予定なし" : "今日の予定なし")
				Text("このあとはフリーです").foregroundStyle(.secondary).minimumScaleFactor(0.8)
			}
			.lineLimit(1)
		case nil: Text("アプリを開くと、最新の予定が表示されます").font(.caption)
		}
	}

	private func time(_ event: EventOccurrence) -> String {
		if event.start == event.end { return clock(event.start) }
		return event.isShownAsDates() ? (event.start ..< event.end).formatted(.interval.month().day()) : "\(clock(event.start))\u{200A}–\u{200A}\(clock(event.end))"
	}
}

/// 左に縦の線を引いて積む。
private struct Barred<Content: View>: View {
	/// 線を分ける数。
	var parts = 1
	@ViewBuilder let content: Content

	var body: some View {
		HStack(spacing: 4) {
			VStack(spacing: 1) {
				ForEach(0 ..< parts, id: \.self) { _ in Capsule() }
			}
			.frame(width: 4).padding(.vertical, 1).foregroundStyle(.secondary).widgetAccentable()
			VStack(alignment: .leading, spacing: 0) { content }.lineLimit(1)
		}
		.fixedSize(horizontal: false, vertical: true)
	}
}
