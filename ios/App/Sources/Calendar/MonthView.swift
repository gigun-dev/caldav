import CalDAVSync
import SwiftUI

/// 月の画面の「詳細」の見せ方。仕様は docs/modeling/20 の 2 節。
struct MonthView: View {
	private let model: CalendarModel
	private let days: DayIndex
	private let tints: [String: Color]
	private let notice: AccountNotice
	private let bar: CalendarBar
	private let openDay: () -> Void
	@State private var position: ScrollPosition
	/// 見出しに出す月。
	@State private var current: Int
	/// この画面で押した日。下に見えている次の月の日を押しても、送らない。
	@State private var opened: Date?

	init(model: CalendarModel, days: DayIndex, tints: [String: Color], notice: AccountNotice, bar: CalendarBar, openDay: @escaping () -> Void) {
		(self.model, self.days, self.tints, self.notice, self.bar, self.openDay) = (model, days, tints, notice, bar, openDay)
		let index = days.monthIndex(model.selected)
		_position = State(initialValue: ScrollPosition(id: index, anchor: .top))
		_current = State(initialValue: index)
	}

	var body: some View {
		ScrollView {
			LazyVStack(spacing: 0) {
				ForEach(days.months, id: \.self) { index in
					MonthSection(month: days.month(index), next: days.month(index + 1), calendar: days.calendar, bars: model.bars, tints: tints, select: select) { current = index }
				}
			}
			.scrollTargetLayout()
		}
		.scrollIndicators(.hidden)
		.scrollPosition($position)
		.onChange(of: current) { _, index in model.show(month: days.month(index)) }
		// 日の画面で別の月へ移っていたら、戻ったときにその月を見せる。
		.onChange(of: model.selected) { _, day in if day != opened { scroll(to: day) } }
		.safeAreaBar(edge: .top, spacing: 0) {
			VStack(spacing: 0) {
				WeekdayNames(days: days).padding(.bottom, 6)
				notice.font(.footnote).padding(.bottom, 6)
				Divider()
			}
		}
		.navigationBarTitleDisplayMode(.inline)
		.toolbar { bar.content(month: days.month(current), showToday: showToday) }
	}

	private func select(_ day: Date) {
		opened = day
		model.select(day)
		openDay()
	}

	private func showToday(_ today: Date) {
		opened = days.calendar.startOfDay(for: today)
		model.select(today)
		scroll(to: today)
	}

	private func scroll(to day: Date) {
		let index = days.monthIndex(day)
		withAnimation(abs(index - current) <= 2 ? .default : nil) { position.scrollTo(id: index, anchor: .top) }
	}
}

nonisolated enum MonthMetrics {
	static let row: CGFloat = 119
	/// 月の名前の高さ。
	static let title: CGFloat = 25
	static let firstBar: CGFloat = 54
	static let bar: CGFloat = 16
	static let lane: CGFloat = 19
	static let inset: CGFloat = 2.5
}

/// 1 か月分の週と、次の月の名前。
///
/// 次の月の名前をこちらに置くのは、月の頭へ送ったときに 1 週目が上端に来るようにするため。
private struct MonthSection: View {
	let month: Date
	let next: Date
	let calendar: Calendar
	let bars: [Date: MonthBars]
	let tints: [String: Color]
	let select: (Date) -> Void
	let becameCurrent: () -> Void

	var body: some View {
		let column = firstColumn(next), top = lead(firstColumn(month)), bottom = lead(column)
		VStack(spacing: 0) {
			ForEach(MonthWeek.weeks(of: month, calendar: calendar)) { week in
				MonthWeekRow(week: week, bars: bars[week.id], calendar: calendar, tints: tints, select: select).equatable()
			}
			ColumnLayout(column: column) {
				Text(next, format: .dateTime.month(.wide)).font(.system(size: 20, weight: .bold)).fixedSize()
					.accessibilityAddTraits(.isHeader)
			}
			.frame(height: MonthMetrics.title)
			// 上端をくぐった名前が、曜日の後ろに透けて残らないようにする。
			.visualEffect { content, geometry in content.opacity(geometry.frame(in: .scrollView).minY < 0 ? 0 : 1) }
		}
		.onGeometryChange(for: Bool.self) { geometry in
			let frame = geometry.frame(in: .scrollView)
			return frame.minY - top <= 1 && frame.maxY - bottom > 1
		} action: { if $0 { becameCurrent() } }
	}

	private func firstColumn(_ month: Date) -> Int { (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7 }
	/// 見出しは、月の変わり目の週が上端に来たときに次の月へ変わる。その分だけ、月の頭より手前で切り替える。
	private func lead(_ column: Int) -> CGFloat { MonthMetrics.title + (column == 0 ? 0 : MonthMetrics.row) }
}

/// 7 等分した列の 1 つに、中央をそろえて置く。
private struct ColumnLayout: Layout {
	let column: Int

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }
	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		let width = bounds.width / 7
		for view in subviews {
			// 英語の「September」のように列より長い名前も、画面の端で切れないようにする。
			let half = view.sizeThatFits(.unspecified).width / 2 + MonthMetrics.inset
			let x = min(max(bounds.minX + width * (CGFloat(column) + 0.5), bounds.minX + half), bounds.maxX - half)
			view.place(at: CGPoint(x: x, y: bounds.midY), anchor: .center, proposal: .unspecified)
		}
	}
}

private struct MonthWeekRow: View, Equatable {
	let week: MonthWeek
	let bars: MonthBars?
	let calendar: Calendar
	let tints: [String: Color]
	let select: (Date) -> Void
	@Environment(\.today) private var today

	nonisolated static func == (a: Self, b: Self) -> Bool { a.week == b.week && a.bars == b.bars && a.tints == b.tints }

	var body: some View {
		GeometryReader { geometry in
			let width = geometry.size.width / 7
			ZStack(alignment: .topLeading) {
				Divider().frame(width: width * CGFloat(week.days.count))
				HStack(spacing: 0) {
					ForEach(week.days.indices, id: \.self) { dayButton($0).frame(width: width) }
				}
				ForEach(bars?.bars ?? []) { bar in
					MonthBarView(event: bar.occurrence, tint: tints[bar.occurrence.list] ?? .blue)
						.frame(width: width * CGFloat(bar.days.count) - MonthMetrics.inset * 2, height: MonthMetrics.bar)
						.offset(x: width * CGFloat(bar.days.lowerBound) + MonthMetrics.inset, y: MonthMetrics.firstBar + MonthMetrics.lane * CGFloat(bar.lane))
				}
			}
			.offset(x: width * CGFloat(week.column))
		}
		.frame(height: MonthMetrics.row)
	}

	private func dayButton(_ index: Int) -> some View {
		let day = week.days[index], isToday = calendar.isDate(day, inSameDayAs: today), more = bars?.more[index] ?? 0
		return Button { select(day) } label: {
			ZStack(alignment: .top) {
				Color.clear
				Text(day, format: .verbatim("\(day: .defaultDigits)", timeZone: .current, calendar: calendar))
					.font(.system(size: 20, weight: .semibold))
					.foregroundStyle(isToday ? .white : calendar.isDateInWeekend(day) ? .secondary : .primary)
					.frame(width: 39, height: 39)
					.background { if isToday { Circle().fill(.red) } }
					.padding(.top, 8)
				if more > 0 {
					Text(verbatim: "+\(more)").font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, MonthMetrics.firstBar + MonthMetrics.lane * 2 + 1)
				}
			}
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.accessibilityLabel(Text(day, format: .dateTime.month().day().weekday(.wide)))
		.accessibilityValue(summary(index, more: more))
	}

	private func summary(_ index: Int, more: Int) -> String {
		let titles = (bars?.bars ?? []).filter { $0.days.contains(index) }.sorted { $0.lane < $1.lane }.map(\.occurrence.displayTitle)
		return (titles + (more > 0 ? ["ほか\(more)件"] : [])).joined(separator: "、")
	}
}

/// 予定の帯。押す相手は日なので、帯では受け取らない。
private struct MonthBarView: View {
	let event: EventOccurrence
	let tint: Color

	var body: some View {
		HStack(spacing: 3) {
			if event.isAllDay {
				Image(systemName: "calendar").font(.system(size: 6, weight: .bold)).foregroundStyle(.white).frame(width: 11, height: 11).background(tint, in: .circle)
			}
			// 狭いので「…」にせず、右端をぼかして 1 文字でも多く見せる。
			ViewThatFits(in: .horizontal) {
				title
				title.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()
					.mask { HStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 12) } }
			}
		}
		.padding(.leading, 2)
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
		.background(tint.opacity(0.25))
		.clipShape(.rect(cornerRadius: event.isAllDay ? MonthMetrics.bar / 2 : 4))
		.allowsHitTesting(false)
		.accessibilityHidden(true)
	}

	private var title: some View {
		Text(event.displayTitle).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint.readable(0.5)).fixedSize()
	}
}
