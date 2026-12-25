import CalDAVSync
import SwiftUI

/// 日の画面。仕様は docs/modeling/20 の 3 節。
struct CalendarView: View {
	private let account: Account
	private let showReminders: () -> Void
	private let enterPassword: () -> Void
	@State private var model: CalendarModel
	@State private var position = ScrollPosition(edge: .top)
	@State private var visible = VisibleSpan()
	/// 横に送って見えている日。
	@State private var page: Int?
	@State private var isChoosingCalendars = false
	@State private var isShowingIncomplete = false
	private let days = DayIndex()

	private static let hiddenKey = "hiddenCalendars"

	init(account: Account, showReminders: @escaping () -> Void, enterPassword: @escaping () -> Void) {
		(self.account, self.showReminders, self.enterPassword) = (account, showReminders, enterPassword)
		let model = CalendarModel(store: account.store, hidden: Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? []))
		_model = State(initialValue: model)
		_page = State(initialValue: days.index(model.selected))
	}

	private var schedule: DaySchedule { model.agenda.days[model.selected] ?? DaySchedule() }
	private var tints: [String: Color] { Dictionary(uniqueKeysWithValues: account.lists.map { ($0.href, $0.tint) }) }

	var body: some View {
		NavigationStack {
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
			.toolbar { toolbar }
			.sheet(isPresented: $isChoosingCalendars) { CalendarsView(calendars: calendars, hidden: model.hidden, setHidden: setHidden) }
			.sheet(isPresented: $isShowingIncomplete) { IncompleteEventsView(events: model.agenda.incomplete) }
		}
		.onAppear { scrollToNow() }
		.task { await model.run() }
	}

	private var calendars: [TaskList] { account.lists.filter(\.holdsEvents) }

	private var pager: some View {
		ScrollView(.horizontal) {
			LazyHStack(spacing: 0) {
				ForEach(days.range, id: \.self) { index in
					let day = days.date(index)
					DayTimeline(day: day, blocks: model.agenda.days[day]?.timed ?? [], tints: tints).containerRelativeFrame(.horizontal)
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
			AccountNotice(account: account, enterPassword: enterPassword).font(.footnote).padding(.bottom, 6)
			Divider()
			if !schedule.allDay.isEmpty {
				AllDayEvents(events: schedule.allDay, tints: tints).id(model.selected)
				Divider()
			}
		}
	}

	@ToolbarContentBuilder private var toolbar: some ToolbarContent {
		ToolbarItem(placement: .principal) {
			HStack(spacing: 4) {
				Text(model.selected, format: .dateTime.year()).foregroundStyle(.tertiary)
				Text(model.selected, format: .dateTime.month(.wide))
			}
			.font(.title2.bold())
			.accessibilityElement(children: .combine)
			.accessibilityAddTraits(.isHeader)
		}
		if !model.agenda.incomplete.isEmpty {
			ToolbarItem(placement: .topBarTrailing) {
				Button("繰り返しを表示できない予定", systemImage: "exclamationmark.triangle") { isShowingIncomplete = true }.tint(.orange)
			}
		}
		ToolbarItem(placement: .bottomBar) {
			TimelineView(.everyMinute) { context in
				Button { select(context.date); withAnimation { scrollToNow() } } label: {
					VStack(spacing: 0) {
						Text(context.date, format: .dateTime.weekday(.abbreviated)).font(.system(size: 9, weight: .semibold))
						Text(context.date, format: .verbatim("\(day: .defaultDigits)", timeZone: .current, calendar: .current)).font(.system(size: 16, weight: .medium))
					}
				}
				.accessibilityLabel("今日")
			}
		}
		ToolbarSpacer(.flexible, placement: .bottomBar)
		ToolbarItemGroup(placement: .bottomBar) {
			Button("カレンダー", systemImage: "calendar") { isChoosingCalendars = true }
			Button("リマインダー", systemImage: "checklist", action: showReminders)
		}
	}

	private func select(_ day: Date) {
		guard !days.calendar.isDate(day, inSameDayAs: model.selected) else { return }
		model.select(day)
	}

	private func setHidden(_ hidden: Set<String>) {
		UserDefaults.standard.set(hidden.sorted(), forKey: Self.hiddenKey)
		Task { await model.setHidden(hidden) }
	}

	private func scrollToNow() {
		position.scrollTo(y: max(0, DayMetrics.y(DayMetrics.minute(.now)) - 200))
	}
}

/// 日の画面を、日の通し番号で送る。
struct DayIndex {
	let calendar: Calendar = {
		var calendar = Calendar(identifier: .gregorian)
		calendar.firstWeekday = Calendar.current.firstWeekday
		return calendar
	}()
	/// 前後およそ 100 年。
	let range = -36500 ..< 36500
	private let origin: Date

	/// 起点は、2000 年の最初の週の初めの日。週の番号は 7 で割るだけで決まる。
	init() {
		let start = calendar.date(from: DateComponents(year: 2000, month: 1, day: 5)) ?? .now
		origin = calendar.dateInterval(of: .weekOfYear, for: start)?.start ?? start
	}

	func date(_ index: Int) -> Date { calendar.date(byAdding: .day, value: index, to: origin).map(calendar.startOfDay) ?? origin }
	func index(_ day: Date) -> Int { calendar.dateComponents([.day], from: origin, to: calendar.startOfDay(for: day)).day ?? 0 }
	func week(_ index: Int) -> Int { Int((Double(index) / 7).rounded(.down)) }
}

extension View {
	/// 指で送ったら `select` を呼び、選んでいるものが外から変わったら、そこまで送る。
	/// `position` は、選んでいるものの位置で始める。空で始めると、最初の配置で端の日を選びかねない。
	///
	/// `scrollPosition(id:)` に計算した Binding を渡すと、外から変わったときに送られないことがあった(iOS 27.3)。
	func follows(_ selected: Int, position: Binding<Int?>, select: @escaping (Int) -> Void) -> some View {
		scrollPosition(id: position)
			.onChange(of: position.wrappedValue) { _, new in if let new, new != selected { select(new) } }
			.onChange(of: selected) { old, new in
				guard position.wrappedValue != new else { return }
				// 遠くへ移るときに動かすと、間の日を延々と通り過ぎる。
				withAnimation(abs(new - old) == 1 ? .default : nil) { position.wrappedValue = new }
			}
	}
}
