import SwiftUI

@main
struct CalDAVClientApp: App {
	@State private var session = Session()

	var body: some Scene {
		WindowGroup {
			RootView().environment(session)
		}
	}
}
