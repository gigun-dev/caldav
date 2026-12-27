import AppIntents
import BackgroundTasks
import CalDAVSync
import SwiftUI

@main
struct CalDAVClientApp: App {
	@State private var session: Session
	@Environment(\.scenePhase) private var scenePhase
	private static let refresh = "dev.gigun.caldav-client.refresh"

	init() {
		let session = Session()
		_session = State(initialValue: session)
		AppDependencyManager.shared.add(dependency: session)
		AppDependencyManager.shared.add(dependency: WidgetActions { await session.complete($0, occurrence: $1) } create: { session.notifier.opened = .newTask })
	}

	var body: some Scene {
		WindowGroup {
			RootView().environment(session)
				.onOpenURL { if let target = WidgetLink.target(in: $0) { session.notifier.opened = target } }
		}
		.onChange(of: scenePhase) { if scenePhase == .background { Task { await Self.scheduleRefresh() } } }
		.backgroundTask(.appRefresh(Self.refresh)) {
			// 先に次を頼む。途中で止められても、続きが途切れない。
			await Self.scheduleRefresh()
			await session.refreshInBackground()
		}
	}

	/// いつ動かすかは iOS が決める。早くても 15 分後。
	private static func scheduleRefresh() async {
		let request = BGAppRefreshTaskRequest(identifier: refresh)
		request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
		try? await BGTaskScheduler.shared.submitTaskRequest(request)
	}
}
