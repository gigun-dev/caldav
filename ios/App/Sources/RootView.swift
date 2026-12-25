import SwiftUI

struct RootView: View {
	@Environment(Session.self) private var session
	@Environment(\.scenePhase) private var scenePhase

	var body: some View {
		Group {
			switch session.state {
			case .loading: ProgressView()
			case .signedOut: AccountSetupView()
			case .ready(let account): TaskListsView(account: account)
			case .failed: ContentUnavailableView("端末の保存先を開けません", systemImage: "externaldrive.badge.exclamationmark", description: Text("空き容量を確かめて、アプリを開き直してください。"))
			}
		}
		.task { session.open() }
		.onChange(of: scenePhase) {
			if scenePhase == .active, case .ready(let account) = session.state { account.syncSoon() }
		}
	}
}
