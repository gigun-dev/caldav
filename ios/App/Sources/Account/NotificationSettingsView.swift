import SwiftUI

/// 通知のオン・オフ。日付だけのリマインダーの時刻は、純正の「今日の通知」に合わせる。
struct NotificationSettingsView: View {
	let account: Account
	@Environment(Session.self) private var session
	@Environment(\.dismiss) private var dismiss
	@Environment(\.openURL) private var openURL
	@Environment(\.scenePhase) private var scenePhase
	@AppStorage(Notifier.Setting.tasks) private var tasks = true
	@AppStorage(Notifier.Setting.events) private var events = true
	@AppStorage(Notifier.Setting.allDay) private var allDay = true
	@AppStorage(Notifier.Setting.allDayMinutes) private var minutes = Notifier.Setting.usualMinutes

	var body: some View {
		NavigationStack {
			Form {
				if session.notifier.isDenied {
					Section {
						Button("設定で通知を許可") { if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) } }
					} footer: { Text("端末の設定で、このアプリの通知がオフになっています。") }
				}
				if session.notifier.hasPlaces, let problem = session.notifier.location.problem {
					Section { LocationSettingsButton() } footer: { Text(problem.message) }
				}
				Section {
					Toggle("リマインダー", isOn: $tasks)
					Toggle("カレンダー", isOn: $events)
				}
				Section {
					Toggle("今日の通知", isOn: $allDay)
					if allDay { DatePicker("時刻", selection: time, displayedComponents: .hourAndMinute) }
				} header: { Text("終日のリマインダー") } footer: { Text("時刻を決めていないリマインダーを、期日のこの時刻に知らせます。") }
				.disabled(!tasks)
			}
			.navigationTitle("通知")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了", systemImage: "checkmark") { dismiss() } } }
		}
		// 端末の設定で許可して戻ってきたとき。
		.task(id: scenePhase) { if scenePhase == .active { await session.notifier.refresh(account.planner, mayAsk: false) } }
		.onChange(of: [tasks ? 1 : 0, events ? 1 : 0, allDay ? 1 : 0, minutes]) { Task { await session.notifier.refresh(account.planner) } }
	}

	private var time: Binding<Date> {
		Binding { Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now } set: {
			let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
			minutes = (parts.hour ?? 9) * 60 + (parts.minute ?? 0)
		}
	}
}
