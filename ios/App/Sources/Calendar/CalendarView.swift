import CalDAVSync
import SwiftUI

/// 月の画面と、その上に重なる日の画面。仕様は docs/modeling/20。
struct CalendarView: View {
	private enum Screen: Hashable { case day }

	private let account: Account
	private let showReminders: () -> Void
	private let enterPassword: () -> Void
	private let setNotifications: () -> Void
	@Environment(Session.self) private var session
	@State private var model: CalendarModel
	@State private var path = [Screen.day]
	@State private var isChoosingCalendars = false
	@State private var isShowingNotices = false
	@State private var opened: EventDraft?
	@State private var today = Date.now
	private let days = DayIndex()

	private static let hiddenKey = "hiddenCalendars"

	init(account: Account, showReminders: @escaping () -> Void, enterPassword: @escaping () -> Void, setNotifications: @escaping () -> Void) {
		(self.account, self.showReminders, self.enterPassword, self.setNotifications) = (account, showReminders, enterPassword, setNotifications)
		_model = State(initialValue: CalendarModel(store: account.store, hidden: Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? [])))
	}

	var body: some View {
		let tints = Dictionary(uniqueKeysWithValues: account.lists.map { ($0.href, $0.tint) })
		let notice = AccountNotice(account: account, enterPassword: enterPassword)
		let calendars = account.lists.filter(\.holdsEvents), writable = calendars.filter(\.canHoldNewEvents)
		// 隠しているカレンダーに作ると、保存した予定が見えない。
		let target = writable.first { !model.hidden.contains($0.href) } ?? writable.first
		let bar = CalendarBar(hasNotices: !model.agenda.notices.isEmpty, showNotices: { isShowingNotices = true }, chooseCalendars: { isChoosingCalendars = true }, showReminders: showReminders,
			add: target.map { list in { opened = model.newEvent(in: list.href) } })
		NavigationStack(path: $path) {
			MonthView(model: model, days: days, tints: tints, notice: notice, bar: bar) { path = [.day] }
				.navigationDestination(for: Screen.self) { _ in
					DayView(model: model, days: days, tints: tints, notice: notice, bar: bar, writable: Set(writable.map(\.href)), newEvents: target?.href, opened: $opened, syncSoon: account.syncSoon)
				}
		}
		.sheet(isPresented: $isChoosingCalendars) { CalendarsView(calendars: calendars, hidden: model.hidden, setHidden: setHidden, setNotifications: { isChoosingCalendars = false; setNotifications() }) }
		.sheet(isPresented: $isShowingNotices) { EventNoticesView(model: model, syncSoon: account.syncSoon) }
		.sheet(item: $opened) { EventSheet(draft: $0, model: model, calendars: calendars, tints: tints, syncSoon: account.syncSoon) }
		.environment(\.today, today)
		.onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in today = .now }
		.task { await model.run() }
		.onChange(of: session.notifier.opened, initial: true) { _, target in
			guard let target, target.kind == .event, let start = target.start else { return }
			session.notifier.opened = nil
			(path, isChoosingCalendars, isShowingNotices) = ([.day], false, false)
			Task { opened = await model.open(target.href, startingAt: start) }
		}
	}

	private func setHidden(_ hidden: Set<String>) {
		UserDefaults.standard.set(hidden.sorted(), forKey: Self.hiddenKey)
		Task { await model.setHidden(hidden) }
	}
}

extension TaskList {
	/// 予定を書き込めるカレンダー。サーバーから消えたものには作れない。
	var canHoldNewEvents: Bool { holdsEvents && isWritable && !isMissing }
}

extension EnvironmentValues {
	/// 今日。画面を出したまま日付が変わっても、今日の印を移す。
	@Entry var today = Date.now
}

/// どちらの画面にも出す、見出しと下の帯。
struct CalendarBar {
	let hasNotices: Bool
	let showNotices: () -> Void
	let chooseCalendars: () -> Void
	let showReminders: () -> Void
	/// 書けるカレンダーがなければ nil。
	let add: (() -> Void)?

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
		if hasNotices {
			ToolbarItem(placement: .topBarTrailing) {
				Button("確認が必要な予定", systemImage: "exclamationmark.triangle", action: showNotices).tint(.orange)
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
		ToolbarSpacer(.flexible, placement: .bottomBar)
		ToolbarItem(placement: .bottomBar) { Button("予定を追加", systemImage: "plus") { add?() }.disabled(add == nil) }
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
