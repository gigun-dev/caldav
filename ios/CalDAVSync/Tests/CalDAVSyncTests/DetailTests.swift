import Foundation
import Testing
@testable import CalDAVSync

private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
private let newYork = TimeZone(identifier: "America/New_York")!
/// 2026-12-25 16:47 JST。純正を観察したときと同じ日時。
private let observed = Date(timeIntervalSince1970: 1_798_184_820)

private func task(_ lines: String...) -> TaskDocument { TaskDocument(ics("a", ["SUMMARY:Alpha"] + lines)) }

private extension TaskDocument {
	func changed(_ change: (inout TaskDetails) -> Void) -> TaskDocument {
		var (document, details) = (self, details(device: tokyo))
		change(&details)
		document.apply(details, now: observed, device: tokyo)
		return document
	}
	var schedule: [String] { properties(["DTSTART", "DUE", "RRULE", "EXDATE", "RDATE"]) }
	var triggers: [String] { alarms.map { $0.first { $0.name == "TRIGGER" }!.value } }
}

@Suite struct TaskDetailsTests {
	private let timed = task("DTSTART;TZID=Asia/Tokyo:20261225T170000", "DUE;TZID=Asia/Tokyo:20261225T170000",
		"BEGIN:VALARM", "UID:mine", "TRIGGER;VALUE=DATE-TIME:20261225T080000Z", "ACKNOWLEDGED:20261225T080100Z", "END:VALARM",
		"BEGIN:VALARM", "UID:place", "TRIGGER;VALUE=DATE-TIME:19760401T005545Z", "X-APPLE-PROXIMITY:ARRIVE", "END:VALARM")

	@Test func `時刻を付けると次の正時になり、同じ時刻の通知と時間帯の定義が付く`() throws {
		let document = task().changed { $0.addTime(now: observed, device: tokyo) }
		#expect(document.schedule == ["DTSTART;TZID=Asia/Tokyo:20261225T170000", "DUE;TZID=Asia/Tokyo:20261225T170000"])
		#expect(document.triggers == ["20261225T080000Z"])
		#expect(document.text.components(separatedBy: "BEGIN:VTIMEZONE\r\nTZID:Asia/Tokyo\r\n").count == 2)
		#expect(document.text.contains("TZOFFSETTO:+0900\r\n"))
	}

	@Test func `23 時台に今日の時刻を付けると、過ぎた時刻ではなく翌日の 0 時になる`() {
		let late = observed.addingTimeInterval(7 * 3600)
		var today = task().details(device: tokyo), later = today
		today.addTime(now: late, device: tokyo)
		#expect(today.due?.text(now: late, device: tokyo) == "明日 0:00")
		later.due = Due(day: late.addingTimeInterval(3 * 86400), device: tokyo)
		later.addTime(now: late, device: tokyo)
		#expect(later.due?.text(now: late, device: tokyo) == "2026/12/28 0:00")
	}

	@Test func `期日を動かすと同じ時刻の通知だけが動き、確認済みの印は外れる`() {
		let moved = timed.changed { $0.due?.date.addTimeInterval(86400) }
		#expect(moved.schedule == ["DTSTART;TZID=Asia/Tokyo:20261226T170000", "DUE;TZID=Asia/Tokyo:20261226T170000"])
		#expect(moved.triggers == ["20261226T080000Z", "19760401T005545Z"])
		#expect(moved.text.contains("UID:mine\r\n"))
		#expect(!moved.text.contains("ACKNOWLEDGED"))
	}

	@Test func `時刻を外すと日付だけになり、期日の通知は消えて場所の通知は残る`() {
		let day = timed.changed { $0.removeTime(device: tokyo) }
		#expect(day.schedule == ["DTSTART;VALUE=DATE:20261225", "DUE;VALUE=DATE:20261225"])
		#expect(day.triggers == ["19760401T005545Z"])
	}

	@Test func `日付を外すと、繰り返しと、期日から決まる通知も消える`() {
		let document = task("DTSTART;VALUE=DATE:20261225", "DUE;VALUE=DATE:20261225", "RRULE:FREQ=DAILY", "EXDATE;VALUE=DATE:20261226",
			"X-APPLE-ALTERNATIVE-DUE-DATE-FOR-CALENDAR;VALUE=DATE:20261224", "BEGIN:VALARM", "TRIGGER:-PT15M", "END:VALARM").changed { $0.due = nil }
		#expect(document.schedule.isEmpty)
		#expect(document.alarms.isEmpty)
		#expect(!document.text.contains("X-APPLE-ALTERNATIVE"))
	}

	@Test func `他の時間帯で決めた期日は、時刻を直しても元の時間帯で書く`() {
		let document = task("DUE;TZID=America/New_York:20261226T090000").changed { $0.due?.date.addTimeInterval(3600) }
		#expect(document.schedule.last == "DUE;TZID=America/New_York:20261226T100000")
		#expect(task("DUE:20261226T030000Z").changed { $0.due?.date.addTimeInterval(3600) }.schedule.last == "DUE:20261226T040000Z")
	}

	@Test func `画面で触らなければ 1 バイトも変わらない`() {
		let document = task("DUE;TZID=\"Asia/Tokyo\":20261225T170300", "DTSTART:20261201T000000Z", "RRULE:INTERVAL=1;FREQ=DAILY;UNTIL=20261230T075204Z", "PRIORITY:3", "DESCRIPTION:")
		#expect(document.changed { _ in }.text == document.text)
		let titled = document.changed { $0.title = "Bravo" }
		#expect(titled.schedule == document.schedule)
		#expect(titled.properties(["PRIORITY"]) == ["PRIORITY:3"])
	}

	@Test func `題名に改行は入らない`() {
		var details = task().details(device: tokyo)
		details.title = "Alpha\n"
		#expect(details.title == "Alpha")
		details.title = "Bravo\nCharlie"
		#expect(details.title == "Bravo Charlie")
	}

	@Test func `優先順位は純正と同じ値で書き、なしなら行を消す`() {
		#expect(Priority.allCases.map { p in task("PRIORITY:7").changed { $0.priority = p }.properties(["PRIORITY"]) } == [[], ["PRIORITY:7"], ["PRIORITY:5"], ["PRIORITY:1"]])
	}

	@Test func `メモを空にすると、純正からも消えるように空の行を残す`() {
		let document = task("DESCRIPTION:memo").changed { $0.notes = "" }
		#expect(document.properties(["DESCRIPTION"]) == ["DESCRIPTION:"])
		#expect(!document.hasDetails)
	}

	@Test func `回ごとの内容がある繰り返しは、日時を変えない`() {
		let series = task("DUE;VALUE=DATE:20261225", "RRULE:FREQ=DAILY", "END:VTODO", "BEGIN:VTODO", "UID:a", "RECURRENCE-ID;VALUE=DATE:20261226")
		#expect(!series.details(device: tokyo).canEditSchedule)
		#expect(series.changed { $0.due = nil }.text == series.text)
	}
}

@Suite struct RepeatRuleTests {
	private func rule(_ value: String) -> RepeatRule { RepeatRule(value: value, device: tokyo) }

	@Test(arguments: [
		("FREQ=DAILY", RepeatRule.Preset.daily, "毎日"), ("FREQ=WEEKLY;INTERVAL=1;BYDAY=FR,MO,TU,WE,TH;WKST=SU", .weekdays, "平日"),
		("FREQ=WEEKLY;UNTIL=20260731T111300Z;BYDAY=SU,SA", .weekends, "週末"), ("FREQ=WEEKLY;INTERVAL=2", .biweekly, "2週間ごと"),
		("FREQ=MONTHLY;INTERVAL=3", .every3Months, "3か月ごと"), ("FREQ=YEARLY;UNTIL=20291225", .yearly, "毎年"),
		("FREQ=WEEKLY;INTERVAL=21;UNTIL=20261225;BYDAY=MO,FR", nil, "21週間ごとの月曜日および金曜日"),
		("FREQ=MONTHLY;BYDAY=FR;BYSETPOS=1", nil, "毎月第1金曜日"), ("FREQ=MONTHLY;BYDAY=-1SU", nil, "毎月最後の日曜日"),
		("FREQ=MONTHLY;BYMONTHDAY=25,10,1", nil, "毎月1日、10日および25日"), ("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=1", nil, "カスタム"),
		("FREQ=YEARLY;BYMONTH=1,7", nil, "カスタム"), ("FREQ=HOURLY", nil, "カスタム"),
		("FREQ=WEEKLY;BYDAY=", nil, "カスタム"), ("FREQ=MONTHLY;BYMONTHDAY=1,foo", nil, "カスタム"), ("FREQ=MONTHLY;BYDAY=1FR;BYSETPOS=2", nil, "カスタム"),
	] as [(String, RepeatRule.Preset?, String)])
	func `純正と同じ選択肢と文にする`(_ value: String, _ preset: RepeatRule.Preset?, _ text: String) {
		#expect(rule(value).preset == preset)
		#expect(rule(value).text == text)
	}

	@Test func `終了日は期日と同じ型で書き、その日の回を必ず含める`() {
		let day = Due(day: observed, device: tokyo), time = Due(date: observed, hasTime: true, timeZone: tokyo)
		let rule = RepeatRule(.biweekly, end: .through(observed, device: tokyo))
		#expect(rule.value(for: day, device: tokyo) == "FREQ=WEEKLY;INTERVAL=2;UNTIL=20261225")
		#expect(rule.value(for: time, device: tokyo) == "FREQ=WEEKLY;INTERVAL=2;UNTIL=20261225T145959Z")
		#expect(self.rule("FREQ=WEEKLY;INTERVAL=2;UNTIL=20261225T145959Z").value(for: day, device: tokyo) == "FREQ=WEEKLY;INTERVAL=2;UNTIL=20261225")
	}

	@Test func `期日を終了日より後ろへ動かすと、終了日も付いてくる`() {
		let document = task("DUE;VALUE=DATE:20261225", "RRULE:FREQ=DAILY;UNTIL=20261227").changed { $0.due?.date.addTimeInterval(5 * 86400) }
		#expect(document.schedule.last == "RRULE:FREQ=DAILY;UNTIL=20261230")
		var details = document.details(device: tokyo)
		details.rule = RepeatRule(.weekly, end: .on(observed))
		#expect(details.rule?.end == .on(details.due!.date))
	}

	@Test func `他のアプリが決めた終わりの瞬間は、期日の時刻を直しても変えない`() {
		let document = task("DUE;TZID=America/New_York:20261225T090000", "RRULE:INTERVAL=2;FREQ=DAILY;UNTIL=20261228T045959Z").changed { $0.due?.date.addTimeInterval(3600) }
		#expect(document.schedule.last == "RRULE:FREQ=DAILY;INTERVAL=2;UNTIL=20261228T045959Z")
	}

	@Test func `時刻を付けたり変えたりしても、除いた回は除いたままになる`() {
		let days = task("DTSTART;VALUE=DATE:20261225", "DUE;VALUE=DATE:20261225", "RRULE:FREQ=DAILY", "EXDATE;VALUE=DATE:20261226,20261227")
		let timed = days.changed { $0.addTime(now: observed, device: tokyo) }
		#expect(timed.properties(["EXDATE"]) == ["EXDATE;TZID=Asia/Tokyo:20261226T170000", "EXDATE;TZID=Asia/Tokyo:20261227T170000"])
		#expect(timed.changed { $0.due?.date.addTimeInterval(3600) }.properties(["EXDATE"]).first == "EXDATE;TZID=Asia/Tokyo:20261226T180000")
		#expect(timed.changed { $0.removeTime(device: tokyo) }.properties(["EXDATE"]) == ["EXDATE;VALUE=DATE:20261226", "EXDATE;VALUE=DATE:20261227"])
		#expect(task("DUE;TZID=Asia/Tokyo:20261225T170000", "RRULE:FREQ=DAILY", "RDATE;TZID=Asia/Tokyo:20261226T090000").changed { $0.due?.date.addTimeInterval(3600) }
			.properties(["RDATE"]) == ["RDATE;TZID=Asia/Tokyo:20261226T090000"])
		// 期日の時間帯が端末と違っても、日付だけの値の日にちはずれない。
		#expect(task("DUE;TZID=America/New_York:20261225T090000", "RRULE:FREQ=DAILY", "EXDATE;VALUE=DATE:20261226").changed { $0.due?.date.addTimeInterval(3600) }
			.properties(["EXDATE"]) == ["EXDATE;TZID=America/New_York:20261226T100000"])
	}

	@Test func `画面で選べない規則は、期日を動かしても残る`() {
		let document = task("DUE;VALUE=DATE:20261225", "RRULE:FREQ=YEARLY;BYMONTH=1,7;COUNT=4").changed { $0.due?.date.addTimeInterval(86400) }
		#expect(document.schedule == ["DTSTART;VALUE=DATE:20261226", "DUE;VALUE=DATE:20261226", "RRULE:FREQ=YEARLY;BYMONTH=1,7;COUNT=4"])
	}
}

@Suite struct ScheduleTextTests {
	@Test(arguments: [
		("DUE;VALUE=DATE:20261224", "昨日", true), ("DUE;VALUE=DATE:20261225", "今日", false), ("DUE;VALUE=DATE:20261227", "明後日", false),
		("DUE;VALUE=DATE:20270103", "2027/01/03", false), ("DUE;TZID=Asia/Tokyo:20261225T010000", "今日 1:00", true),
		("DUE;TZID=Asia/Tokyo:20261225T170000", "今日 17:00", false), ("DUE;TZID=America/New_York:20261226T090000", "明日 23:00（9:00 GMT-5）", false),
		("DUE:20261226T030000Z", "明日 12:00（3:00 GMT）", false),
	])
	func `純正と同じ表記にする`(_ line: String, _ text: String, _ overdue: Bool) throws {
		let due = try #require(task(line).details(device: tokyo).due)
		#expect(due.text(now: observed, device: tokyo) == text)
		#expect(due.isOverdue(now: observed, device: tokyo) == overdue)
	}
}

@Suite struct TimeZoneDefinitionTests {
	@Test func `夏時間のある時間帯は、毎年の切り替えの規則で書く`() {
		#expect(newYork.definition(around: observed) == [
			"BEGIN:VTIMEZONE", "TZID:America/New_York",
			"BEGIN:STANDARD", "DTSTART:20261101T020000", "TZOFFSETFROM:-0400", "TZOFFSETTO:-0500", "RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU", "END:STANDARD",
			"BEGIN:DAYLIGHT", "DTSTART:20260308T020000", "TZOFFSETFROM:-0500", "TZOFFSETTO:-0400", "RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU", "END:DAYLIGHT",
			"END:VTIMEZONE",
		])
		#expect(TimeZone(identifier: "Europe/Berlin")!.definition(around: observed).contains("RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU"))
	}

	@Test func `最初の切り替えより前の期日にも、ずれが決まる`() {
		for id in TimeZone.knownTimeZoneIdentifiers {
			let zone = TimeZone(identifier: id)!
			let date = Date(timeIntervalSince1970: 1_767_225_600)
			let starts = zone.definition(around: date).filter { $0.hasPrefix("DTSTART:") }.map { String($0.dropFirst(8)) }
			#expect(starts.contains { $0 < "20260101T000000" }, "\(id)")
		}
	}

	@Test func `毎年の規則にならない時間帯は、切り替えの日付を並べる`() {
		let lines = TimeZone(identifier: "Africa/Casablanca")!.definition(around: observed)
		#expect(lines.contains { $0.hasPrefix("RDATE:") } && !lines.contains { $0.hasPrefix("RRULE:") })
	}
}

@Suite struct ConflictRestoreTests {
	@Test func `残した日時を選んだとき、時間帯の定義がなければ作る`() {
		var document = task("DUE;VALUE=DATE:20261225")
		document.restore(.schedule, ["DUE;TZID=America/New_York:20261226T090000"], zonesFrom: nil)
		#expect(document.text.contains("BEGIN:VTIMEZONE\r\nTZID:America/New_York\r\n"))
	}
}

@Suite struct AlarmMergeTests {
	private func alarm(_ time: String, _ extra: String...) -> [String] { ["BEGIN:VALARM", "TRIGGER;VALUE=DATE-TIME:\(time)"] + extra + ["END:VALARM"] }
	private func text(_ due: String, _ alarm: [String], _ title: String = "A") -> String { ics("a", ["SUMMARY:\(title)", "DUE:\(due)"] + alarm) }

	@Test func `端末の期日を採るときは通知も端末のものにし、残した方を選べば通知も戻る`() async throws {
		let base = text("20261225T080000Z", alarm("20261225T080000Z"))
		let local = text("20261226T080000Z", alarm("20261226T080000Z"))
		let remote = text("20261227T080000Z", alarm("20261227T080000Z"), "B")
		let merged = merge(base: base, local: local, remote: remote)
		let document = TaskDocument(try #require(merged.text))
		#expect(document.title == "B")
		#expect(document.triggers == ["20261226T080000Z"])
		guard case .field("schedule", let lines) = merged.alternatives.first else { Issue.record(); return }
		var restored = document
		restored.restore(.schedule, lines, zonesFrom: nil)
		#expect(restored.triggers == ["20261227T080000Z"])
		#expect(restored.value("DUE") == "20261227T080000Z")
	}

	@Test func `他の端末で通知を確認しただけなら、期日の競合にしない`() {
		let base = text("20261225T080000Z", alarm("20261225T080000Z"))
		let merged = merge(base: base, local: text("20261226T080000Z", alarm("20261226T080000Z")), remote: text("20261225T080000Z", alarm("20261225T080000Z", "ACKNOWLEDGED:20261225T080100Z")))
		#expect(merged.alternatives.isEmpty)
		#expect(TaskDocument(merged.text ?? "").triggers == ["20261226T080000Z"])
	}
}
