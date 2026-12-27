import AppIntents

/// コントロール「新規リマインダー」。純正はロック画面の上に入力欄だけを出すが、その仕組みは公開されていないので、アプリを開く。
struct CreateReminder: AppIntent {
	static let title: LocalizedStringResource = "リマインダーを作成"
	static let isDiscoverable = false
	static let supportedModes: IntentModes = .foreground(.immediate)
	static let allowedExecutionTargets: IntentExecutionTargets = .main

	@Dependency private var actions: WidgetActions

	@MainActor func perform() async throws -> some IntentResult {
		actions.create()
		return .result()
	}
}
