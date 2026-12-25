import Foundation
import Testing
@testable import CalDAVSync

private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
/// 2026-12-25 17:28 JST。純正を観察したときと同じ日時。
private let observed = Date(timeIntervalSince1970: 1_798_187_280)

private func task(_ lines: [String]) -> TaskDocument { TaskDocument(ics("a", ["SUMMARY:A"] + lines)) }
private func timed(_ time: String, _ lines: String...) -> TaskDocument {
	task(["DTSTART;TZID=Asia/Tokyo:\(time)", "DUE;TZID=Asia/Tokyo:\(time)"] + lines)
}
private func day(_ day: String, _ lines: String...) -> TaskDocument {
	task(["DTSTART;VALUE=DATE:\(day)", "DUE;VALUE=DATE:\(day)"] + lines)
}

@Suite struct RecurringCompletionTests {
	/// 純正の PUT と同じ結果になるか(docs/modeling/19 の実測)。
	@Test(arguments: [
		(timed("20261222T090000", "RRULE:FREQ=DAILY"), "20261226T090000"),
		(timed("20261222T230000", "RRULE:FREQ=DAILY"), "20261225T230000"),
		(timed("20261228T090000", "RRULE:FREQ=DAILY"), "20261229T090000"),
		(day("20261222", "RRULE:FREQ=DAILY"), "20261226"),
		(day("20261225", "RRULE:FREQ=WEEKLY;BYDAY=MO,FR"), "20261228"),
		(day("20261201", "RRULE:FREQ=WEEKLY;INTERVAL=2"), "20261229"),
		(day("20270131", "RRULE:FREQ=MONTHLY"), "20270331"),
		(day("20261225", "RRULE:FREQ=MONTHLY;BYDAY=-1FR"), "20270129"),
		(task(["DTSTART:20261225T120000Z", "DUE:20261225T120000Z", "RRULE:FREQ=WEEKLY;BYDAY=FR"]), "20270101T120000Z"),
	])
	func `今より後の最初の回へ進み、完了した回の控えができる`(_ original: TaskDocument, _ next: String) throws {
		var document = original
		let record = try #require(try document.complete(now: observed, device: tokyo))
		#expect(["DTSTART", "DUE"].map(document.value) == [next, next])
		#expect(!document.isCompleted)
		#expect(document.properties(["RRULE", "UID"]) == original.properties(["RRULE", "UID"]))
		#expect(record.isCompleted && !record.isRecurring && record.uid != "a")
		#expect(record.properties(["DTSTART", "DUE", "SUMMARY"]) == original.properties(["DTSTART", "DUE", "SUMMARY"]))
		#expect(record.properties(["PERCENT-COMPLETE", "COMPLETED"]) == ["PERCENT-COMPLETE:100", "COMPLETED:20261225T082800Z"])
	}

	@Test(arguments: [
		timed("20261226T200000", "RRULE:FREQ=DAILY;UNTIL=20261226T110000Z"),
		day("20261222", "RRULE:FREQ=DAILY;UNTIL=20261224"),
		day("20261226", "RRULE:FREQ=DAILY;COUNT=1"),
		day("20261225", "RRULE:FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=30"),
	])
	func `最後の回は、控えを作らずその場で完了になる`(_ original: TaskDocument) throws {
		var document = original
		#expect(try document.complete(now: observed, device: tokyo) == nil)
		#expect(document.isCompleted)
		#expect(document.properties(["DTSTART", "DUE", "RRULE"]) == original.properties(["DTSTART", "DUE", "RRULE"]))
	}

	@Test func `次の回が何十年先でも、終わったとはみなさない`() throws {
		var document = day("20240229", "RRULE:FREQ=DAILY;INTERVAL=100;BYMONTH=2;BYMONTHDAY=29")
		#expect(try document.complete(now: observed, device: tokyo) != nil)
		#expect(document.value("DUE") == "21880229")
	}

	@Test func `夏時間が終わる日に 2 度来る時刻でも、必ず次へ進む`() throws {
		let time = "TZID=America/New_York:20271107T013000"
		var document = task(["DTSTART;\(time)", "DUE;\(time)", "RRULE:FREQ=HOURLY"])
		#expect(try document.complete(now: observed, device: tokyo) != nil)
		#expect(document.value("DUE") == "20271107T023000")
	}

	@Test func `2 度来る時刻の 2 度目だけに当たる回も、飛ばさない`() throws {
		let time = "TZID=America/New_York:20271107T003000"
		var document = task(["DTSTART;\(time)", "DUE;\(time)", "RRULE:FREQ=HOURLY;INTERVAL=2"])
		#expect(try document.complete(now: observed, device: tokyo) != nil)
		#expect(document.value("DUE") == "20271107T013000")
	}

	@Test func `終わりの日にも回があれば、そこまでは進む`() throws {
		var document = day("20261225", "RRULE:FREQ=DAILY;UNTIL=20261226")
		#expect(try document.complete(now: observed, device: tokyo) != nil)
		#expect(document.value("DUE") == "20261226")
	}

	@Test func `残りの回数は、飛ばした回があっても 1 つだけ減る`() throws {
		var document = day("20261222", "RRULE:FREQ=DAILY;COUNT=3")
		_ = try document.complete(now: observed, device: tokyo)
		#expect(document.properties(["DUE", "RRULE"]) == ["DUE;VALUE=DATE:20261226", "RRULE:FREQ=DAILY;COUNT=2"])
	}

	@Test func `除いた回には進まない`() throws {
		var date = day("20261222", "RRULE:FREQ=DAILY", "EXDATE;VALUE=DATE:20261226,20261227")
		let record = try date.complete(now: observed, device: tokyo)
		#expect(date.value("DUE") == "20261228")
		#expect(record?.value("EXDATE") == nil)
		var time = timed("20261225T210000", "RRULE:FREQ=DAILY", "EXDATE:20261226T120000Z")
		_ = try time.complete(now: observed, device: tokyo)
		#expect(time.value("DUE") == "20261227T210000")
	}

	@Test func `開始と期日の間隔と、時間帯の書き方を保つ`() throws {
		var document = task(["DTSTART;TZID=/x/Tokyo:20261224T190000", "DUE;TZID=/x/Tokyo:20261225T193000", "RRULE:FREQ=DAILY"])
		_ = try document.complete(now: observed, device: tokyo)
		#expect(document.properties(["DTSTART", "DUE"]) == ["DTSTART;TZID=/x/Tokyo:20261225T190000", "DUE;TZID=/x/Tokyo:20261226T193000"])
	}

	@Test func `日時で決めた通知だけが同じ長さだけ動き、控えの通知は別の番号になる`() throws {
		func alarm(_ lines: String...) -> [String] { ["BEGIN:VALARM"] + lines + ["END:VALARM"] }
		var document = task(["DTSTART;TZID=Asia/Tokyo:20261225T090000", "DUE;TZID=Asia/Tokyo:20261225T090000", "RRULE:FREQ=DAILY"]
			+ alarm("UID:abs", "X-WR-ALARMUID:abs", "TRIGGER;VALUE=DATE-TIME:20261224T230000Z", "ACKNOWLEDGED:20261224T230100Z")
			+ alarm("UID:rel", "TRIGGER:-PT15M") + alarm("UID:place", "TRIGGER;VALUE=DATE-TIME:19760401T005545Z", "X-APPLE-PROXIMITY:ARRIVE"))
		let record = try #require(try document.complete(now: observed, device: tokyo))
		func values(_ document: TaskDocument, _ name: String) -> [String] { document.alarms.flatMap { $0.filter { $0.name == name }.map(\.value) } }
		#expect(values(document, "TRIGGER") == ["20261225T230000Z", "-PT15M", "19760401T005545Z"])
		#expect(values(document, "UID") == ["abs", "rel", "place"])
		#expect(values(document, "ACKNOWLEDGED") == [])
		#expect(values(record, "TRIGGER") == ["20261224T230000Z", "-PT15M", "19760401T005545Z"])
		#expect(values(record, "X-WR-ALARMUID") == [values(record, "UID")[0]])
		#expect(Set(values(record, "UID")).union(["abs", "rel", "place"]).count == 6)
	}

	@Test(arguments: [
		["RRULE:FREQ=DAILY"],
		["DTSTART;VALUE=DATE:20270101", "RDATE;VALUE=DATE:20270105,20270109"],
		["DTSTART;VALUE=DATE:20270101", "RRULE:FREQ=DAILY", "END:VTODO", "BEGIN:VTODO", "UID:a", "RECURRENCE-ID:20270101T000000Z", "SUMMARY:1 回だけ"],
		["DTSTART;VALUE=DATE:20270101", "RRULE:FREQ=YEARLY;BYWEEKNO=20"],
		["DTSTART;VALUE=DATE:20270101", "RRULE:FREQ=DAILY;INTERVAL=0"],
		["DTSTART;VALUE=DATE:20270101", "RRULE:FREQ=WEEKLY;BYDAY=2MO"],
		["DTSTART;VALUE=DATE:20270101", "RRULE:FREQ=HOURLY"],
		["DTSTART;VALUE=DATE:20270101", "RRULE:INTERVAL=2"],
		["DTSTART;VALUE=DATE:20270101", "RRULE:FREQ=DAILY;COUNT=-5"],
		["DTSTART;VALUE=DATE:20270101", "RRULE:FREQ=WEEKLY;BYMONTHDAY=13"],
		["DTSTART;VALUE=DATE:20270101", "RRULE:FREQ=MONTHLY;BYDAY=99MO"],
	])
	func `次の回を決められないなら、何も変えずに断る`(_ lines: [String]) {
		var document = task(lines)
		let before = document.text
		#expect(throws: TaskEditError.recurringCompletionUnsupported) { try document.complete(now: observed, device: tokyo) }
		#expect(document.text == before)
	}
}

@Suite struct NextOccurrenceTests {
	/// RFC 5545 §3.8.5.3 の例。期待する値は原文から写した。
	@Test(arguments: [
		("19970902", "FREQ=DAILY;INTERVAL=10", "19970912 19970922 19971002"),
		("19980101", "FREQ=YEARLY;UNTIL=20000131T140000Z;BYMONTH=1;BYDAY=SU,MO,TU,WE,TH,FR,SA", "19980102 19980103 19980104"),
		("19970902", "FREQ=WEEKLY;COUNT=10;WKST=SU;BYDAY=TU,TH", "19970904 19970909 19970911"),
		("19970901", "FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=MO,WE,FR", "19970903 19970905 19970915 19970917"),
		("19970905", "FREQ=MONTHLY;COUNT=10;BYDAY=1FR", "19971003 19971107 19971205"),
		("19970907", "FREQ=MONTHLY;INTERVAL=2;COUNT=10;BYDAY=1SU,-1SU", "19970928 19971102 19971130 19980104"),
		("19970922", "FREQ=MONTHLY;COUNT=6;BYDAY=-2MO", "19971020 19971117 19971222"),
		("19970928", "FREQ=MONTHLY;BYMONTHDAY=-3", "19971029 19971128 19971229"),
		("19970930", "FREQ=MONTHLY;COUNT=10;BYMONTHDAY=1,-1", "19971001 19971031 19971101"),
		("19970610", "FREQ=YEARLY;COUNT=10;BYMONTH=6,7", "19970710 19980610 19980710"),
		("19970519", "FREQ=YEARLY;BYDAY=20MO", "19980518 19990517"),
		("19970313", "FREQ=YEARLY;BYMONTH=3;BYDAY=TH", "19970320 19970327 19980305"),
		("19980213", "FREQ=MONTHLY;BYDAY=FR;BYMONTHDAY=13", "19980313 19981113 19990813 20001013"),
		("19961105", "FREQ=YEARLY;INTERVAL=4;BYMONTH=11;BYDAY=TU;BYMONTHDAY=2,3,4,5,6,7,8", "20001107 20041102"),
		("19970904", "FREQ=MONTHLY;COUNT=3;BYDAY=TU,WE,TH;BYSETPOS=3", "19971007 19971106"),
		("19970929", "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-2", "19971030 19971127 19971230"),
		("19970805", "FREQ=WEEKLY;INTERVAL=2;COUNT=4;BYDAY=TU,SU;WKST=MO", "19970810 19970819 19970824"),
		("19970805", "FREQ=WEEKLY;INTERVAL=2;COUNT=4;BYDAY=TU,SU;WKST=SU", "19970817 19970819 19970831"),
		("20070115", "FREQ=MONTHLY;BYMONTHDAY=15,30;COUNT=5", "20070130 20070215 20070315"),
		("20240229", "FREQ=YEARLY", "20280229 20320229"),
	])
	func `RFC の例と同じ日になる`(_ start: String, _ rule: String, _ expected: String) throws {
		let zone = TimeZone(identifier: "America/New_York")!, calendar = Calendar.gregorian(zone)
		let start = Due(date: try #require(calendar.date(iCalendar: start + "T090000")), hasTime: true, timeZone: zone)
		var date = start.date, found: [String] = []
		let expected = expected.components(separatedBy: " ")
		while found.count < expected.count, let next = try RepeatRule(value: rule, device: zone).next(after: start, beyond: date, except: []) {
			#expect(calendar.iCalendarTime(next).hasSuffix("T090000"))
			found.append(calendar.iCalendarDay(next))
			date = next
		}
		#expect(found == expected)
	}

	@Test func `夏時間で飛ばされる時刻の回は数えない`() throws {
		let zone = TimeZone(identifier: "America/New_York")!, calendar = Calendar.gregorian(zone)
		let start = Due(date: try #require(calendar.date(iCalendar: "20270313T023000")), hasTime: true, timeZone: zone)
		let next = try #require(try RepeatRule(.daily).next(after: start, beyond: start.date, except: []))
		#expect(calendar.iCalendarTime(next) == "20270315T023000")
	}

	@Test func `0 時が夏時間で飛ばされる日にも、日付だけの回はある`() throws {
		let santiago = try #require(TimeZone(identifier: "America/Santiago"))
		var document = day("20270904", "RRULE:FREQ=DAILY")
		_ = try document.complete(now: observed, device: santiago)
		#expect(document.value("DUE") == "20270905")
		document.replace(["EXDATE"], with: [.init("EXDATE;VALUE=DATE:20270906")])
		_ = try document.complete(now: observed, device: santiago)
		#expect(document.value("DUE") == "20270907")
	}

	@Test(arguments: [
		("00010101", "FREQ=DAILY", "20261226"), ("00010101", "FREQ=MONTHLY;INTERVAL=5;BYMONTHDAY=1", "20270401"),
		("20261225", "FREQ=YEARLY;INTERVAL=60", "20861225"), ("20240229", "FREQ=YEARLY;INTERVAL=50", "21240229"),
	])
	func `大昔に始まっても、間隔が長くても、すぐに見つかる`(_ start: String, _ rule: String, _ next: String) throws {
		var document = day(start, "RRULE:" + rule)
		let time = try ContinuousClock().measure { _ = try document.complete(now: observed, device: tokyo) }
		#expect(document.value("DUE") == next)
		#expect(time < .milliseconds(200))
	}

	@Test func `1 時間ごとの繰り返しも進める`() throws {
		var document = timed("20261225T090000", "RRULE:FREQ=HOURLY;INTERVAL=3")
		_ = try document.complete(now: observed, device: tokyo)
		#expect(document.value("DUE") == "20261225T180000")
	}
}
