import Foundation

/// 一度登録しておき、選ぶだけで場所の通知に使えるもの。仕様は docs/modeling/18 の 5 節。
public enum KnownPlace: String, CaseIterable, Sendable {
	case home, work

	public var name: String {
		switch self {
		case .home: "自宅"
		case .work: "勤務先"
		}
	}

	/// 登録する形。名前は、選んだ建物や住所ではなく「自宅」にする。
	public func place(at place: Place) -> Place {
		Place(title: name, address: place.address.isEmpty ? place.title : place.address, latitude: place.latitude, longitude: place.longitude, radius: place.radius)
	}
}

extension Place {
	/// 同じ場所か。純正と同じく、名前ではなく位置で見る。保存すると緯度と経度は小数 6 桁に丸まる。
	public func isSameSpot(as other: Place) -> Bool {
		abs(latitude - other.latitude) < 0.000_001 && abs(longitude - other.longitude) < 0.000_001
	}
}
