import Foundation
import Testing
@testable import CalDAVSync

private let tokyo = TimeZone(identifier: "Asia/Tokyo")!, newYork = TimeZone(identifier: "America/New_York")!
private func date(_ text: String, _ zone: TimeZone) -> Date { Calendar.gregorian(zone).date(iCalendar: text)! }

/// Outlook の書き方。切り替えの規則を 1601 年から始める。
private let eastern = [
	"BEGIN:VTIMEZONE", "TZID:Eastern Standard Time",
	"BEGIN:STANDARD", "DTSTART:16010101T020000", "TZOFFSETFROM:-0400", "TZOFFSETTO:-0500", "RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=1SU;BYMONTH=11", "END:STANDARD",
	"BEGIN:DAYLIGHT", "DTSTART:16010101T020000", "TZOFFSETFROM:-0500", "TZOFFSETTO:-0400", "RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=2SU;BYMONTH=3", "END:DAYLIGHT", "END:VTIMEZONE",
]
private func fixed(_ id: String, _ offset: String) -> [String] {
	["BEGIN:VTIMEZONE", "TZID:\(id)", "BEGIN:STANDARD", "DTSTART:16010101T000000", "TZOFFSETFROM:\(offset)", "TZOFFSETTO:\(offset)", "END:STANDARD", "END:VTIMEZONE"]
}
private func event(_ zone: [String], _ lines: String...) -> String {
	(["BEGIN:VCALENDAR", "VERSION:2.0"] + zone + ["BEGIN:VEVENT", "UID:a", "DTSTAMP:20261225T000000Z", "SUMMARY:A"] + lines + ["END:VEVENT", "END:VCALENDAR"]).joined(separator: "\r\n") + "\r\n"
}
private func starts(_ text: String, _ from: String, _ to: String, device: TimeZone = tokyo) throws -> [Date] {
	try #require(CalendarEvent(text, device: device)).occurrences(in: DateInterval(start: date(from, .gmt), end: date(to, .gmt)), href: "a", list: "").map(\.start).sorted()
}

@Suite struct TimeZoneResolutionTests {
	@Test(arguments: ["Asia/Tokyo", "\"Asia/Tokyo\"", "/Asia/Tokyo", "/mozilla.org/20070129_1/Asia/Tokyo"]) func `名前に IANA の名前が入っていれば、それを使う`(_ id: String) throws {
		#expect(try starts(event([], "DTSTART;TZID=\(id):20270104T090000"), "20270101", "20270110", device: newYork) == [date("20270104T000000", .gmt)])
	}

	@Test func `知らない名前は、定義から時刻を決める`() throws {
		let text = event(fixed("Tokyo Standard Time", "+0900"), "DTSTART;TZID=Tokyo Standard Time:20270104T090000", "DTEND;TZID=Tokyo Standard Time:20270104T100000")
		#expect(try starts(text, "20270101", "20270110", device: newYork) == [date("20270104T000000", .gmt)])
		#expect(TaskDocument(text).taskLines(["DTSTART"]).first?.timeZone == tokyo)
	}

	@Test func `引用符で囲んだ名前と、読点を逃がした定義の名前は、同じもの`() throws {
		let text = event(fixed("(UTC+09:00) Osaka\\, Sapporo\\, Tokyo", "+0900"), "DTSTART;TZID=\"(UTC+09:00) Osaka, Sapporo, Tokyo\":20270104T090000")
		#expect(try starts(text, "20270101", "20270110", device: newYork) == [date("20270104T000000", .gmt)])
	}

	@Test func `繰り返しは夏時間をまたいでも現地の同じ時刻に来て、除いた回も効く`() throws {
		let id = "TZID=Eastern Standard Time"
		let text = event(eastern, "DTSTART;\(id):20270307T090000", "RRULE:FREQ=WEEKLY;COUNT=4", "EXDATE;\(id):20270321T090000")
		#expect(try starts(text, "20270101", "20270601") == ["20270307T140000", "20270314T130000", "20270328T130000"].map { date($0, .gmt) })
		#expect(TaskDocument(text).taskLines(["DTSTART"]).first?.timeZone == newYork)
	}

	@Test func `今の規則で書いた昔の予定も、今の回は正しい時刻に来る`() throws {
		// 2006 年までのアメリカは、今と切り替えの日が違う。
		let text = event(eastern, "DTSTART;TZID=Eastern Standard Time:20050103T090000", "RRULE:FREQ=WEEKLY")
		#expect(try starts(text, "20270705", "20270706") == [date("20270705T130000", .gmt)])
		#expect(try starts(text, "20270104", "20270105") == [date("20270104T140000", .gmt)])
	}

	@Test func `どの時間帯とも合わない定義は、書いてあるずれで読む`() throws {
		#expect(try starts(event(fixed("Custom", "+0717"), "DTSTART;TZID=Custom:20270104T090000"), "20270101", "20270110") == [date("20270104T014300", .gmt)])
	}

	@Test func `どの時間帯とも合わない夏時間の定義は、予定ごとに、その時のずれで読む`() throws {
		// 切り替えが 5 月と 9 月の時間帯はない。3 件目は、切り替わった日の夜。
		let zone = eastern.map { $0.replacing("Eastern Standard Time", with: "Custom").replacing("BYMONTH=11", with: "BYMONTH=9").replacing("BYMONTH=3", with: "BYMONTH=5") }
		for (local, utc) in [("20270104T090000", "20270104T140000"), ("20270704T090000", "20270704T130000"), ("20270509T200000", "20270510T000000"), ("20270104T090000", "20270104T140000")] {
			#expect(try starts(event(zone, "DTSTART;TZID=Custom:\(local)"), "20270101", "20280101") == [date(utc, .gmt)])
		}
	}

	@Test(arguments: ["UNTIL=20061029T060000Z", "COUNT=40"]) func `もう終わった規則は、最後の切り替えのずれが続く`(_ end: String) throws {
		let zone = ["BEGIN:VTIMEZONE", "TZID:Custom",
			"BEGIN:STANDARD", "DTSTART:19671029T020000", "TZOFFSETFROM:-0400", "TZOFFSETTO:-0500", "RRULE:FREQ=YEARLY;BYDAY=-1SU;BYMONTH=10;\(end)", "END:STANDARD",
			"BEGIN:DAYLIGHT", "DTSTART:19870405T020000", "TZOFFSETFROM:-0500", "TZOFFSETTO:-0400", "RRULE:FREQ=YEARLY;BYDAY=1SU;BYMONTH=4;UNTIL=20060402T070000Z", "END:DAYLIGHT", "END:VTIMEZONE"]
		#expect(try starts(event(zone, "DTSTART;TZID=Custom:20270704T090000"), "20270701", "20270710") == [date("20270704T140000", .gmt)])
	}

	@Test func `切り替えの時刻が 1 時間違っていても、規則に時刻が書いてあっても、同じ時間帯とみなす`() throws {
		// ロンドンの切り替えは 1 時(UTC)。ここでは 0 時と書いてある。
		let zone = ["BEGIN:VTIMEZONE", "TZID:Custom",
			"BEGIN:STANDARD", "DTSTART:19701025T010000", "TZOFFSETFROM:+0100", "TZOFFSETTO:+0000", "RRULE:FREQ=YEARLY;BYDAY=-1SU;BYMONTH=10;BYHOUR=1;BYMINUTE=0", "END:STANDARD",
			"BEGIN:DAYLIGHT", "DTSTART:19700329T000000", "TZOFFSETFROM:+0000", "TZOFFSETTO:+0100", "RRULE:FREQ=YEARLY;BYDAY=-1SU;BYMONTH=3", "END:DAYLIGHT", "END:VTIMEZONE"]
		// 2023 年は日曜から始まるので、週ごとの点も切り替えの日の 0 時に当たる。
		let text = event(zone, "DTSTART;TZID=Custom:20230101T090000", "RRULE:FREQ=WEEKLY")
		#expect(try starts(text, "20270705", "20270712") == [date("20270711T080000", .gmt)])
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["FREQ=HOURLY", "FREQ=HOURLY;COUNT=999999999", "FREQ=YEARLY;INTERVAL=100;BYDAY=SU,MO,TU,WE,TH,FR,SA"]) func `切り替えが多すぎる定義でも、読み込みが止まらない`(_ rule: String) throws {
		let zone = fixed("Custom", "+0900").flatMap { $0.hasPrefix("TZOFFSETTO") ? [$0, "RRULE:\(rule)"] : [$0] }
		#expect(try starts(event(zone, "DTSTART;TZID=Custom:20270104T090000"), "20270101", "20270110") == [date("20270104T000000", .gmt)])
	}

	@Test func `定義がないか読めなければ、端末の時間帯とみなす`() throws {
		let broken = ["BEGIN:VTIMEZONE", "TZID:Custom", "BEGIN:STANDARD", "DTSTART:19700101T000000", "TZOFFSETTO:abc", "END:STANDARD", "END:VTIMEZONE"]
		for zone in [[], broken] {
			#expect(try starts(event(zone, "DTSTART;TZID=Custom:20270104T090000"), "20270101", "20270110") == [date("20270104T000000", .gmt)])
		}
	}

	@Test func `リマインダーの期日も、定義から時刻を決める`() {
		let text = event(eastern, "DUE;TZID=Eastern Standard Time:20270704T090000").replacing("VEVENT", with: "VTODO")
		#expect(TaskDocument(text).details(device: tokyo).due?.date == date("20270704T130000", .gmt))
	}

	@Test func `時刻を変えても、名前の書き方と定義を残す`() throws {
		let id = "TZID=Eastern Standard Time"
		let text = event(eastern, "DTSTART;\(id):20270104T090000", "DTEND;\(id):20270104T100000")
		let found = try #require(CalendarEvent(text, device: tokyo)).occurrences(in: DateInterval(start: date("20270101", .gmt), end: date("20270110", .gmt)), href: "a", list: "")
		var draft = try #require(found.first.flatMap { EventDraft($0, text: text, device: tokyo) })
		var drag = EventDrag(try #require(draft.occurrence), device: tokyo)
		drag.move(.whole, to: 0, on: date("20270105", tokyo))
		draft.move(to: drag)
		let saved = try #require(draft.saving(.following, now: now).original?.edited)
		#expect(saved.contains("DTSTART;\(id):20270104T100000\r\n") && saved.contains("DTEND;\(id):20270104T110000\r\n"))
		#expect(saved.components(separatedBy: "BEGIN:VTIMEZONE").count == 2)
	}

	@Test func `端末が知っているどの時間帯も、定義だけから同じ時刻に読める`() throws {
		let day = date("20270104", .gmt)
		for id in TimeZone.knownTimeZoneIdentifiers {
			let zone = TimeZone(identifier: id)!
			let definition = zone.definition(around: day).map { $0.hasPrefix("TZID:") ? "TZID:Custom" : $0 }
			let text = event(definition, "DTSTART;TZID=Custom:20270104T120000", "RRULE:FREQ=MONTHLY;COUNT=12")
			let expected = event([], "DTSTART;TZID=\(id):20270104T120000", "RRULE:FREQ=MONTHLY;COUNT=12")
			#expect(try starts(text, "20270101", "20280101") == starts(expected, "20270101", "20280101"), "\(id)")
		}
	}
}
