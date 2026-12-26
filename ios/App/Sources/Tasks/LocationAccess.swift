import CalDAVSync
import CoreLocation
import MapKit

/// 位置情報の許可。場所の通知は、許可がないと iOS が見張らない。
@Observable
final class LocationAccess: NSObject {
	enum Problem { case denied, reduced }

	private(set) var status = CLAuthorizationStatus.notDetermined
	private(set) var isPrecise = true
	/// 許可が変わったとき。
	@ObservationIgnored var changed: () -> Void = {}
	@ObservationIgnored private let manager = CLLocationManager()

	override init() {
		super.init()
		manager.delegate = self
		read()
	}

	/// 着いたことを知らせられるか。おおよその位置しか使えないと、iOS は場所を見張らない。
	var canMonitor: Bool { problem == nil && status != .notDetermined }
	var problem: Problem? {
		switch status {
		case .denied, .restricted: .denied
		case .notDetermined: nil
		default: isPrecise ? nil : .reduced
		}
	}

	/// まだ決めていなければ尋ねる。答えは `changed` で知らせる。
	func ask() { if status == .notDetermined { manager.requestWhenInUseAuthorization() } }

	private func read() { (status, isPrecise) = (manager.authorizationStatus, manager.accuracyAuthorization == .fullAccuracy) }
}

extension LocationAccess: CLLocationManagerDelegate {
	/// CLLocationManager は、作ったスレッド(メイン)で知らせる。
	nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
		MainActor.assumeIsolated {
			let old = (status, isPrecise)
			read()
			if old != (status, isPrecise) { changed() }
		}
	}
}

extension Place {
	/// 今いる場所。許可がまだなら尋ねる。
	static func current() async -> Place? {
		let session = CLServiceSession(authorization: .whenInUse)
		defer { session.invalidate() }
		guard let location = await location() else { return nil }
		// 通信できなくても、位置さえ分かれば鳴らせる。
		let item = try? await MKReverseGeocodingRequest(location: location)?.mapItems.first
		let (latitude, longitude) = (location.coordinate.latitude, location.coordinate.longitude)
		let address = item?.addressRepresentations
		return Place(title: address?.fullAddress(includingRegion: false, singleLine: true) ?? "マークした場所",
			address: address?.fullAddress(includingRegion: true, singleLine: false) ?? "", latitude: latitude, longitude: longitude)
	}

	private static func location() async -> CLLocation? {
		await withTaskGroup(of: CLLocation?.self) { group in
			group.addTask {
				var best: CLLocation?
				do {
					for try await update in CLLocationUpdate.liveUpdates() {
						if update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted || update.accuracyLimited { return nil }
						// 精度が負の位置は、無効な値。
						guard let location = update.location, location.horizontalAccuracy >= 0 else { continue }
						if location.horizontalAccuracy <= best?.horizontalAccuracy ?? .infinity { best = location }
						if location.horizontalAccuracy <= smallestRadius { break }
					}
				} catch {}
				return best
			}
			// 許可を尋ねている間も数える。答えた後にもう一度押せばよい。
			group.addTask { try? await Task.sleep(for: .seconds(20)); return nil }
			// 時間が来たら、それまでに分かった一番よい位置で決める。
			for await found in group {
				group.cancelAll()
				if let found { return found }
			}
			return nil
		}
	}

	init(_ item: MKMapItem) {
		// 広い公園などは、入口で鳴るように、地図が知っている広さを使う。純正も同じ値を書く。
		let radius = (item.placemark.region as? CLCircularRegion)?.radius ?? Self.smallestRadius
		self.init(title: item.name ?? "マークした場所", address: item.addressRepresentations?.fullAddress(includingRegion: true, singleLine: false) ?? "",
			latitude: item.location.coordinate.latitude, longitude: item.location.coordinate.longitude, radius: max(radius, Self.smallestRadius))
	}

	var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
	/// 住所を 1 行にしたもの。
	var addressLine: String { address.replacing("\n", with: " ") }
}
