import CalDAVSync
import MapKit
import SwiftUI

/// 場所を選び、着いたとみなす範囲を決める。選んだものは、すぐ詳細画面に写る。
struct PlacePicker: View {
	@Binding var alert: PlaceAlert?
	/// 自宅や勤務先を登録しているとき。場所と範囲だけを決める。
	private let registering: KnownPlace?
	private let known = KnownPlaces()
	@State private var query = ""
	@State private var isSearching: Bool
	@State private var suggestions = PlaceSuggestions()
	/// 選んだものの位置を調べている間だけ値がある。
	@State private var pending: Choice?
	@State private var hasFailed = false

	private enum Choice: Hashable { case current, found(MKLocalSearchCompletion) }

	init(alert: Binding<PlaceAlert?>, registering: KnownPlace? = nil) {
		(_alert, self.registering) = (alert, registering)
		// 選んだ後に開いたら、範囲を直せるように地図を見せる。
		_isSearching = State(initialValue: alert.wrappedValue?.place == nil)
	}

	private var isBlank: Bool { query.allSatisfy(\.isWhitespace) }

	var body: some View {
		VStack(spacing: 0) {
			List {
				if isBlank {
					row("現在地", "", "location.circle.fill", .gray, .current)
					if registering == nil {
						ForEach(known.registered, id: \.kind) { kind, place in
							Button {
								alert = .alert(at: place, leaving: alert?.isLeaving ?? false)
								(pending, isSearching) = (nil, false)
							} label: {
								PlaceRow(title: kind.name, detail: place.addressLine, image: kind.image, color: kind.color, isRound: true) { if chosen == kind { checkmark } }
							}
							.buttonStyle(.plain)
							.accessibilityAddTraits(chosen == kind ? .isSelected : [])
						}
					}
					if let place = alert?.place, chosen == nil {
						PlaceRow(title: place.title, detail: place.addressLine, image: "mappin.circle.fill", color: .red) { checkmark }
							.accessibilityElement(children: .combine).accessibilityAddTraits(.isSelected)
					}
					if registering == nil { NavigationLink("自宅と勤務先を登録") { KnownPlacesView() } }
				} else {
					ForEach(suggestions.found, id: \.self) { row($0.title, $0.subtitle, "mappin.circle.fill", .red, .found($0)) }
				}
			}
			.listStyle(.plain)
			if !isSearching, let alert, let place = alert.place {
				if registering == nil {
					Picker("鳴らすとき", selection: Binding { alert.isLeaving } set: { self.alert = .alert(at: place, leaving: $0) }) {
						Text("到着時").tag(false)
						Text("出発時").tag(true)
					}
					.pickerStyle(.segmented).fixedSize().padding(.vertical, 8)
				}
				RadiusMap(place: place) { radius in
					var place = place
					place.radius = radius
					self.alert = .alert(at: place, leaving: alert.isLeaving)
				}
				.frame(height: 280)
			}
		}
		.searchable(text: $query, isPresented: $isSearching, prompt: "検索または住所を入力")
		.onChange(of: query) { suggestions.search(query) }
		.task(id: pending) { await resolve() }
		// 登録の画面へ進むと調べるのは止まるが、値が残っていると、戻ったときに調べ直して場所を置き換える。
		.onDisappear { pending = nil }
		.alert("場所が分かりませんでした", isPresented: $hasFailed) {} message: { Text("通信と位置情報の許可を確かめて、もう一度試してください。") }
		.navigationTitle(registering?.name ?? "場所")
		.navigationBarTitleDisplayMode(.inline)
	}

	private var chosen: KnownPlace? { registering == nil ? known.kind(of: alert?.place) : nil }

	private var checkmark: some View { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint).accessibilityHidden(true) }

	private func row(_ title: String, _ detail: String, _ image: String, _ color: Color, _ choice: Choice) -> some View {
		Button { pending = choice } label: {
			PlaceRow(title: title, detail: detail, image: image, color: color) { if pending == choice { ProgressView() } }
		}
		.buttonStyle(.plain)
	}

	private func resolve() async {
		guard let pending else { return }
		let place = switch pending {
		case .current: await Place.current()
		case .found(let completion): try? await MKLocalSearch(request: .init(completion: completion)).start().mapItems.first.map { Place($0) }
		}
		guard !Task.isCancelled else { return }
		if let place {
			alert = .alert(at: place, leaving: alert?.isLeaving ?? false)
			(query, isSearching) = ("", false)
		}
		(self.pending, hasFailed) = (nil, place == nil)
	}
}

private struct PlaceRow<Accessory: View>: View {
	let title: String, detail: String, image: String, color: Color
	/// 絵に丸い地がないので、付ける。
	var isRound = false
	@ViewBuilder let accessory: Accessory

	var body: some View {
		HStack(spacing: 12) {
			Group {
				if isRound {
					Image(systemName: image).font(.footnote).foregroundStyle(.white).frame(width: 32, height: 32).background(color, in: .circle)
				} else {
					Image(systemName: image).font(.title).foregroundStyle(.white, color)
				}
			}
			.accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 2) {
				Text(title)
				if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
			}
			Spacer()
			accessory
		}
		.contentShape(.rect)
	}
}

/// 打つたびに出る候補。
@Observable
private final class PlaceSuggestions: NSObject, MKLocalSearchCompleterDelegate {
	private(set) var found: [MKLocalSearchCompletion] = []
	@ObservationIgnored private let completer = MKLocalSearchCompleter()

	override init() {
		super.init()
		completer.resultTypes = [.address, .pointOfInterest]
		completer.delegate = self
	}

	func search(_ query: String) {
		// 空のままだと、前の候補が残る。
		if query.allSatisfy(\.isWhitespace) { found = [] }
		completer.queryFragment = query
	}

	/// 作ったスレッド(メイン)で呼ばれる。
	nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) { MainActor.assumeIsolated { found = self.completer.results } }
	nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: any Error) { MainActor.assumeIsolated { found = [] } }
}

/// 範囲の円。右端の丸を横に動かして広さを変える。離すと、円に合わせて地図を映し直す。
private struct RadiusMap: View {
	let place: Place
	let resize: (Double) -> Void
	@State private var camera: MapCameraPosition
	@State private var dragged: Double?
	@State private var width = 0.0
	/// 地図の横幅が表す長さ。
	@State private var visibleMeters = 0.0

	init(place: Place, resize: @escaping (Double) -> Void) {
		(self.place, self.resize) = (place, resize)
		_camera = State(initialValue: Self.camera(place))
	}

	private var radius: Double { dragged ?? place.radius }
	private static func camera(_ place: Place) -> MapCameraPosition {
		.region(MKCoordinateRegion(center: place.coordinate, latitudinalMeters: place.radius * 5, longitudinalMeters: place.radius * 5))
	}

	private var metersPerDegree: Double { 111_320 * max(cos(place.latitude * .pi / 180), 0.01) }
	private var edge: CLLocationCoordinate2D { .init(latitude: place.latitude, longitude: place.longitude + radius / metersPerDegree) }

	private var text: String { radius < 1000 ? "\(Int((radius / 10).rounded()) * 10) m" : "\((radius / 1000).formatted(.number.precision(.fractionLength(0...1)))) km" }

	var body: some View {
		// 地図は動かせない。動かせると、円が画面の外へ出て丸をつかめなくなる。
		Map(position: $camera, interactionModes: []) {
			MapCircle(center: place.coordinate, radius: radius).foregroundStyle(.blue.opacity(0.2)).stroke(.blue, lineWidth: 3)
			Marker(place.title, coordinate: place.coordinate).tint(.red)
			Annotation("", coordinate: edge) { handle }.annotationTitles(.hidden)
		}
		.onMapCameraChange(frequency: .continuous) { visibleMeters = $0.region.span.longitudeDelta * metersPerDegree }
		.onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
		.onChange(of: place) { withAnimation { camera = Self.camera(place) } }
	}

	private var handle: some View {
		Circle().fill(.blue).frame(width: 26, height: 26)
			.frame(width: 44, height: 44).contentShape(.circle)
			.gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
				.onChanged { drag in if width > 0 { dragged = Self.limited(place.radius + drag.translation.width * visibleMeters / width) } }
				.onEnded { _ in
					if let dragged { resize(dragged) }
					dragged = nil
				})
			.accessibilityElement()
			.accessibilityLabel("リマインダーの半径")
			.accessibilityValue(text)
			.accessibilityAdjustableAction { resize(Self.limited(place.radius * ($0 == .increment ? 1.25 : 0.8))) }
	}

	private static func limited(_ radius: Double) -> Double { min(max(radius, Place.smallestRadius), Place.largestRadius) }
}
