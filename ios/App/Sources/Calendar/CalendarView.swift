import CalDAVSync
import SwiftUI

/// 月の画面と、その上に重なる日の画面。仕様は docs/modeling/20。
struct CalendarView: View {
	private enum Screen: Hashable { case day }

	private let account: Account
	private let showReminders: () -> Void
	private let enterPassword: () -> Void
	@State private var model: CalendarModel
	@State private var path = [Screen.day]
	@State private var isChoosingCalendars = false
	@State private var isShowingIncomplete = false
	@State private var today = Date.now
	private let days = DayIndex()

	private static let hiddenKey = "hiddenCalendars"

	init(account: Account, showReminders: @escaping () -> Void, enterPassword: @escaping () -> Void) {
		(self.account, self.showReminders, self.enterPassword) = (account, showReminders, enterPassword)
		_model = State(initialValue: CalendarModel(store: account.store, hidden: Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? [])))
	}

	var body: some View {
		let tints = Dictionary(uniqueKeysWithValues: account.lists.map { ($0.href, $0.tint) })
		let notice = AccountNotice(account: account, enterPassword: enterPassword)
		let bar = CalendarBar(hasIncomplete: !model.agenda.incomplete.isEmpty, showIncomplete: { isShowingIncomplete = true }, chooseCalendars: { isChoosingCalendars = true }, showReminders: showReminders)
		NavigationStack(path: $path) {
			MonthView(model: model, days: days, tints: tints, notice: notice, bar: bar) { path = [.day] }
				.navigationDestination(for: Screen.self) { _ in DayView(model: model, days: days, tints: tints, notice: notice, bar: bar) }
		}
		.sheet(isPresented: $isChoosingCalendars) { CalendarsView(calendars: account.lists.filter(\.holdsEvents), hidden: model.hidden, setHidden: setHidden) }
		.sheet(isPresented: $isShowingIncomplete) { IncompleteEventsView(events: model.agenda.incomplete) }
		.environment(\.today, today)
		.onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in today = .now }
		.task { await model.run() }
	}

	private func setHidden(_ hidden: Set<String>) {
		UserDefaults.standard.set(hidden.sorted(), forKey: Self.hiddenKey)
		Task { await model.setHidden(hidden) }
	}
}

extension EnvironmentValues {
	/// 今日。画面を出したまま日付が変わっても、今日の印を移す。
	@Entry var today = Date.now
}

/// どちらの画面にも出す、見出しと下の帯。
struct CalendarBar {
	let hasIncomplete: Bool
	let showIncomplete: () -> Void
	let chooseCalendars: () -> Void
	let showReminders: () -> Void

	@ToolbarContentBuilder func content(month: Date, showToday: @escaping (Date) -> Void) -> some ToolbarContent {
		ToolbarItem(placement: .principal) {
			HStack(spacing: 4) {
				Text(month, format: .dateTime.year()).foregroundStyle(.tertiary)
				Text(month, format: .dateTime.month(.wide))
			}
			.font(.title2.bold())
			.accessibilityElement(children: .combine)
			.accessibilityAddTraits(.isHeader)
		}
		if hasIncomplete {
			ToolbarItem(placement: .topBarTrailing) {
				Button("繰り返しを表示できない予定", systemImage: "exclamationmark.triangle", action: showIncomplete).tint(.orange)
			}
		}
		ToolbarItem(placement: .bottomBar) {
			TimelineView(.everyMinute) { context in
				Button { showToday(context.date) } label: {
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
			Button("カレンダー", systemImage: "calendar", action: chooseCalendars)
			Button("リマインダー", systemImage: "checklist", action: showReminders)
		}
	}
}

/// 日・週・月の通し番号。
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

	/// 1900 年 1 月から 2100 年 12 月まで。
	let months = -1200 ..< 1212
	func month(_ index: Int) -> Date { calendar.date(from: DateComponents(year: 2000, month: 1 + index, day: 1)) ?? origin }
	func monthIndex(_ day: Date) -> Int {
		let parts = calendar.dateComponents([.year, .month], from: day)
		return ((parts.year ?? 2000) - 2000) * 12 + (parts.month ?? 1) - 1
	}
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
