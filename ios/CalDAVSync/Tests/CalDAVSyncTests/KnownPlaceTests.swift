import Foundation
import Testing
@testable import CalDAVSync

struct KnownPlaceTests {
	private let station = Place(title: "東京駅", address: "東京都千代田区\n丸の内1丁目9", latitude: 35.681_236_49, longitude: 139.767_124_51, radius: 250)

	@Test func `登録すると名前を替え、住所と範囲は残す`() {
		let home = KnownPlace.home.place(at: station)
		#expect(home == Place(title: "自宅", address: "東京都千代田区\n丸の内1丁目9", latitude: station.latitude, longitude: station.longitude, radius: 250))
		#expect(KnownPlace.work.place(at: Place(title: "丸の内ビル", latitude: 1, longitude: 2)).address == "丸の内ビル")
	}

	@Test func `保存して読み直した場所も、登録した場所と同じとみなす`() throws {
		var document = TaskDocument("BEGIN:VCALENDAR\r\nBEGIN:VTODO\r\nUID:a\r\nEND:VTODO\r\nEND:VCALENDAR\r\n")
		let home = KnownPlace.home.place(at: station)
		document.setPlaceAlert(.arrive(home))
		let saved = try #require(TaskDocument(document.text).placeAlert?.place)
		#expect(saved.title == "自宅" && saved.isSameSpot(as: home))
		#expect(!saved.isSameSpot(as: Place(title: "自宅", latitude: 35.6813, longitude: 139.7671)))
	}

	@Test func `端末に保存した登録を読み直せる`() throws {
		let home = KnownPlace.home.place(at: station)
		#expect(try JSONDecoder().decode(Place.self, from: JSONEncoder().encode(home)) == home)
	}
}
