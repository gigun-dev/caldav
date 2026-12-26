import CalDAVSync
import SwiftUI

/// 日の画面。仕様は docs/modeling/20 の 3 節。
struct DayView: View {
	private let model: CalendarModel
	private let days: DayIndex
	private let tints: [String: Color]
	private let notice: AccountNotice
	private let bar: CalendarBar
	private let open: (EventOccurrence) -> Void
	@State private var position = ScrollPosition(y: DayView.nowOffset)
	@State private var visible = VisibleSpan()
	/// 横に送って見えている日。
	@State private var page: Int?

	init(model: CalendarModel, days: DayIndex, tints: [String: Color], notice: AccountNotice, bar: CalendarBar, open: @escaping (EventOccurrence) -> Void) {
		(self.model, self.days, self.tints, self.notice, self.bar, self.open) = (model, days, tints, notice, bar, open)
		_page = State(initialValue: days.index(model.selected))
	}

	private var schedule: DaySchedule { model.agenda.days[model.selected] ?? DaySchedule() }

	var body: some View {
		ScrollView {
			pager.frame(height: DayMetrics.height)
		}
		.scrollPosition($position)
		.onScrollGeometryChange(for: ClosedRange<CGFloat>.self) { geometry in
			let top = geometry.visibleRect.minY + geometry.contentInsets.top
			return top ... max(top, geometry.visibleRect.maxY)
		} action: { visible.range = $1 }
		.overlay { HiddenBlockLines(blocks: schedule.timed, visible: visible, tints: tints) }
		.safeAreaBar(edge: .top, spacing: 0) { header }
		.navigationBarTitleDisplayMode(.inline)
		.toolbar { bar.content(month: model.selected) { select($0); withAnimation { scrollToNow() } } }
		.onAppear { scrollToNow() }
	}

	private var pager: some View {
		ScrollView(.horizontal) {
			LazyHStack(spacing: 0) {
				ForEach(days.range, id: \.self) { index in
					let day = days.date(index)
					DayTimeline(day: day, blocks: model.agenda.days[day]?.timed ?? [], tints: tints, open: open).containerRelativeFrame(.horizontal)
				}
			}
			.scrollTargetLayout()
		}
		.scrollTargetBehavior(.paging)
		.scrollIndicators(.hidden)
		.follows(days.index(model.selected), position: $page) { select(days.date($0)) }
	}

	private var header: some View {
		VStack(spacing: 0) {
			WeekStrip(days: days, selected: model.selected, select: select)
			notice.font(.footnote).padding(.bottom, 6)
			Divider()
			if !schedule.allDay.isEmpty {
				AllDayEvents(events: schedule.allDay, tints: tints, open: open).id(model.selected)
				Divider()
			}
		}
	}

	private func select(_ day: Date) {
		guard !days.calendar.isDate(day, inSameDayAs: model.selected) else { return }
		model.select(day)
	}

	private static var nowOffset: CGFloat { max(0, DayMetrics.y(DayMetrics.minute(.now)) - 200) }
	private func scrollToNow() { position.scrollTo(y: Self.nowOffset) }
}
