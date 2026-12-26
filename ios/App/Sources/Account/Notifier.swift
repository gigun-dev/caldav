import CalDAVSync
import CoreLocation
import SwiftUI
import UserNotifications

/// 通知の予約と、押されたときの受け取り。仕様は docs/modeling/21。
@Observable
final class Notifier: NSObject {
	enum Setting {
		static let tasks = "notifiesTasks", events = "notifiesEvents", allDay = "notifiesAllDay", allDayMinutes = "allDayMinutes"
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

	@ObservationIgnored private var last: Task<Void, Never>?
	/// アカウントを消した後の保存先。残った処理が後から呼んでも、もう予約しない。
	@ObservationIgnored private var retired: AlertPlanner?
	@ObservationIgnored private var planner: AlertPlanner?
	private static let category = "task", completeAction = "complete"

	override init() {
		super.init()
		location.changed = { [weak self] in
			guard let self, let planner else { return }
			Task { await self.refresh(planner, mayAsk: false) }
		}
		let center = UNUserNotificationCenter.current()
		// 起動が終わる前に渡さないと、終了している間に押された通知を受け取れない。
		center.delegate = self
		center.setNotificationCategories([
			UNNotificationCategory(identifier: Self.category, actions: [UNNotificationAction(identifier: Self.completeAction, title: "実行済みにする")], intentIdentifiers: []),
		])
	}

	/// 予約を、今の内容に合わせる。重ねて呼ばれても順に行い、古い内容で上書きしない。
	func refresh(_ planner: AlertPlanner, mayAsk: Bool = true) async {
		let previous = last
		if planner !== retired { self.planner = planner }
		let task = Task {
			await previous?.value
			guard let plan = try? await planner.plan(now: .now, options: Self.options), planner !== retired else { return }
			await schedule(plan, mayAsk: mayAsk)
		}
		last = task
		await task.value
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
		if mayAsk, !plan.alerts.isEmpty, await center.notificationSettings().authorizationStatus == .notDetermined {
			_ = try? await center.requestAuthorization(options: [.alert, .sound])
		}
		isDenied = await center.notificationSettings().authorizationStatus == .denied
		hasPlaces = plan.alerts.contains { $0.date == nil }
		// 答えを待たない。閉じている間は尋ねる表示が出ず、待つと後の予約がすべて止まる。答えが出たら、もう一度ここへ来る。
		if mayAsk, hasPlaces { location.ask() }
		// 許可がないうちに予約すると、後で許可しても鳴らない。
		let alerts = plan.alerts.filter { $0.date != nil || location.canMonitor }

		let wanted = Dictionary(alerts.map { ($0.id, $0) }) { first, _ in first }
		let pending = Set(await center.pendingNotificationRequests().map(\.identifier))
		center.removePendingNotificationRequests(withIdentifiers: pending.subtracting(wanted.keys).sorted())
		for alert in alerts where !pending.contains(alert.id) { try? await center.add(alert.request(category: alert.canComplete ? Self.category : "")) }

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
		completionHandler([.banner, .list, .sound])
	}

	nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
		let target = AlertTarget(response.notification.request.content.userInfo), action = response.actionIdentifier
		Task { @MainActor in
			if let target {
				if action == Self.completeAction { await complete(target) } else if action == UNNotificationDefaultActionIdentifier { opened = target }
			}
			completionHandler()
		}
	}
}

private extension PlannedAlert {
	func request(category: String) -> UNNotificationRequest {
		let content = UNMutableNotificationContent()
		(content.title, content.body, content.sound, content.categoryIdentifier, content.threadIdentifier) = (title, body, .default, category, list)
		content.userInfo = info
		return UNNotificationRequest(identifier: id, content: content, trigger: systemTrigger)
	}

	private var systemTrigger: UNNotificationTrigger {
		switch trigger {
		case .time(let date): Self.trigger(at: date)
		case .arrive(let place): Self.trigger(for: place, id: id, leaving: false)
		case .leave(let place): Self.trigger(for: place, id: id, leaving: true)
		}
	}

	/// 済ませるまでは、着くたびに鳴らす。通りかかっただけの 1 度で終わると、用のあるときに鳴らない。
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
