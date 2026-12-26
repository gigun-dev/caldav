import Foundation
import Testing
@testable import CalDAVSync

private let garden = Place(title: "Shinjuku Gyoen", address: "160-0014\n東京都 新宿区\n内藤町11\n日本", latitude: 35.685694, longitude: 139.710402, radius: 684.175609)
/// 純正(iOS 27.3)が送った形。
private let apple = ["BEGIN:VALARM", "ACTION:DISPLAY", "DESCRIPTION:Reminder", "TRIGGER;VALUE=DATE-TIME:19760401T005545Z", "UID:old", "X-APPLE-PROXIMITY:ARRIVE",
	#"X-APPLE-STRUCTURED-LOCATION;VALUE=URI;X-ADDRESS=160-0014\\n東京都 新宿区\\n内藤町11\\n日本;X-APPLE-RADIUS=684.175609;X-APPLE-REFERENCEFRAME=1;X-TITLE=Shinjuku Gyoen:geo:35.685694,139.710402"#, "X-WR-ALARMUID:old", "END:VALARM"]
private let timer = ["BEGIN:VALARM", "ACTION:DISPLAY", "UID:timer", "TRIGGER;VALUE=DATE-TIME:20261225T080000Z", "END:VALARM"]

private extension TaskDocument {
	func placed(_ alert: PlaceAlert?) -> TaskDocument {
		var (document, details) = (self, details())
		details.place = alert
		document.apply(details, now: .now)
		return document
	}
	func line(_ name: String) -> String? { alarms.joined().first { $0.name == name }?.logical }
}

@Suite struct PlaceAlertTests {
	@Test func `純正が書いた場所を読み、同じ形で書く`() {
		let document = TaskDocument(ics("a", ["SUMMARY:A"] + apple))
		#expect(document.details().place == .arrive(garden))
		let left = document.placed(.leave(garden))
		#expect(left.line("X-APPLE-STRUCTURED-LOCATION") == document.line("X-APPLE-STRUCTURED-LOCATION"))
		#expect(left.line("X-APPLE-PROXIMITY") == "X-APPLE-PROXIMITY:DEPART")
		// 変えたら、別の通知になる。
		#expect(left.alarms.count == 1 && left.line("UID") != "UID:old")
		#expect(left.line("X-WR-ALARMUID")?.split(separator: ":").last == left.line("UID")?.split(separator: ":").last)
	}

	@Test func `場所を付け外ししても、時刻の通知は残る`() {
		let document = TaskDocument(ics("a", ["SUMMARY:A"] + timer))
		let placed = document.placed(.arrive(garden))
		#expect(placed.alarms.count == 2 && placed.details().place == .arrive(garden))
		#expect(placed.placed(nil).alarms.map { $0.map(\.logical) } == [timer])
	}

	@Test func `変えなければ、場所の通知は 1 バイトも変わらない`() {
		let document = TaskDocument(ics("a", ["SUMMARY:A"] + apple))
		#expect(document.placed(document.details().place).text == document.text)
	}

	@Test func `読めない場所の通知は、触らずに残す`() {
		let document = TaskDocument(ics("a", ["SUMMARY:A"] + apple.map { $0.replacing("geo:35.685694,139.710402", with: "x") }))
		#expect(document.details().place == nil)
		#expect(document.placed(.enterCar).alarms.count == 2)
	}

	@Test(arguments: [#"A "B"; C, D: E"#, #"C:\new"#, "日本, 〒160-0014, 東京都"]) func `区切りの文字があっても、行が壊れない`(title: String) {
		let place = Place(title: title, address: title, latitude: -0.5, longitude: 139)
		let read = TaskDocument(TaskDocument(ics("a", "SUMMARY:A")).placed(.arrive(place)).text).details().place?.place
		#expect(read?.title == title.replacing("\"", with: "").replacing("\\", with: "＼"))
		#expect(read?.latitude == -0.5 && read?.longitude == 139 && read?.radius == Place.smallestRadius)
	}

	@Test func `車での通知は、読むことも書くこともできる`() {
		let document = TaskDocument(ics("a", "SUMMARY:A")).placed(.leaveCar)
		#expect(document.details().place == .leaveCar && document.line("X-APPLE-PROXIMITY") == "X-APPLE-PROXIMITY:DISCONNECT")
		#expect(document.line("X-APPLE-STRUCTURED-LOCATION") == nil)
	}

	@Test func `重なった同じ通知はまとめて替え、別の場所の通知は残す`() {
		let other = apple.map { $0.replacing("ARRIVE", with: "DEPART").replacing("35.6", with: "36.6") }
		let document = TaskDocument(ics("a", ["SUMMARY:A"] + apple + apple + other))
		#expect(document.placed(nil).alarms.map { $0.map(\.logical) } == [other])
		let changed = document.placed(.leave(garden))
		#expect(changed.details().place == .leave(garden) && changed.alarms.count == 2)
	}

	// MARK: 競合

	private let due = ["DUE;TZID=Asia/Tokyo:20261225T170000"]

	@Test func `端末で場所を、他の端末で期日を変えたら、両方が残る`() throws {
		let base = ics("a", ["SUMMARY:A"] + timer + due), remote = ics("a", ["SUMMARY:A", "DUE;TZID=Asia/Tokyo:20261226T170000"] + timer.map { $0.replacing("1225", with: "1226") })
		let result = merge(base: base, local: TaskDocument(base).placed(.arrive(garden)).text, remote: remote)
		let merged = TaskDocument(try #require(result.text))
		#expect(result.alternatives.isEmpty)
		#expect(merged.value("DUE") == "20261226T170000" && merged.alarms.count == 2 && merged.details().place == .arrive(garden))
		#expect(merged.text.contains("TRIGGER;VALUE=DATE-TIME:20261226T080000Z"))
	}

	@Test func `場所を両方で変えたら、採らなかった方を残し、選び直せる`() throws {
		let base = ics("a", ["SUMMARY:A"] + timer), document = TaskDocument(base)
		let result = merge(base: base, local: document.placed(.arrive(garden)).text, remote: document.placed(.enterCar).text)
		guard case .field(let group, let lines) = try #require(result.alternatives.first) else { return #expect(Bool(false)) }
		var merged = TaskDocument(try #require(result.text))
		#expect(group == "place" && result.alternatives.count == 1 && merged.details().place == .arrive(garden))
		merged.restore(.place, lines, zonesFrom: nil)
		#expect(merged.details().place == .enterCar && merged.alarms.count == 2)
	}

	@Test func `前の版が日時の組に残した場所の通知は、重ねない`() {
		var document = TaskDocument(ics("a", ["SUMMARY:A"] + apple))
		document.restore(.schedule, due + [timer, apple].map { $0.joined(separator: "\n") }, zonesFrom: nil)
		#expect(document.alarms.count == 2 && document.details().place == .arrive(garden))
		var removed = TaskDocument(ics("a", "SUMMARY:A"))
		removed.restore(.schedule, due + [timer, apple].map { $0.joined(separator: "\n") }, zonesFrom: nil)
		#expect(removed.details().place == .arrive(garden))
	}
}
