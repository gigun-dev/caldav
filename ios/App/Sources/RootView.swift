import SwiftUI

struct RootView: View {
	@Environment(Session.self) private var session
	@Environment(\.scenePhase) private var scenePhase

	var body: some View {
		Group {
			switch session.state {
			case .loading: ProgressView()
			case .signedOut: AccountSetupView()
			case .ready(let account): AccountView(account: account)
			case .failed: ContentUnavailableView("端末の保存先を開けません", systemImage: "externaldrive.badge.exclamationmark", description: Text("空き容量を確かめて、アプリを開き直してください。"))
			}
		}
		.task { session.open() }
		.onChange(of: scenePhase) {
			guard scenePhase == .active, case .ready(let account) = session.state else { return }
			account.syncSoon()
			// ウィジェットに渡すのは今日から先の分だけ。予定が変わらなくても、開くたびに延ばす。
			Task { await account.updateWidgets() }
		}
	}
}
