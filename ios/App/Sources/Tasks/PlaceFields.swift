import CalDAVSync
import SwiftUI

/// 詳細画面の「場所」。オンにすると、純正と同じく現在地で始める。
struct PlaceFields: View {
	private enum Source { case current, custom }

	@Binding var alert: PlaceAlert?
	@Binding var picksPlace: Bool
	@State private var isOn: Bool
	@State private var source: Source?
	/// 現在地を調べている間だけ値がある。
	@State private var search: UUID?
	@State private var hasFailed = false
	@Environment(Session.self) private var session

	init(alert: Binding<PlaceAlert?>, picksPlace: Binding<Bool>) {
		(_alert, _picksPlace, _isOn) = (alert, picksPlace, State(initialValue: alert.wrappedValue != nil))
	}

	private var problem: LocationAccess.Problem? { isOn && (alert == nil || alert?.place != nil) ? session.notifier.location.problem : nil }

	var body: some View {
		Section {
			HStack {
				IconRow("場所", "location").accessibilityHidden(true)
				Spacer()
				Toggle("場所", isOn: Binding { isOn } set: { turn($0) }).labelsHidden()
			}
			.task(id: search) { await find() }
			if isOn {
				HStack(spacing: 24) {
					choice("現在地", "location.fill", .current) { findCurrent() }
					choice("カスタム", "ellipsis", .custom) { pick() }
				}
				.frame(maxWidth: .infinity)
				if search != nil {
					LabeledContent("現在地を調べています") { ProgressView() }
				} else if let alert { chosen(alert) }
			}
			if problem != nil { LocationSettingsButton() }
		} header: { Text("場所") } footer: {
			if let problem {
				Text(problem.message)
			} else if hasFailed {
				Text("現在地が分かりませんでした。もう一度試すか、「カスタム」で場所を選んでください。")
			} else if isOn, let alert, alert.place == nil {
				Text("車での通知は、このアプリでは鳴りません。")
			}
		}
	}

	private func choice(_ title: LocalizedStringKey, _ image: String, _ kind: Source, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			VStack(spacing: 6) {
				Image(systemName: image).font(.title3).foregroundStyle(.white).frame(width: 48, height: 48).background(.gray, in: .circle).accessibilityHidden(true)
				Text(title).font(.caption)
					.padding(.horizontal, 8).padding(.vertical, 2)
					.foregroundStyle(source == kind ? .white : .primary)
					.background(source == kind ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: .capsule)
			}
		}
		.buttonStyle(.plain)
		.accessibilityAddTraits(source == kind ? .isSelected : [])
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
