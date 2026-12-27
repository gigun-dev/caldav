import CalDAVSync
import SwiftUI

/// 登録した自宅と勤務先。住所なので、サーバーには送らず、この端末だけに置く。
struct KnownPlaces: DynamicProperty {
	@AppStorage("homePlace") private var home: Data?
	@AppStorage("workPlace") private var work: Data?

	subscript(kind: KnownPlace) -> Place? {
		get { (kind == .home ? home : work).flatMap { try? JSONDecoder().decode(Place.self, from: $0) } }
		nonmutating set {
			let data = newValue.flatMap { try? JSONEncoder().encode($0) }
			switch kind {
			case .home: home = data
			case .work: work = data
			}
		}
	}

	var registered: [(kind: KnownPlace, place: Place)] { KnownPlace.allCases.compactMap { kind in self[kind].map { (kind, $0) } } }

	func kind(of place: Place?) -> KnownPlace? { place.flatMap { place in registered.first { $0.place.isSameSpot(as: place) }?.kind } }
}

extension KnownPlace {
	var image: String {
		switch self {
		case .home: "house.fill"
		case .work: "briefcase.fill"
		}
	}

	var color: Color {
		switch self {
		case .home: .cyan
		case .work: .brown
		}
	}
}

/// 自宅と勤務先の登録。純正は連絡先の「自分の情報」から読むが、iOS は他のアプリに、連絡先のどれが自分かを教えない。
struct KnownPlacesView: View {
	private let known = KnownPlaces()

	var body: some View {
		Form {
			Section {
				ForEach(KnownPlace.allCases, id: \.self) { kind in
					NavigationLink {
						PlacePicker(alert: Binding { known[kind].map(PlaceAlert.arrive) } set: { known[kind] = $0?.place.map(kind.place) }, registering: kind)
					} label: {
						HStack(spacing: 12) {
							Image(systemName: kind.image).font(.footnote).foregroundStyle(.white).frame(width: 32, height: 32).background(kind.color, in: .circle).accessibilityHidden(true)
							VStack(alignment: .leading, spacing: 2) {
								Text(kind.name)
								Text(known[kind]?.addressLine ?? "未登録").font(.caption).foregroundStyle(.secondary)
							}
						}
					}
					.swipeActions { if known[kind] != nil { Button("削除", systemImage: "trash", role: .destructive) { known[kind] = nil } } }
				}
			} footer: {
				Text("登録すると、リマインダーの「場所」で選べます。住所はこの端末だけに保存し、選んだリマインダーにだけ書き込みます。")
			}
		}
		.navigationTitle("自宅と勤務先")
		.navigationBarTitleDisplayMode(.inline)
	}
}
