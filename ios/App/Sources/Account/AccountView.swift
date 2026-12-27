import SwiftUI

/// 登録済みのアカウントの画面。リマインダーとカレンダーを切り替える。
struct AccountView: View {
	enum Screen: String { case reminders, calendar }

	let account: Account
	@AppStorage("screen") private var screen = Screen.reminders
	@State private var isEnteringPassword = false
	@State private var isSettingNotifications = false
	@Environment(Session.self) private var session
	/// 終日の予定の日付は時間帯で変わる。画面ごと作り直す。
	@State private var timeZone = TimeZone.current.identifier

	var body: some View {
		Group {
			switch screen {
			case .reminders: TaskListsView(account: account, showCalendar: { screen = .calendar }, enterPassword: { isEnteringPassword = true }, setNotifications: { isSettingNotifications = true })
			case .calendar: CalendarView(account: account, showReminders: { screen = .reminders }, enterPassword: { isEnteringPassword = true }, setNotifications: { isSettingNotifications = true }).id(timeZone)
			}
		}
		.sheet(isPresented: $isEnteringPassword) { PasswordView(account: account) }
		.sheet(isPresented: $isSettingNotifications) { NotificationSettingsView(account: account) }
		.onChange(of: session.notifier.opened, initial: true) { _, target in
			guard let target else { return }
			(isEnteringPassword, isSettingNotifications) = (false, false)
			screen = target.kind == .task ? .reminders : .calendar
		}
		.onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
			timeZone = TimeZone.current.identifier
			Task { await account.updateWidgets() }
		}
		.task { await account.run() }
		.task { await account.sync() }
		.task { await account.keepNotifications(session.notifier) }
		.task { await account.keepWidgets() }
	}
}

extension View {
	/// 書きかけの間は、下に払っても、通知を押しても閉じない。
	func keepsEdits(_ hasChanges: Bool) -> some View { modifier(KeepsEdits(hasChanges: hasChanges)) }
}

private struct KeepsEdits: ViewModifier {
	let hasChanges: Bool
	@State private var id = UUID()
	@Environment(Session.self) private var session

	func body(content: Content) -> some View {
		content
			.interactiveDismissDisabled(hasChanges)
			.onChange(of: hasChanges, initial: true) { if hasChanges { session.notifier.editing.insert(id) } else { session.notifier.editing.remove(id) } }
			.onDisappear { session.notifier.editing.remove(id) }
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
