import AppIntents

/// 車とつながったこと・切れたことを、「ショートカット」のオートメーションから受け取る。
/// 純正は iOS 内部の合図で知るが、ほかのアプリは閉じている間に受け取れない。CarPlay の権限は、運転用のアプリにしか出ない。
struct RingCarReminders: AppIntent {
	static let title: LocalizedStringResource = "車のリマインダーを知らせる"
	static let description = IntentDescription("「乗車時」か「降車時」を付けたリマインダーを知らせます。CarPlay や車の Bluetooth のオートメーションに追加して使います。")
	static let supportedModes: IntentModes = .background

	@Parameter(title: "きっかけ", default: .entered) var moment: CarMoment
	@Dependency private var session: Session

	static var parameterSummary: some ParameterSummary { Summary("\(\.$moment)のリマインダーを知らせる") }

	@MainActor func perform() async throws -> some IntentResult {
		UserDefaults.standard.set(true, forKey: moment == .left ? Notifier.Setting.leftCar : Notifier.Setting.enteredCar)
		try await session.ringCar(leaving: moment == .left)
		return .result()
	}
}

enum CarMoment: String, AppEnum {
	case entered, left
	static let typeDisplayRepresentation: TypeDisplayRepresentation = "きっかけ"
	static let caseDisplayRepresentations: [CarMoment: DisplayRepresentation] = [.entered: "車に乗ったとき", .left: "車から降りたとき"]
}
