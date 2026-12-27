import AppIntents

/// ウィジェットの丸。保存先を開けるのはアプリだけなので、アプリの側で動かす。
struct CompleteReminder: AppIntent {
	static let title: LocalizedStringResource = "リマインダーを実行済みにする"
	static let isDiscoverable = false
	static let supportedModes: IntentModes = .background
	static let allowedExecutionTargets: IntentExecutionTargets = .main

	@Parameter(title: "リマインダー") var href: String
	@Parameter(title: "期日") var occurrence: String?
	@Dependency private var actions: WidgetActions

	init() {}
	init(href: String, occurrence: String?) { (self.href, self.occurrence) = (href, occurrence) }

	@MainActor func perform() async throws -> some IntentResult {
		await actions.complete(href, occurrence)
		return .result()
	}
}

/// アプリの処理を、ウィジェットの側からも見える形で渡す。
nonisolated final class WidgetActions: Sendable {
	let complete: @MainActor @Sendable (String, String?) async -> Void
	/// 新しいリマインダーを書き始める画面を開く。
	let create: @MainActor @Sendable () -> Void

	init(complete: @escaping @MainActor @Sendable (String, String?) async -> Void, create: @escaping @MainActor @Sendable () -> Void) { (self.complete, self.create) = (complete, create) }
}
