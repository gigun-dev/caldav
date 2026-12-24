// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "CalDAVSync",
	// アプリは iOS 27 以降。macOS は `swift test` を Simulator なしで回すためだけに入れてある。
	platforms: [.iOS("27.0"), .macOS(.v15)],
	products: [.library(name: "CalDAVSync", targets: ["CalDAVSync"])],
	targets: [
		.target(name: "CalDAVSync", swiftSettings: [.enableUpcomingFeature("NonisolatedNonsendingByDefault")]),
		.testTarget(name: "CalDAVSyncTests", dependencies: ["CalDAVSync"]),
	]
)
