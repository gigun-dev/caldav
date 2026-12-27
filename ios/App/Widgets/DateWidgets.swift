import CalDAVSync
import SwiftUI
import WidgetKit

// 予定を使わない、今日を示すだけのウィジェット。

struct DateWidget: Widget {
	var body: some WidgetConfiguration {
		StaticConfiguration(kind: "date", provider: TodayProvider()) { DateView(date: $0.date) }
			.configurationDisplayName("日付")
			.description("現在の日付を表示します。")
			.supportedFamilies([.systemSmall])
			.contentMarginsDisabled()
	}
}

struct MonthWidget: Widget {
	var body: some WidgetConfiguration {
		StaticConfiguration(kind: "month", provider: TodayProvider()) { MonthView(date: $0.date) }
			.configurationDisplayName("月表示")
			.description("月表示のカレンダーで今日の日付を示します。")
			.supportedFamilies([.systemSmall])
			.contentMarginsDisabled()
	}
}

private struct TodayEntry: TimelineEntry { let date: Date }

/// 0 時ごとに描き直す。
private struct TodayProvider: TimelineProvider {
	func placeholder(in context: Context) -> TodayEntry { TodayEntry(date: .now) }
	func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) { completion(TodayEntry(date: .now)) }
	func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
		let now = Date.now
		completion(Timeline(entries: ([now] + UpNext.changes([], from: now, until: now.addingTimeInterval(7 * 86400))).map(TodayEntry.init), policy: .atEnd))
	}
}

private extension View {
	func todayWidget() -> some View { dynamicTypeSize(.large).widgetURL(WidgetLink.today).containerBackground(.background, for: .widget) }
}

private struct DateView: View {
	let date: Date

	var body: some View {
		VStack(spacing: 18) {
			Text(date, format: .dateTime.year().month()).font(.system(size: 20, weight: .semibold)).foregroundStyle(.secondary)
			HStack(spacing: 9) {
				Text("\(Calendar.current.component(.day, from: date))").font(.system(size: 92, weight: .semibold)).tracking(-5).frame(height: 66).widgetAccentable()
				VStack(spacing: 0) {
					ForEach(Array(date.formatted(.dateTime.weekday(.wide))).enumerated(), id: \.offset) { Text(String($0.element)).font(.system(size: 18, weight: .semibold)).frame(height: 22) }
				}
			}
		}
		.lineLimit(1).fixedSize().offset(y: -3)
		.frame(maxWidth: .infinity, maxHeight: .infinity)
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(date.formatted(.dateTime.year().month().day().weekday(.wide)))
		.todayWidget()
	}
}

private struct MonthView: View {
	let date: Date

	var body: some View {
		let calendar = calendar, weeks = MonthWeek.weeks(of: date, calendar: calendar)
		GeometryReader { geometry in
			let width = (geometry.size.width - 26) / 7
			// 6 週ある月も、同じ場所に収める。
			let height = min(19.3, (geometry.size.height - 52.5 - 8) / Double(weeks.count))
			VStack(alignment: .leading, spacing: 0) {
				Text(date, format: Date.FormatStyle(calendar: calendar).month()).font(.system(size: 11, weight: .semibold)).frame(height: 19).padding(.leading, 5)
				HStack(spacing: 0) {
					// 2 週目には、7 日がそろっている。
					ForEach(weeks[1].days, id: \.self) { day in
						cell(calendar.veryShortStandaloneWeekdaySymbols[calendar.component(.weekday, from: day) - 1], isWeekend: calendar.isDateInWeekend(day), isToday: false).frame(width: width, height: 19)
					}
				}
				ForEach(weeks) { week in
					HStack(spacing: 0) {
						ForEach(week.days, id: \.self) { day in
							cell("\(calendar.component(.day, from: day))", isWeekend: calendar.isDateInWeekend(day), isToday: calendar.isDate(day, inSameDayAs: date)).frame(width: width, height: height)
						}
					}
					.padding(.leading, width * Double(week.column))
				}
			}
			.padding(.leading, 13).padding(.top, 14.5)
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(date.formatted(.dateTime.year().month().day().weekday(.wide)))
		.todayWidget()
	}

	private var calendar: Calendar {
		var calendar = Calendar(identifier: .gregorian)
		(calendar.locale, calendar.firstWeekday) = (.current, Calendar.current.firstWeekday)
		return calendar
	}

	private func cell(_ text: String, isWeekend: Bool, isToday: Bool) -> some View {
		Text(text).font(.system(size: 10, weight: .semibold)).monospacedDigit().fixedSize()
			.foregroundStyle(isToday ? AnyShapeStyle(.background) : isWeekend ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
			.background { if isToday { Circle().fill(.primary).frame(width: 18, height: 18).widgetAccentable() } }
	}
}
