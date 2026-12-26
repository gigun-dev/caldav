import Foundation
import Testing
@testable import CalDAVSync

private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
private func date(_ text: String) -> Date { Calendar.gregorian(tokyo).date(iCalendar: text)! }
private let clock = date("20270101T081500")
private let work = "/work/", family = "/family/"

private func calendar(_ events: [String]...) -> String {
	let parts: [String] = events.flatMap { ["BEGIN:VEVENT", "UID:e"] + $0 + ["END:VEVENT"] }
	return (["BEGIN:VCALENDAR", "VERSION:2.0"] + parts + ["END:VCALENDAR"]).map { $0 + "\r\n" }.joined()
}

private func occurrences(_ text: String?) -> [EventOccurrence] {
	guard let text, let event = CalendarEvent(text, device: tokyo) else { return [] }
	return event.occurrences(in: DateInterval(start: date("20270101"), end: date("20270301")), href: "/work/e.ics", list: work).sorted { $0.start < $1.start }
}

/// 2 月末までに見える回を「月日の時刻-終わり 題名」で返す。終日は日付だけ。
private func shown(_ text: String?) -> [String] {
	occurrences(text).map { found in
		let calendar = Calendar.gregorian(tokyo)
		func text(_ date: Date) -> String { found.isAllDay ? String(calendar.iCalendarDay(date).dropFirst(4)) : String(calendar.iCalendarTime(date).dropFirst(4).dropLast(2)) }
		return "\(text(found.start))-\(text(found.end)) \(found.title)"
	}
}

private func open(_ text: String, at start: String) throws -> EventDraft {
	let occurrence = try #require(occurrences(text).first { $0.start == date(start) })
	return try #require(EventDraft(occurrence, text: text, device: tokyo))
}

private func lines(_ text: String?, _ name: String) -> [String] {
	TaskDocument(text ?? "").components("VEVENT").joined().filter { $0.name == name }.map(\.logical)
}

private let single = calendar(["SUMMARY:A", "DTSTART;TZID=Asia/Tokyo:20270104T100000", "DTEND;TZID=Asia/Tokyo:20270104T113000", "SEQUENCE:2", "X-KEEP:1"])
/// 1/4(月)から 5 回、毎週月曜 9 時。
private let weekly = calendar(["SUMMARY:A", "DTSTART;TZID=Asia/Tokyo:20270104T090000", "DTEND;TZID=Asia/Tokyo:20270104T100000", "RRULE:FREQ=WEEKLY;COUNT=5"])
/// 毎日。5 日を除き、6 日の題名と 8 日の時刻だけを変えた。
private let varied = calendar(
	["SUMMARY:A", "DTSTART;TZID=Asia/Tokyo:20270104T090000", "DTEND;TZID=Asia/Tokyo:20270104T100000", "RRULE:FREQ=DAILY;UNTIL=20270109T145959Z", "EXDATE;TZID=Asia/Tokyo:20270105T090000"],
	["SUMMARY:B", "RECURRENCE-ID;TZID=Asia/Tokyo:20270106T090000", "DTSTART;TZID=Asia/Tokyo:20270106T090000", "DTEND;TZID=Asia/Tokyo:20270106T100000"],
	["SUMMARY:A", "RECURRENCE-ID;TZID=Asia/Tokyo:20270108T090000", "DTSTART;TZID=Asia/Tokyo:20270108T150000", "DTEND;TZID=Asia/Tokyo:20270108T160000"]
)

@Suite struct EventDetailsTests {
	@Test func 新しい予定は今日なら次の正時から始まる() {
		let today = EventDraft(on: clock, in: work, now: clock, device: tokyo).details
		#expect((today.start.date, today.end.date) == (date("20270101T090000"), date("20270101T100000")))
		#expect(EventDraft(on: date("20270110"), in: work, now: clock, device: tokyo).details.start.date == date("20270110T080000"))
		// 23 時台は、過ぎた時刻ではなく翌日の 0 時にする。
		#expect(EventDraft(on: clock, in: work, now: date("20270101T233000"), device: tokyo).details.start.date == date("20270102"))
	}

	@Test func 開始を動かすと長さを保って終了も動く() throws {
		var details = try open(single, at: "20270104T100000").details
		details.setStart(date("20270105T230000"))
		#expect(details.end.date == date("20270106T003000"))
		details.setEnd(date("20270105T220000"))
		#expect(details.endsBeforeStart)
	}

	@Test func 終日にして戻すと時刻は戻り通知は既定に変わる() throws {
		var details = try open(single, at: "20270104T100000").details
		details.alerts = [EventAlert(seconds: -600)]
		details.setAllDay(true, now: clock, device: tokyo)
		#expect((details.start.date, details.end.date, details.alerts) == (date("20270104"), date("20270104"), [EventAlert(seconds: 9 * 3600)]))
		details.setAllDay(false, now: clock, device: tokyo)
		#expect((details.start.date, details.end.date, details.alerts) == (date("20270104T100000"), date("20270104T113000"), [EventAlert(seconds: 0)]))
	}

	@Test func 夜の0時に終わる予定を終日にしても翌日にはかからない() throws {
		var details = try open(calendar(["DTSTART;TZID=Asia/Tokyo:20270104T220000", "DTEND;TZID=Asia/Tokyo:20270105T000000"]), at: "20270104T220000").details
		details.setAllDay(true, now: clock, device: tokyo)
		#expect(details.end.date == date("20270104"))
		details.setAllDay(false, now: clock, device: tokyo)
		#expect((details.start.date, details.end.date) == (date("20270104T220000"), date("20270105T000000")))
	}

	@Test func 開始を繰り返しの終わりより後ろへ動かし戻すと終わりも戻る() throws {
		var details = try open(varied, at: "20270104T090000").details
		let before = details.rule
		details.setStart(date("20270201T090000"))
		#expect(details.rule?.end == .through(date("20270201"), device: tokyo))
		details.setStart(date("20270104T090000"))
		#expect(details.rule == before)
	}

	@Test(arguments: [(0, "PT0S"), (-600, "-PT10M"), (-7200, "-PT2H"), (-86400, "-P1D"), (32400, "PT9H"), (-54000, "-PT15H"), (-140_400, "-P1DT15H")])
	func 通知の長さを読み書きする(_ seconds: Int, _ text: String) {
		let alarm = EventAlert(seconds: seconds).alarm
		#expect(alarm.contains { $0.logical == "TRIGGER:\(text)" })
		#expect(EventAlert(alarm) == EventAlert(seconds: seconds))
	}
}

@Suite struct EventAlertTextTests {
	@Test func 通知の表記は純正に合わせる() {
		#expect(EventAlert.choices(isAllDay: false).map { $0.text(isAllDay: false) }
			== ["予定の時刻", "5分前", "10分前", "15分前", "30分前", "1時間前", "2時間前", "1日前", "2日前", "1週間前"])
		#expect(EventAlert.choices(isAllDay: true).map { $0.text(isAllDay: true) } == ["予定の当日(9:00)", "1日前(9:00)", "2日前(9:00)", "1週間前(9:00)"])
		#expect(EventAlert(seconds: -5400).text(isAllDay: false) == "1時間30分前")
	}
}

@Suite struct EventSavingTests {
	@Test func 新しい予定を書く() throws {
		var draft = EventDraft(on: date("20270104"), in: work, now: clock, device: tokyo)
		(draft.details.title, draft.details.location, draft.details.url) = ("会議", "東京, 駅", "https://example.com/a?b=1,2")
		draft.details.alerts = [EventAlert(seconds: -600)]
		draft.details.rule = RepeatRule(.weekly)
		let made = try #require(draft.saving(.following, now: clock).created.first)
		#expect(made.list == work)
		#expect(shown(made.text).prefix(2) == ["0104T0800-0104T0900 会議", "0111T0800-0111T0900 会議"])
		#expect(lines(made.text, "SEQUENCE") == ["SEQUENCE:0"])
		#expect(lines(made.text, "TRANSP") == ["TRANSP:OPAQUE"])
		#expect(lines(made.text, "LOCATION") == ["LOCATION:東京\\, 駅"])
		#expect(lines(made.text, "URL") == ["URL;VALUE=URI:https://example.com/a?b=1,2"])
		#expect(made.text.contains("BEGIN:VTIMEZONE") && made.text.contains("TRIGGER:-PT10M"))
	}

	@Test func 終日の終わりは最後の日の翌日を書く() throws {
		var draft = EventDraft(on: date("20270104"), in: work, now: clock, device: tokyo)
		draft.details.setAllDay(true, now: clock, device: tokyo)
		draft.details.setEnd(date("20270105T120000"))
		let made = try #require(draft.saving(.following, now: clock).created.first)
		#expect(lines(made.text, "DTSTART") + lines(made.text, "DTEND") == ["DTSTART;VALUE=DATE:20270104", "DTEND;VALUE=DATE:20270106"])
		#expect(!made.text.contains("VTIMEZONE"))
	}

	@Test func 日時を変えたときだけ版の番号が増える() throws {
		var draft = try open(single, at: "20270104T100000")
		draft.details.title = "B"
		var edited = draft.saving(.following, now: clock).original?.edited
		#expect(lines(edited, "SEQUENCE") == ["SEQUENCE:2"])
		#expect(lines(edited, "X-KEEP") == ["X-KEEP:1"])
		draft.details.setStart(date("20270105T100000"))
		edited = draft.saving(.following, now: clock).original?.edited
		#expect(lines(edited, "SEQUENCE") == ["SEQUENCE:3"])
		#expect(shown(edited) == ["0105T1000-0105T1130 B"])
	}

	@Test func 場所を変えると前の場所の地図は消える() throws {
		let text = calendar(["DTSTART;TZID=Asia/Tokyo:20270104T100000", "LOCATION:A", "GEO:1;2", "X-APPLE-STRUCTURED-LOCATION;VALUE=URI:geo:1,2"])
		var draft = try open(text, at: "20270104T100000")
		draft.details.notes = "n"
		#expect(lines(draft.saving(.following, now: clock).original?.edited, "GEO") == ["GEO:1;2"])
		draft.details.location = "B"
		let edited = draft.saving(.following, now: clock).original?.edited
		#expect(lines(edited, "GEO") + lines(edited, "X-APPLE-STRUCTURED-LOCATION") == [])
	}

	@Test func 画面で扱えない通知は残し選んだ通知だけを入れ替える() throws {
		func alarm(_ lines: String...) -> [String] { ["BEGIN:VALARM"] + lines + ["END:VALARM"] }
		let text = calendar(["DTSTART;TZID=Asia/Tokyo:20270104T100000"] + alarm("ACTION:DISPLAY", "TRIGGER:-PT7M", "X-KEEP:1") + alarm("ACTION:AUDIO", "TRIGGER:-PT5M")
			+ alarm("ACTION:EMAIL", "TRIGGER:-PT1H") + alarm("ACTION:DISPLAY", "TRIGGER;RELATED=END:PT0S") + alarm("ACTION:NONE", "TRIGGER;VALUE=DATE-TIME:19760401T005545Z"))
		var draft = try open(text, at: "20270104T100000")
		#expect(draft.details.alerts == [EventAlert(seconds: -420), EventAlert(seconds: -300)])
		draft.details.alerts = [EventAlert(seconds: -420), EventAlert(seconds: 0)]
		let edited = try #require(draft.saving(.following, now: clock).original?.edited)
		let alarms = TaskDocument(edited).alarms.map { $0.dropFirst().dropLast().map(\.logical).filter { !$0.contains("UID") }.joined(separator: " ") }
		#expect(alarms == ["ACTION:DISPLAY TRIGGER:-PT7M X-KEEP:1", "ACTION:EMAIL TRIGGER:-PT1H", "ACTION:DISPLAY TRIGGER;RELATED=END:PT0S", "ACTION:DISPLAY DESCRIPTION:Reminder TRIGGER:PT0S"])
	}

	@Test func カレンダーを移すと新しい場所に作り元を消す() throws {
		var draft = try open(varied, at: "20270104T090000")
		draft.details.calendar = family
		#expect(draft.saveScopes == [.following])
		let change = draft.saving(.following, now: clock)
		#expect(change.original.map { $0.edited == nil } == true)
		let made = try #require(change.created.first)
		#expect(made.href.hasPrefix(family))
		#expect(shown(made.text) == shown(varied))
		#expect(Set(lines(made.text, "UID")).count == 1 && !made.text.contains("UID:e\r\n"))
	}
}

@Suite struct RecurringEventTests {
	@Test func この予定のみの変更は同じ資源に足す() throws {
		var draft = try open(weekly, at: "20270111T090000")
		draft.details.setStart(date("20270112T130000"))
		draft.details.title = "B"
		let change = draft.saving(.this, now: clock), edited = change.original?.edited
		#expect(change.created.isEmpty)
		#expect(shown(edited) == ["0104T0900-0104T1000 A", "0112T1300-0112T1400 B", "0118T0900-0118T1000 A", "0125T0900-0125T1000 A", "0201T0900-0201T1000 A"])
		#expect(lines(edited, "RECURRENCE-ID") == ["RECURRENCE-ID;TZID=Asia/Tokyo:20270111T090000"])
		#expect(lines(edited, "RRULE").count == 1 && lines(edited, "SEQUENCE").isEmpty)

		// もう一度変えても、部品は増えない。
		var again = try open(try #require(edited), at: "20270112T130000")
		again.details.title = "C"
		let twice = again.saving(.this, now: clock).original?.edited
		#expect(lines(twice, "RECURRENCE-ID").count == 1)
		#expect(shown(twice)[1] == "0112T1300-0112T1400 C")
	}

	@Test func 今後の予定を変えると2つに分かれる() throws {
		var draft = try open(weekly, at: "20270118T090000")
		draft.details.setStart(date("20270119T100000"))
		let change = draft.saving(.following, now: clock), old = change.original?.edited, new = change.created.first?.text
		#expect(shown(old) == ["0104T0900-0104T1000 A", "0111T0900-0111T1000 A"])
		#expect(lines(old, "RRULE") == ["RRULE:FREQ=WEEKLY;UNTIL=20270111T145959Z"])
		#expect(shown(new) == ["0119T1000-0119T1100 A", "0126T1000-0126T1100 A", "0202T1000-0202T1100 A"])
		let link = try #require(lines(old, "RELATED-TO").first)
		#expect(link.hasPrefix("RELATED-TO;RELTYPE=X-CALENDARSERVER-RECURRENCE-SET:"))
		#expect(lines(new, "RELATED-TO") == [link])
		#expect(lines(new, "UID") != lines(old, "UID"))
	}

	@Test func 最初の回から変えるなら分けない() throws {
		var draft = try open(weekly, at: "20270104T090000")
		draft.details.setStart(date("20270104T100000"))
		let change = draft.saving(.following, now: clock)
		#expect(change.created.isEmpty)
		#expect(shown(change.original?.edited).count == 5)
		#expect(shown(change.original?.edited).allSatisfy { $0.contains("T1000-") })
	}

	@Test func 時刻を変えても除いた回と別に変えた回は残る() throws {
		var draft = try open(varied, at: "20270104T090000")
		draft.details.setStart(date("20270104T110000"))
		draft.details.title = "C"
		// 6 日は自分の題名を、8 日は自分の時刻を保ち、それぞれ残りの変更を受け取る。
		#expect(shown(draft.saving(.following, now: clock).original?.edited)
			== ["0104T1100-0104T1200 C", "0106T1100-0106T1200 B", "0107T1100-0107T1200 C", "0108T1500-0108T1600 C", "0109T1100-0109T1200 C"])
	}

	@Test func 途中から変えると除いた回と別に変えた回も分かれる() throws {
		var draft = try open(varied, at: "20270107T090000")
		draft.details.setStart(date("20270107T110000"))
		let change = draft.saving(.following, now: clock)
		#expect(shown(change.original?.edited) == ["0104T0900-0104T1000 A", "0106T0900-0106T1000 B"])
		#expect(shown(change.created.first?.text) == ["0107T1100-0107T1200 A", "0108T1500-0108T1600 A", "0109T1100-0109T1200 A"])
	}

	@Test func 別に変えた回から今後を変えると変えた項目だけが広がる() throws {
		var draft = try open(varied, at: "20270106T090000")
		draft.details.location = "L"
		let new = try #require(draft.saving(.following, now: clock).created.first?.text)
		#expect(shown(new) == ["0106T0900-0106T1000 B", "0107T0900-0107T1000 A", "0108T1500-0108T1600 A", "0109T0900-0109T1000 A"])
		#expect(occurrences(new).allSatisfy { $0.location == "L" })
	}

	@Test func 別の時刻に変えた回から終わりだけを変えると長さだけが広がる() throws {
		var draft = try open(varied, at: "20270108T150000")
		draft.details.setEnd(date("20270108T170000"))
		let change = draft.saving(.following, now: clock)
		#expect(shown(change.created.first?.text) == ["0108T1500-0108T1700 A", "0109T0900-0109T1100 A"])
	}

	/// 2 月の回を除き、3 月の回の題名を変えた、月ごとの予定。
	@Test(arguments: [
		("FREQ=MONTHLY;BYDAY=1MO", "20270104", "20270201", "20270301", "20270103", "20270307"),
		("FREQ=MONTHLY;BYDAY=-1FR", "20270129", "20270226", "20270326", "20270124", "20270328"),
		("FREQ=MONTHLY;BYMONTHDAY=-1", "20270131", "20270228", "20270331", "20270130", "20270330"),
	]) func 月ごとの予定を動かしても除いた回と別に変えた回は同じ月に残る(_ rule: String, _ start: String, _ skipped: String, _ changed: String, _ moved: String, _ expected: String) throws {
		let text = calendar(
			["SUMMARY:A", "DTSTART;TZID=Asia/Tokyo:\(start)T090000", "RRULE:\(rule)", "EXDATE;TZID=Asia/Tokyo:\(skipped)T090000"],
			["SUMMARY:B", "RECURRENCE-ID;TZID=Asia/Tokyo:\(changed)T090000", "DTSTART;TZID=Asia/Tokyo:\(changed)T090000"])
		var draft = try open(text, at: start + "T090000")
		draft.details.setStart(date(moved + "T100000"))
		let edited = try #require(draft.saving(.following, now: clock).original?.edited), event = try #require(CalendarEvent(edited, device: tokyo))
		let found = event.occurrences(in: DateInterval(start: date("20270101"), end: date("20270401")), href: "", list: "").sorted { $0.start < $1.start }
		#expect(found.map(\.start) == [date(moved + "T100000"), date(expected + "T100000")])
		#expect(found.map(\.title) == ["A", "B"])
	}

	@Test(arguments: [true, false]) func 月ごとの予定に日付を足した回は動かしても別の日に残る(_ isExcluded: Bool) throws {
		let text = calendar(["DTSTART;TZID=Asia/Tokyo:20270104T090000", "RRULE:FREQ=MONTHLY;BYDAY=1MO", "RDATE;TZID=Asia/Tokyo:20270315T090000"]
			+ (isExcluded ? ["EXDATE;TZID=Asia/Tokyo:20270315T090000"] : []))
		var draft = try open(text, at: "20270104T090000")
		draft.details.setStart(date("20270104T100000"))
		let edited = try #require(draft.saving(.following, now: clock).original?.edited), event = try #require(CalendarEvent(edited, device: tokyo))
		let found = event.occurrences(in: DateInterval(start: date("20270101"), end: date("20270401")), href: "", list: "").map(\.start).sorted()
		#expect(found == (["20270104", "20270201", "20270301"] + (isExcluded ? [] : ["20270315"])).map { date($0 + "T100000") })
	}

	@Test func 日数で書いた長さは分けても残る() throws {
		// 2027-03-14 に夏時間が始まる。
		let newYork = try #require(TimeZone(identifier: "America/New_York")), zone = Calendar.gregorian(newYork)
		func date(_ text: String) throws -> Date { try #require(zone.date(iCalendar: text)) }
		let text = calendar(["SUMMARY:A", "DTSTART;TZID=America/New_York:20270311T090000", "DURATION:P1D", "RRULE:FREQ=DAILY;COUNT=5"])
		func found(_ text: String) throws -> [EventOccurrence] {
			try #require(CalendarEvent(text, device: newYork)).occurrences(in: DateInterval(start: try date("20270301"), end: try date("20270401")), href: work + "e.ics", list: work)
		}
		let second = try date("20270312T090000")
		let occurrence = try #require(try found(text).first { $0.start == second })
		var draft = try #require(EventDraft(occurrence, text: text, device: newYork))
		draft.details.title = "B"
		let renamed = try #require(draft.saving(.following, now: clock).created.first?.text)
		#expect(lines(renamed, "DURATION") == ["DURATION:P1D"])
		#expect(lines(renamed, "DTEND").isEmpty)
		let last = try date("20270314T090000")
		#expect(try found(renamed).first { $0.key < last && $0.end >= last }?.end == last)
		// 長さを変えたら、終わりの日時で書く。
		draft.details.setEnd(try date("20270312T100000"))
		let shorter = try #require(draft.saving(.following, now: clock).created.first?.text)
		#expect(lines(shorter, "DURATION").isEmpty)
		#expect(lines(shorter, "DTEND") == ["DTEND;TZID=America/New_York:20270312T100000"])
	}

	@Test func 数時間おきの予定は除いた回も終わりも同じ長さだけ動く() throws {
		let text = calendar(["DTSTART;TZID=Asia/Tokyo:20270104T090000", "RRULE:FREQ=HOURLY;INTERVAL=2;UNTIL=20270104T040000Z", "EXDATE;TZID=Asia/Tokyo:20270104T110000"])
		var draft = try open(text, at: "20270104T090000")
		draft.details.setStart(date("20270104T100000"))
		#expect(shown(draft.saving(.following, now: clock).original?.edited).map { String($0.prefix(9)) } == ["0104T1000", "0104T1400"])
	}

	@Test func 期間で足した回は読めなくても残す() throws {
		let period = "RDATE;VALUE=PERIOD:20270110T000000Z/PT2H"
		var draft = try open(calendar(["DTSTART;TZID=Asia/Tokyo:20270104T090000", period]), at: "20270104T090000")
		draft.details.setStart(date("20270104T100000"))
		#expect(lines(draft.saving(.following, now: clock).original?.edited, "RDATE") == [period])
	}

	@Test func 最後の回の時刻ちょうどで終わる繰り返しを遅らせても最後の回は残る() throws {
		let text = weekly.replacing("COUNT=5", with: "UNTIL=20270118T000000Z")
		var draft = try open(text, at: "20270104T090000")
		draft.details.setStart(date("20270104T110000"))
		#expect(shown(draft.saving(.following, now: clock).original?.edited).count == 3)
	}

	@Test(arguments: [("FREQ=WEEKLY;BYDAY=MO", "0111T0900"), ("FREQ=MONTHLY;BYDAY=1MO", "0201T0900"), ("FREQ=MONTHLY;BYMONTHDAY=4", "0204T0900")])
	func 曜日や日付を決めた規則は開始に付いて動く(_ rule: String, _ second: String) throws {
		let text = weekly.replacing("FREQ=WEEKLY;COUNT=5", with: rule)
		#expect(shown(text)[1].hasPrefix(second))
		var draft = try open(text, at: "20270104T090000")
		draft.details.setStart(date("20270105T090000"))
		let next = ["0111T0900": "0112T0900", "0201T0900": "0202T0900", "0204T0900": "0205T0900"][second]
		#expect(shown(draft.saving(.following, now: clock).original?.edited)[1].hasPrefix(try #require(next)))
	}

	@Test func 平日の予定の開始を動かしても除いた曜日は変わらない() throws {
		let text = weekly.replacing("FREQ=WEEKLY;COUNT=5", with: "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;COUNT=6\r\nEXDATE;TZID=Asia/Tokyo:20270107T090000")
		var draft = try open(text, at: "20270104T090000")
		draft.details.setStart(date("20270105T100000"))
		#expect(shown(draft.saving(.following, now: clock).original?.edited).map { String($0.prefix(9)) } == ["0105T1000", "0106T1000", "0108T1000", "0111T1000", "0112T1000"])
	}

	@Test func 繰り返しを変えると今後だけを選べ合わない例外は捨てる() throws {
		var draft = try open(varied, at: "20270104T090000")
		draft.details.rule = RepeatRule(.weekly)
		#expect(draft.saveScopes == [.following])
		#expect(shown(draft.saving(.following, now: clock).original?.edited).prefix(2) == ["0104T0900-0104T1000 A", "0111T0900-0111T1000 A"])
		draft.details.rule = nil
		#expect(shown(draft.saving(.following, now: clock).original?.edited) == ["0104T0900-0104T1000 A"])
	}

	@Test func 終日に変えても除いた回は除いたままになる() throws {
		var draft = try open(varied, at: "20270104T090000")
		draft.details.setAllDay(true, now: clock, device: tokyo)
		let edited = draft.saving(.following, now: clock).original?.edited
		#expect(lines(edited, "EXDATE") == ["EXDATE;VALUE=DATE:20270105"])
		#expect(lines(edited, "RRULE") == ["RRULE:FREQ=DAILY;UNTIL=20270109"])
		#expect(shown(edited).map { String($0.prefix(4)) } == ["0104", "0106", "0107", "0108", "0109"])
	}

	@Test func この予定のみを削除する() throws {
		let edited = try open(varied, at: "20270106T090000").deleting(.this, now: clock).original?.edited
		#expect(shown(edited).map { String($0.prefix(9)) } == ["0104T0900", "0107T0900", "0108T1500", "0109T0900"])
		#expect(lines(edited, "EXDATE").last == "EXDATE;TZID=Asia/Tokyo:20270106T090000")
	}

	@Test func 今後の予定を削除する() throws {
		#expect(shown(try open(weekly, at: "20270118T090000").deleting(.following, now: clock).original?.edited).count == 2)
		#expect(try open(weekly, at: "20270104T090000").deleting(.following, now: clock).original?.edited == nil)
	}

	@Test func 残る回がなければ資源ごと消す() throws {
		let two = weekly.replacing("COUNT=5", with: "COUNT=2")
		let one = try #require(try open(two, at: "20270104T090000").deleting(.this, now: clock).original?.edited)
		#expect(try open(one, at: "20270111T090000").deleting(.this, now: clock).original?.edited == nil)
		#expect(try open(one, at: "20270111T090000").deleting(.following, now: clock).original?.edited == nil)
	}

	@Test func 計算できない繰り返しの別に変えた回はその回だけを変えられる() throws {
		let text = varied.replacing("FREQ=DAILY;UNTIL=20270109T145959Z", with: "FREQ=YEARLY;BYWEEKNO=20")
		#expect(try open(text, at: "20270106T090000").saveScopes == [.this])
		#expect(try open(text, at: "20270104T090000").saveScopes == [.this, .following])
	}

	@Test func 時間帯のない予定を分けても終わりに時間帯を付けない() throws {
		let floating = calendar(["DTSTART:20270104T090000", "DTEND:20270104T100000", "RRULE:FREQ=DAILY;COUNT=5"])
		let edited = try open(floating, at: "20270106T090000").deleting(.following, now: clock).original?.edited
		#expect(lines(edited, "RRULE") == ["RRULE:FREQ=DAILY;UNTIL=20270105T235959"])
		#expect(shown(edited).count == 2)

		var draft = try open(floating.replacing("COUNT=5", with: "UNTIL=20270108T090000"), at: "20270106T090000")
		draft.details.setEnd(date("20270106T120000"))
		let new = try #require(draft.saving(.following, now: clock).created.first?.text)
		#expect(!new.contains("TZID"))
		#expect(shown(new).map { String($0.prefix(19)) } == ["0106T0900-0106T1200", "0107T0900-0107T1200", "0108T0900-0108T1200"])
	}

	@Test func 元の書き方で回を指す() throws {
		let utc = calendar(["DTSTART:20270104T000000Z", "DTEND:20270104T010000Z", "RRULE:FREQ=DAILY;COUNT=3"])
		#expect(lines(try open(utc, at: "20270105T090000").deleting(.this, now: clock).original?.edited, "EXDATE") == ["EXDATE:20270105T000000Z"])
		let day = calendar(["DTSTART;VALUE=DATE:20270104", "RRULE:FREQ=DAILY;COUNT=3"])
		#expect(lines(try open(day, at: "20270105").deleting(.this, now: clock).original?.edited, "EXDATE") == ["EXDATE;VALUE=DATE:20270105"])
		#expect(lines(try open(day, at: "20270105").deleting(.following, now: clock).original?.edited, "RRULE") == ["RRULE:FREQ=DAILY;UNTIL=20270104"])
	}
}

@Suite struct EventDragTests {
	private let day = date("20270104")

	private func drag(_ start: String, _ end: String) throws -> EventDrag {
		EventDrag(try #require(occurrences(calendar(["DTSTART;TZID=Asia/Tokyo:\(start)", "DTEND;TZID=Asia/Tokyo:\(end)"])).first), device: tokyo)
	}
	private func text(_ drag: EventDrag) -> String { [drag.start, drag.end].map { String(Calendar.gregorian(tokyo).iCalendarTime($0).dropFirst(4).dropLast(2)) }.joined(separator: "-") }

	@Test(arguments: [(500.0, "0104T0745-0104T0845"), (5, "0104T0000-0104T0100"), (1435, "0104T2300-0105T0000")]) func 空きを押さえると指を中央にした1時間になる(_ minute: Double, _ expected: String) {
		#expect(text(EventDrag(around: minute, on: day, device: tokyo)) == expected)
	}

	@Test func 全体を動かすと長さを保ち15分の刻みに合う() throws {
		var drag = try drag("20270104T100500", "20270104T114500")
		#expect(!drag.hasMoved)
		drag.move(.whole, to: 640, on: day)
		#expect(text(drag) == "0104T1045-0104T1225" && !drag.changesDay)
		// 隣の日へ移してもよい。
		drag.move(.whole, to: 600, on: date("20270105"))
		#expect(text(drag) == "0105T1000-0105T1140" && drag.changesDay)
		drag.reset()
		#expect(!drag.hasMoved && text(drag) == "0104T1005-0104T1145")
	}

	@Test func 出ている日からは外れない() throws {
		var drag = try drag("20270104T100000", "20270104T110000")
		drag.move(.whole, to: 2000, on: day)
		#expect(text(drag) == "0104T2345-0105T0045")
		drag.move(.whole, to: -500, on: day)
		#expect(text(drag) == "0103T2315-0104T0015")
		#expect(drag.minutes(on: day) == (-45, 15))
	}

	@Test func つまみは片方の端だけを30分まで縮める() throws {
		var drag = try drag("20270104T100000", "20270104T110000")
		drag.move(.end, to: 0, on: day)
		#expect(text(drag) == "0104T1000-0104T1030")
		drag.move(.end, to: 3000, on: day)
		#expect(text(drag) == "0104T1000-0105T0000")
		drag.move(.start, to: 3000, on: day)
		#expect(text(drag) == "0104T2330-0105T0000")
		var short = try self.drag("20270104T100000", "20270104T101500")
		short.move(.start, to: 700, on: day)
		#expect(!short.hasMoved)
	}

	@Test func 動かした日時で保存する() throws {
		var draft = try open(weekly, at: "20270111T090000"), drag = EventDrag(try #require(draft.occurrence), device: tokyo)
		drag.move(.whole, to: 600, on: date("20270112"))
		draft.move(to: drag)
		#expect(draft.saveScopes == [.this, .following])
		#expect(shown(draft.saving(.this, now: clock).original?.edited).prefix(2) == ["0104T0900-0104T1000 A", "0112T1000-0112T1100 A"])
	}
}

@Suite struct EventStoreTests {
	private func opened(_ text: String) async throws -> (store: TaskStore, model: CalendarModel) {
		let store = try TaskStore(path: ":memory:")
		try await store.replaceLists([TaskList(href: work, name: "W", holdsEvents: true), TaskList(href: family, name: "F", holdsEvents: true)])
		try await store.apply([.changed(href: "/work/e.ics", ServerCopy(text: text, etag: "1"))], token: "t", present: nil, to: work)
		return (store, await CalendarModel(store: store, hidden: [], now: clock, device: tokyo))
	}

	@Test func 保存すると変えた回を開き直し分けた予定は両方が送られる() async throws {
		let (store, model) = try await opened(weekly)
		var draft = try open(weekly, at: "20270118T090000")
		draft.details.setStart(date("20270118T100000"))
		let after = try #require(try await model.save(draft, .following, now: clock))
		#expect(after.details.start.date == date("20270118T100000"))
		#expect(after.occurrence?.href != "/work/e.ics")
		#expect(try await store.pendingHrefs(in: work).count == 2)
		#expect(!after.hasChanges)
	}

	@Test func カレンダーを移して戻しても予定は1つ() async throws {
		let (store, model) = try await opened(single)
		var draft = try open(single, at: "20270104T100000")
		draft.details.calendar = family
		draft = try #require(try await model.save(draft, .following, now: clock))
		draft.details.calendar = work
		_ = try await model.save(draft, .following, now: clock)
		#expect(try await store.eventTexts().map(\.list) == [work])
	}

	@Test func 開いている間に届いた変更は消さずに残す() async throws {
		let (store, model) = try await opened(single)
		let draft = try open(single, at: "20270104T100000")
		let remote = single.replacing("SUMMARY:A", with: "SUMMARY:R")
		try await store.apply([.changed(href: "/work/e.ics", ServerCopy(text: remote, etag: "2"))], token: "t", present: nil, to: work)
		try await model.delete(draft, .following, now: clock)
		#expect(try await store.eventTexts().map(\.text) == [remote])
		let conflict = try #require(await model.conflicts(for: "/work/e.ics").first)
		#expect(conflict.summary == .deletion)
		await model.load()
		#expect(await model.agenda.notices.map(\.kind) == [.conflict])
		try await model.resolve(conflict, useAlternative: true)
		#expect(try await store.eventTexts().isEmpty)
	}

	@Test func 届いた題名と自分の日時は両方残る() async throws {
		let (store, model) = try await opened(single)
		var draft = try open(single, at: "20270104T100000")
		try await store.apply([.changed(href: "/work/e.ics", ServerCopy(text: single.replacing("SUMMARY:A", with: "SUMMARY:R"), etag: "2"))], token: "t", present: nil, to: work)
		draft.details.setStart(date("20270105T100000"))
		_ = try await model.save(draft, .following, now: clock)
		#expect(shown(try await store.item("/work/e.ics")?.current) == ["0105T1000-0105T1130 R"])
		#expect(await model.conflicts(for: "/work/e.ics").isEmpty)
	}
}
