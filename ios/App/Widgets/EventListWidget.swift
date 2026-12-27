import CalDAVSync
import SwiftUI
import WidgetKit

struct EventListWidget: Widget {
	var body: some WidgetConfiguration {
		AppIntentConfiguration(kind: "events", intent: SelectCalendars.self, provider: UpNextProvider(showsNow: false)) { EventListView(entry: $0) }
			// 純正の名前は「リスト」。このアプリにはリマインダーの「リスト」もあるので、分けて呼ぶ。
			.configurationDisplayName("予定のリスト")
			.description("今後の予定をコンパクトに表示します。")
			.supportedFamilies([.systemLarge, .systemExtraLargePortrait])
			.contentMarginsDisabled()
	}
}

/// 並べ方と寸法は、純正の「リスト」で測った(docs/modeling/22 の 5 節)。
private struct EventListView: View {
	let entry: UpNextEntry

	var body: some View {
		Group {
			if case .events(let upNext, let tints) = entry.content { EventList(upNext: upNext, tints: tints) } else { WidgetNote(content: entry.content) }
		}
		.dynamicTypeSize(.large)
		.widgetURL(WidgetLink.today)
		.containerBackground(.background, for: .widget)
	}
}

private struct EventList: View {
	let upNext: UpNext
	let tints: [String: Color]
	private let metrics = UpNext.Metrics.list

	var body: some View {
		GeometryReader { geometry in
			VStack(alignment: .leading, spacing: metrics.spacing) {
				ForEach(upNext.list(height: geometry.size.height - 32).enumerated(), id: \.offset) { index, row in
					content(row, isFirst: index == 0).frame(height: metrics.height(row)).padding(.top, index > 0 && row.isHeading ? metrics.gap : 0)
				}
			}
			.padding(.vertical, 16).padding(.horizontal, 18)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
	}

	@ViewBuilder private func content(_ row: UpNext.Row, isFirst: Bool) -> some View {
		switch row {
		case .heading(let date):
			if isFirst { Text(date.formatted(.dateTime.month().day().weekday(.wide))).font(.system(size: 13, weight: .semibold)).lineLimit(1) }
			else { Heading(date: date, now: upNext.now, size: 13) }
		case .nothing: Text("今日の予定なし").font(.system(size: 13.5)).foregroundStyle(.secondary)
		case .allDay(let event): AllDayPill(event: event, tint: tints[event.list] ?? .blue, size: 13, showsTime: true)
		case .allDays(let events), .otherAllDays(let events):
			HStack(spacing: 0) {
				AllDayCount(events: events, tints: tints, size: 13, text: "\(events.count)件の終日予定").padding(.leading, 4)
				Spacer(minLength: 4)
				Text("終日").font(.system(size: 13)).padding(.trailing, 6)
			}
			.accessibilityElement(children: .combine)
		case .event(let event, let day, _): EventRow(event: event, day: day, tint: tints[event.list] ?? .blue)
		case .others(let events): Others(events: events, tints: tints, size: 12).padding(.leading, 3)
		}
	}
}

private struct EventRow: View {
	let event: EventOccurrence
	let day: DateInterval
	let tint: Color

	var body: some View {
		let (first, second) = time
		EventLink(event: event) {
			HStack(alignment: .top, spacing: 4) {
				Capsule().fill(tint).frame(width: 3).widgetAccentable()
				VStack(alignment: .leading, spacing: 0) {
					Text(event.displayTitle).fontWeight(.semibold).foregroundStyle(tint.readable(0.4))
					if !event.location.isEmpty {
						HStack(spacing: 3.5) {
							Image(systemName: "location.circle").font(.system(size: 9.5))
							Text(event.location.replacing("\n", with: " "))
						}
						.foregroundStyle(tint.readable(0.2))
						.accessibilityElement(children: .combine)
					}
				}
				Spacer(minLength: 4)
				VStack(alignment: .trailing, spacing: 0) {
					Text(first).foregroundStyle(tint.readable(0.4))
					if let second { Text(second).foregroundStyle(tint.readable(0.2)) }
				}
				.monospacedDigit().layoutPriority(1)
			}
			.font(.system(size: 13))
			.lineLimit(1)
			.padding(.vertical, 5).padding(.leading, 5).padding(.trailing, 6)
			.frame(maxHeight: .infinity, alignment: .top)
			.background(tint.opacity(0.08), in: .rect(cornerRadius: 6))
		}
	}

	/// 上と下の行。
	private var time: (String, String?) {
		let start = event.start.formatted(.dateTime.hour().minute()), end = event.end.formatted(.dateTime.hour().minute())
		if event.start < day.start { return event.end >= day.end ? ("終日", nil) : ("終了", end) }
		return (start, event.end > day.end || event.end == event.start ? nil : end)
	}
}
