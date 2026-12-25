import SwiftUI

/// 登録済みのアカウントの画面。リマインダーとカレンダーを切り替える。
struct AccountView: View {
	enum Screen: String { case reminders, calendar }

	let account: Account
	@AppStorage("screen") private var screen = Screen.reminders
	@State private var isEnteringPassword = false
	/// 終日の予定の日付は時間帯で変わる。画面ごと作り直す。
	@State private var timeZone = TimeZone.current.identifier

	var body: some View {
		Group {
			switch screen {
			case .reminders: TaskListsView(account: account, showCalendar: { screen = .calendar }, enterPassword: { isEnteringPassword = true })
			case .calendar: CalendarView(account: account, showReminders: { screen = .reminders }, enterPassword: { isEnteringPassword = true }).id(timeZone)
			}
		}
		.sheet(isPresented: $isEnteringPassword) { PasswordView(account: account) }
		.onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in timeZone = TimeZone.current.identifier }
		.task { await account.run() }
		.task { await account.sync() }
	}
}

/// 同期が止まっていることの知らせ。
struct AccountNotice: View {
	let account: Account
	let enterPassword: () -> Void

	var body: some View {
		if account.needsPassword {
			Button("パスワードを入れ直す", systemImage: "key", action: enterPassword).foregroundStyle(.red)
		} else if account.isOverdue {
			Label("1 日以上、サーバーに送れていない変更があります", systemImage: "exclamationmark.icloud").foregroundStyle(.orange)
		}
	}
}
