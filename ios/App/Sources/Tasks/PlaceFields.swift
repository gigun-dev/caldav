import CalDAVSync
import SwiftUI

/// 詳細画面の「場所」。オンにすると、純正と同じく現在地で始める。
struct PlaceFields: View {
	private enum Source: Equatable { case current, known(KnownPlace), enterCar, leaveCar, custom }

	@Binding var alert: PlaceAlert?
	@Binding var picksPlace: Bool
	@State private var isOn: Bool
	@State private var source: Source?
	/// 現在地を調べている間だけ値がある。
	@State private var search: UUID?
	@State private var hasFailed = false
	private let known = KnownPlaces()
	@AppStorage(Notifier.Setting.enteredCar) private var hasEnteredCar = false
	@AppStorage(Notifier.Setting.leftCar) private var hasLeftCar = false
	@Environment(Session.self) private var session
	@Environment(\.openURL) private var openURL

	init(alert: Binding<PlaceAlert?>, picksPlace: Binding<Bool>) {
		(_alert, _picksPlace, _isOn) = (alert, picksPlace, State(initialValue: alert.wrappedValue != nil))
		let source: Source? = switch alert.wrappedValue {
		case .enterCar: .enterCar
		case .leaveCar: .leaveCar
		default: nil
		}
		_source = State(initialValue: source)
	}

	private var problem: LocationAccess.Problem? { isOn && (alert == nil || alert?.place != nil || source == .current) ? session.notifier.location.problem : nil }

	/// 開いたときの場所と「カスタム」で選んだ場所は、登録した場所と同じ位置なら、そのボタンに印を付ける。
	private var selected: Source? {
		if let source, source != .custom { return source }
		return known.kind(of: alert?.place).map(Source.known) ?? source
	}

	/// 一度も呼ばれていなければ、まだ用意していないとみなす。
	private var needsAutomation: Bool { isOn && (alert == .enterCar && !hasEnteredCar || alert == .leaveCar && !hasLeftCar) }

	var body: some View {
		Section {
			HStack {
				IconRow("場所", "location").accessibilityHidden(true)
				Spacer()
				Toggle("場所", isOn: Binding { isOn } set: { turn($0) }).labelsHidden()
			}
			.task(id: search) { await find() }
			if isOn {
				ScrollView(.horizontal) {
					HStack(spacing: 20) {
						choice("現在地", "location.fill", .current) { findCurrent() }
						ForEach(known.registered, id: \.kind) { kind, place in
							choice(kind.name, kind.image, .known(kind), color: kind.color) { choose(.alert(at: place, leaving: alert?.isLeaving ?? false), .known(kind)) }
						}
						choice("乗車時", "car.fill", .enterCar, color: .blue) { choose(.enterCar, .enterCar) }
						choice("降車時", "car.fill", .leaveCar, color: .blue) { choose(.leaveCar, .leaveCar) }
						choice("カスタム", "ellipsis", .custom) { pick() }
					}
				}
				.scrollIndicators(.hidden)
				.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
				if search != nil {
					LabeledContent("現在地を調べています") { ProgressView() }
				} else if let alert { chosen(alert) }
			}
			if problem != nil { LocationSettingsButton() }
			if needsAutomation { Button("ショートカットを開く") { if let url = URL(string: "shortcuts://") { openURL(url) } } }
		} header: { Text("場所") } footer: {
			if let problem {
				Text(problem.message)
			} else if hasFailed {
				Text("現在地が分かりませんでした。もう一度試すか、「カスタム」で場所を選んでください。")
			} else if needsAutomation {
				Text("鳴らすには、はじめに一度だけ用意が要ります。「ショートカット」の「オートメーション」で＋を押し、CarPlay か Bluetooth の「\(alert == .enterCar ? "接続されている" : "接続解除されている")とき」を選びます。続けて、このアプリの「車のリマインダーを知らせる」を「\(alert == .enterCar ? "車に乗ったとき" : "車から降りたとき")」で追加してください。")
			}
		}
	}

	private func choice(_ title: String, _ image: String, _ kind: Source, color: Color = .gray, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			VStack(spacing: 6) {
				Image(systemName: image).font(.title3).foregroundStyle(.white).frame(width: 48, height: 48).background(color, in: .circle).accessibilityHidden(true)
				Text(title).font(.caption)
					.padding(.horizontal, 8).padding(.vertical, 2)
					.foregroundStyle(selected == kind ? .white : .primary)
					.background(selected == kind ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: .capsule)
			}
		}
		.buttonStyle(.plain)
		.accessibilityAddTraits(selected == kind ? .isSelected : [])
	}

	@ViewBuilder private func chosen(_ alert: PlaceAlert) -> some View {
		if let place = alert.place {
			HStack {
				Button { pick() } label: {
					IconRow("\(place.title)", "mappin.circle.fill", color: .red).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
				}
				.buttonStyle(.plain)
				Picker("鳴らすとき", selection: Binding { alert.isLeaving } set: { self.alert = .alert(at: place, leaving: $0) }) {
					Text("到着時").tag(false)
					Text("出発時").tag(true)
				}
				.labelsHidden().fixedSize()
			}
		} else {
			IconRow("\(alert.label)", "car.circle.fill", color: .blue)
		}
	}

	private func turn(_ on: Bool) {
		isOn = on
		if on { return findCurrent() }
		(alert, search, source, hasFailed) = (nil, nil, nil, false)
	}

	private func findCurrent() { (source, search, hasFailed) = (.current, UUID(), false) }

	private func choose(_ alert: PlaceAlert, _ source: Source) { (self.alert, self.source, search, hasFailed) = (alert, source, nil, false) }

	private func pick() { (source, search, hasFailed, picksPlace) = (.custom, nil, false, true) }

	private func find() async {
		guard search != nil else { return }
		let place = await Place.current()
		guard !Task.isCancelled else { return }
		if let place { alert = .alert(at: place, leaving: alert?.isLeaving ?? false) }
		(search, hasFailed) = (nil, place == nil)
	}
}

/// 位置情報の許可は、端末の設定でしか直せない。
struct LocationSettingsButton: View {
	@Environment(\.openURL) private var openURL

	var body: some View {
		Button("設定で位置情報を許可") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
	}
}

extension LocationAccess.Problem {
	var message: LocalizedStringKey {
		switch self {
		case .denied: "位置情報を使えないので、場所の通知は鳴りません。"
		case .reduced: "「正確な位置情報」がオフなので、場所の通知は鳴りません。"
		}
	}
}
