import SwiftUI

/// 選んだ日の週の 7 日。左右に 1 週ずつ送る。
struct WeekStrip: View {
	let days: DayIndex
	let selected: Date
	let select: (Date) -> Void
	@Environment(\.today) private var today
	/// 横に送って見えている週。
	@State private var page: Int?

	init(days: DayIndex, selected: Date, select: @escaping (Date) -> Void) {
		(self.days, self.selected, self.select) = (days, selected, select)
		_page = State(initialValue: days.week(days.index(selected)))
	}

	var body: some View {
		let index = days.index(selected), week = days.week(index)
		VStack(spacing: 4) {
			WeekdayNames(days: days)
			ScrollView(.horizontal) {
				LazyHStack(spacing: 0) {
					ForEach(days.week(days.range.lowerBound) ..< days.week(days.range.upperBound), id: \.self) { week in
						HStack(spacing: 0) {
							ForEach(0 ..< 7, id: \.self) { i in dayButton(days.date(week * 7 + i)) }
						}
						.containerRelativeFrame(.horizontal)
					}
				}
				.scrollTargetLayout()
			}
			.scrollTargetBehavior(.paging)
			.scrollIndicators(.hidden)
			.follows(week, position: $page) { select(days.date(index + ($0 - week) * 7)) }
			.frame(height: 40)
		}
		.padding(.bottom, 6)
	}

	private func dayButton(_ day: Date) -> some View {
		let isSelected = days.calendar.isDate(day, inSameDayAs: selected), isToday = days.calendar.isDate(day, inSameDayAs: today)
		return Button { select(day) } label: {
			Text(day, format: .verbatim("\(day: .defaultDigits)", timeZone: .current, calendar: days.calendar))
				.font(.system(size: 18, weight: isSelected ? .semibold : .regular))
				.foregroundStyle(isSelected ? (isToday ? .white : Color(.systemBackground)) : isToday ? .red : days.calendar.isDateInWeekend(day) ? .secondary : .primary)
				.frame(width: 35, height: 35)
				.background { if isSelected { Circle().fill(isToday ? .red : .primary) } }
				.frame(maxWidth: .infinity, maxHeight: .infinity)
				.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.accessibilityLabel(Text(day, format: .dateTime.month().day().weekday(.wide)))
		.accessibilityAddTraits(isSelected ? .isSelected : [])
	}
}

struct WeekdayNames: View {
	let days: DayIndex

	var body: some View {
		HStack(spacing: 0) {
			ForEach(0 ..< 7, id: \.self) { i in
				Text(days.date(i), format: .dateTime.weekday(.abbreviated))
					.font(.system(size: 10, weight: .semibold))
					.foregroundStyle(days.calendar.isDateInWeekend(days.date(i)) ? .secondary : .primary)
					.frame(maxWidth: .infinity)
			}
		}
		.accessibilityHidden(true)
	}
}
