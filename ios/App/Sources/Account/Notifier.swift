import CalDAVSync
import CoreLocation
import SwiftUI
import UserNotifications

/// 通知の予約と、押されたときの受け取り。仕様は docs/modeling/21。
@Observable
final class Notifier: NSObject {
	enum Setting {
		static let tasks = "notifiesTasks", events = "notifiesEvents", allDay = "notifiesAllDay", allDayMinutes = "allDayMinutes"
		/// 車の乗り降りで、ショートカットから呼ばれたことがある。
		static let enteredCar = "enteredCar", leftCar = "leftCar"
		static let usualMinutes = 9 * 60
	}

	/// 端末の設定で、このアプリの通知が切られている。
	private(set) var isDenied = false
	/// 場所で鳴らすものがある。
	private(set) var hasPlaces = false
	let location = LocationAccess()
	/// 書きかけの画面。入れ替わるときは、前の画面が後から閉じることがあるので、画面ごとに数える。
	var editing: Set<UUID> = []
	private var tapped: AlertTarget?
	/// 押された通知。画面を移したら nil に戻す。書きかけを閉じるまでは渡さない。先に移ると、書いた内容が消える。
	var opened: AlertTarget? {
		get { editing.isEmpty ? tapped : nil }
		set { tapped = newValue }
	}
	/// 「実行済みにする」が押された。
	@ObservationIgnored var complete: (AlertTarget) async -> Void = { _ in }
	/// 「1時間後にリマインダー」などが押された。
	@ObservationIgnored var snooze: (AlertTarget, Snooze) async -> Void = { _, _ in }

	@ObservationIgnored private var last: Task<Void, Never>?
	/// アカウントを消した後の保存先。残った処理が後から呼んでも、もう予約しない。
	@ObservationIgnored private var retired: AlertPlanner?
	@ObservationIgnored private var planner: AlertPlanner?
	private static let completeAction = "complete"
	/// 選択肢は、通知ごとではなく、名前を付けた組で前もって渡す決まり。
	fileprivate static func category(_ snoozes: [Snooze]) -> String { (["task"] + snoozes.map(\.rawValue)).joined(separator: "-") }
	private static func menu(_ snoozes: [Snooze]) -> UNNotificationCategory {
		let complete = UNNotificationAction(identifier: completeAction, title: "実行済みにする", icon: .init(systemImageName: "largecircle.fill.circle"))
		return UNNotificationCategory(identifier: category(snoozes), actions: [complete] + snoozes.map(action), intentIdentifiers: [])
	}

	fileprivate static let eventCategory = "event"
	private static var eventMenu: UNNotificationCategory { UNNotificationCategory(identifier: eventCategory, actions: [action(.again)], intentIdentifiers: []) }
	private static func action(_ snooze: Snooze) -> UNNotificationAction { UNNotificationAction(identifier: snooze.rawValue, title: snooze.title, icon: .init(systemImageName: snooze.symbol)) }

	override init() {
		super.init()
		location.changed = { [weak self] in
			guard let self, let planner else { return }
			Task { await self.refresh(planner, mayAsk: false) }
		}
		let center = UNUserNotificationCenter.current()
		// 起動が終わる前に渡さないと、終了している間に押された通知を受け取れない。
		center.delegate = self
		center.setNotificationCategories(Set(Snooze.menus.map(Self.menu) + [Self.eventMenu]))
	}

	/// 予約を、今の内容に合わせる。重ねて呼ばれても順に行い、古い内容で上書きしない。
	func refresh(_ planner: AlertPlanner, mayAsk: Bool = true) async {
		let previous = last
		if planner !== retired { self.planner = planner }
		let task = Task {
			await previous?.value
			guard let plan = try? await planner.plan(now: .now, options: Self.options, placeLimit: location.canMonitor ? 20 : 0), planner !== retired else { return }
			await schedule(plan, mayAsk: mayAsk)
		}
		last = task
		await task.value
	}

	/// 車とつながったか切れたとき。同じ通知が残っていれば、出し直さない。
	/// 比べるのはリマインダーではなく通知。時刻の通知が残っているだけで車の通知まで止めると、頼まれた知らせを失う。
	func ringCar(_ planner: AlertPlanner, leaving: Bool) async throws {
		let previous = last
		let task = Task {
			await previous?.value
			let plan = try await planner.plan(now: .now, options: AlertOptions(tasks: Self.options.tasks, events: false))
			guard planner !== retired else { return }
			let center = UNUserNotificationCenter.current()
			let shown = Set(await center.deliveredNotifications().map(\.request.identifier))
			for alert in plan.carAlerts where alert.trigger == (leaving ? .leaveCar : .enterCar) && !shown.contains(alert.id) { try await center.add(alert.request) }
		}
		// アカウントを消すときに、出し終わるのを待ってから片付けられるようにする。
		last = Task { _ = await task.result }
		try await task.value
	}

	/// アカウントを消したとき。
	func clear(_ planner: AlertPlanner) async {
		(retired, tapped, self.planner, hasPlaces) = (planner, nil, nil, false)
		await last?.value
		UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
		UNUserNotificationCenter.current().removeAllDeliveredNotifications()
	}

	private static var options: AlertOptions {
		let defaults = UserDefaults.standard
		defaults.register(defaults: [Setting.tasks: true, Setting.events: true, Setting.allDay: true, Setting.allDayMinutes: Setting.usualMinutes])
		return AlertOptions(tasks: defaults.bool(forKey: Setting.tasks), events: defaults.bool(forKey: Setting.events),
			allDayMinutes: defaults.bool(forKey: Setting.allDay) ? defaults.integer(forKey: Setting.allDayMinutes) : nil)
	}

	private func schedule(_ plan: AlertPlan, mayAsk: Bool) async {
		let center = UNUserNotificationCenter.current()
		// 鳴らすものができてから尋ねる。始めに尋ねると、何のためか分からない。
		if mayAsk, !plan.alerts.isEmpty || plan.hasPlaces || !plan.carAlerts.isEmpty, await center.notificationSettings().authorizationStatus == .notDetermined {
			_ = try? await center.requestAuthorization(options: [.alert, .sound])
		}
		isDenied = await center.notificationSettings().authorizationStatus == .denied
		hasPlaces = plan.hasPlaces
		// 答えを待たない。閉じている間は尋ねる表示が出ず、待つと後の予約がすべて止まる。答えが出たら、もう一度ここへ来る。
		if mayAsk, hasPlaces { location.ask() }

		let wanted = Dictionary(plan.alerts.map { ($0.id, $0) }) { first, _ in first }
		let pending = Set(await center.pendingNotificationRequests().map(\.identifier))
		center.removePendingNotificationRequests(withIdentifiers: pending.subtracting(wanted.keys).sorted())
		for alert in plan.alerts where !pending.contains(alert.id) { try? await center.add(alert.request) }

		// 済ませたか、期日を変えたリマインダーの通知を、通知センターに残さない。
		let stale = await center.deliveredNotifications().map(\.request).filter { request in
			guard let target = AlertTarget(request.content.userInfo), target.kind == .task else { return false }
			return plan.openTasks[target.href].map { $0 != target.start } ?? true
		}
		center.removeDeliveredNotifications(withIdentifiers: stale.map(\.identifier))
	}
}

extension Notifier: UNUserNotificationCenterDelegate {
	/// アプリを開いている間も、ほかのアプリと同じように出す。
	nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
		completionHandler(notification.request.content.interruptionLevel == .passive ? .list : [.banner, .list, .sound])
	}

	nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
		let target = AlertTarget(response.notification.request.content.userInfo), action = response.actionIdentifier
		Task { @MainActor in
			if let target {
				if let choice = Snooze(rawValue: action) { await snooze(target, choice) } else if action == Self.completeAction { await complete(target) } else if action == UNNotificationDefaultActionIdentifier { opened = target }
			}
			completionHandler()
		}
	}
}

private extension Snooze {
	/// 純正と同じ絵。
	var symbol: String {
		switch self {
		case .hour, .afternoon, .again: "clock"
		case .morning, .tomorrowMorning: "sun.max"
		case .evening: "moon.stars"
		case .day, .week: "calendar"
		}
	}
}

private extension PlannedAlert {
	var request: UNNotificationRequest {
		let content = UNMutableNotificationContent()
		(content.title, content.body, content.sound, content.categoryIdentifier, content.threadIdentifier) = (title, body, level == .quiet ? nil : .default, category, list)
		content.interruptionLevel = switch level {
		case .quiet: .passive
		case .usual: .active
		case .urgent: .timeSensitive
		}
		content.userInfo = info
		return UNNotificationRequest(identifier: id, content: content, trigger: systemTrigger)
	}

	private var category: String {
		switch kind {
		case .task: canComplete ? Notifier.category(snoozes) : ""
		case .event: snoozes.isEmpty ? "" : Notifier.eventCategory
		}
	}

	private var systemTrigger: UNNotificationTrigger? {
		switch trigger {
		case .time(let date): Self.trigger(at: date)
		case .arrive(let place): Self.trigger(for: place, id: id, leaving: false)
		case .leave(let place): Self.trigger(for: place, id: id, leaving: true)
		case .enterCar, .leaveCar: nil
		}
	}

	/// 純正と同じく、済ませるまでは着くたびに鳴らす。
	private static func trigger(for place: Place, id: String, leaving: Bool) -> UNNotificationTrigger {
		let region = CLCircularRegion(center: place.coordinate, radius: min(place.radius, CLLocationManager().maximumRegionMonitoringDistance), identifier: id)
		(region.notifyOnEntry, region.notifyOnExit) = (!leaving, leaving)
		return UNLocationNotificationTrigger(region: region, repeats: true)
	}

	private static func trigger(at date: Date) -> UNNotificationTrigger {
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = .gmt
		// 時間帯も渡す。渡さないと、移動した先の時間帯で同じ時刻に鳴る。
		let parts = calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: date)
		return UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
	}
}
