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
		("FREQ=MONTHLY;BYDAY=FR;BYSETPOS=1", nil, "毎月第1金曜日"), ("FREQ=MONTHLY;BYDAY=-1SU", nil, "毎月最終日曜日"),
		("FREQ=MONTHLY;BYMONTHDAY=25,10,1", nil, "毎月1日、10日、および25日"), ("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=1", nil, "毎月最初の平日"),
		("FREQ=MONTHLY;INTERVAL=2;BYSETPOS=-1;BYDAY=SU,SA", nil, "2か月ごとの最後の週末"), ("FREQ=YEARLY;BYMONTH=1,7", nil, "毎年1月および7月"),
		("FREQ=YEARLY;BYMONTH=1,12;BYDAY=1SU", nil, "毎年1月および12月の第1日曜日"), ("FREQ=MONTHLY;BYMONTH=1,12;BYSETPOS=-1;BYDAY=SU,SA", nil, "毎年1月および12月の最後の週末"),
		// 年に 1 回しか来ないので、「それぞれの月の」とは書けない。
		("FREQ=YEARLY;BYMONTH=1,12;BYSETPOS=-1;BYDAY=SU,SA", nil, "カスタム"), ("FREQ=YEARLY;BYDAY=1SU", nil, "カスタム"),
		("FREQ=MONTHLY;BYMONTHDAY=-1", nil, "カスタム"), ("FREQ=MONTHLY;BYDAY=1MO,3MO", nil, "カスタム"), ("FREQ=DAILY;BYDAY=MO", nil, "カスタム"),
		("FREQ=HOURLY", nil, "カスタム"),
		("FREQ=WEEKLY;BYDAY=", nil, "カスタム"), ("FREQ=MONTHLY;BYMONTHDAY=1,foo", nil, "カスタム"), ("FREQ=MONTHLY;BYDAY=1FR;BYSETPOS=2", nil, "カスタム"),
	] as [(String, RepeatRule.Preset?, String)])
	func `純正と同じ選択肢と文にする`(_ value: String, _ preset: RepeatRule.Preset?, _ text: String) {
		#expect(rule(value).preset == preset)
		#expect(rule(value).text == text)
	}

	@Test func `終了日は期日と同じ型で書き、その日の回を必ず含める`() {
		let day = Due(day: observed, device: tokyo), time = Due(date: observed, hasTime: true, timeZone: tokyo)
		let rule = RepeatRule(.biweekly, end: .through(observed, device: tokyo))
		#expect(rule.value(for: day) == "FREQ=WEEKLY;INTERVAL=2;UNTIL=20261225")
		#expect(rule.value(for: time) == "FREQ=WEEKLY;INTERVAL=2;UNTIL=20261225T145959Z")
		#expect(self.rule("FREQ=WEEKLY;INTERVAL=2;UNTIL=20261225T145959Z").value(for: day) == "FREQ=WEEKLY;INTERVAL=2;UNTIL=20261225")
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

/// 期待する規則は、純正の画面で同じものを選んで送られたもの(2026-12-27、iOS 27.3)。
@Suite struct RepeatPatternTests {
	/// 2026-12-27 は日曜日。
	private let start = RepeatPattern.Start(Date(timeIntervalSince1970: 1_798_300_800), timeZone: tokyo)

	private func value(_ change: (inout RepeatPattern) -> Void) -> String? {
		var pattern = RepeatPattern()
		change(&pattern)
		return pattern.rule(from: start, end: .never)?.value(for: Due(day: observed, device: tokyo))
	}

	@Test func `期日と同じ日だけなら規則に書かず、最後の 1 つは外せない`() {
		#expect(value { $0.unit = .weekly; $0.toggle(weekday: 0, from: start) } == "FREQ=WEEKLY")
		#expect(value { $0.unit = .weekly; $0.toggle(weekday: 1, from: start) } == "FREQ=WEEKLY;BYDAY=SU,MO")
		#expect(value { $0.unit = .weekly; $0.toggle(weekday: 1, from: start); $0.toggle(weekday: 0, from: start) } == "FREQ=WEEKLY;BYDAY=MO")
		#expect(value { $0.unit = .monthly; $0.interval = 2 } == "FREQ=MONTHLY;INTERVAL=2")
	}

	@Test func `選んだ日と月と、第 n 曜日を書く`() {
		#expect(value { $0.unit = .monthly; $0.toggle(monthDay: 31, from: start); $0.toggle(monthDay: 2, from: start) } == "FREQ=MONTHLY;BYMONTHDAY=2,27,31")
		#expect(value { $0.unit = .monthly; $0.ordinal = .init(-1, .weekend) } == "FREQ=MONTHLY;BYSETPOS=-1;BYDAY=SU,SA")
		#expect(value { $0.unit = .yearly; $0.toggle(month: 1, from: start) } == "FREQ=YEARLY;BYMONTH=1,12")
		#expect(value { $0.unit = .yearly; $0.toggle(month: 1, from: start); $0.ordinal = .init(1, .sunday) } == "FREQ=YEARLY;BYMONTH=1,12;BYDAY=1SU")
		// 月を選んでいなくても、期日の月に絞る。絞らないと、年の最初の日曜日になる。
		#expect(value { $0.unit = .yearly; $0.ordinal = .init(1, .sunday) } == "FREQ=YEARLY;BYMONTH=12;BYDAY=1SU")
	}

	@Test func `いくつもの月の週末は毎月の規則で書き、書けない間隔は断る`() {
		func change(_ pattern: inout RepeatPattern) { pattern.unit = .yearly; pattern.toggle(month: 1, from: start); pattern.ordinal = .init(-1, .weekend) }
		#expect(value(change) == "FREQ=MONTHLY;BYMONTH=1,12;BYSETPOS=-1;BYDAY=SU,SA")
		#expect(value { change(&$0); $0.interval = 2 } == nil)
		#expect(value { change(&$0); $0.interval = 2; $0.toggle(month: 1, from: start) } == "FREQ=YEARLY;INTERVAL=2;BYMONTH=12;BYSETPOS=-1;BYDAY=SU,SA")
	}

	@Test(arguments: [
		"FREQ=DAILY;INTERVAL=3", "FREQ=WEEKLY;INTERVAL=2;BYDAY=SU,MO;WKST=SU", "FREQ=MONTHLY;BYMONTHDAY=27", "FREQ=MONTHLY;BYDAY=-1FR", "FREQ=MONTHLY;BYSETPOS=2;BYDAY=MO,TU,WE,TH,FR",
		"FREQ=YEARLY;INTERVAL=2;BYMONTH=3,4,5", "FREQ=YEARLY;BYMONTH=3;BYSETPOS=1;BYDAY=SU,MO,TU,WE,TH,FR,SA", "FREQ=MONTHLY;BYMONTH=1,12;BYSETPOS=-1;BYDAY=SU,SA",
	])
	func `読んだ規則を選び直さずに書くと、元と同じになる`(_ text: String) throws {
		let pattern = try #require(RepeatPattern(RepeatRule(value: text, device: tokyo)))
		#expect(pattern.rule(from: start, end: .never)?.value(for: Due(day: observed, device: tokyo)) == text)
	}
}

@Suite struct DueTimeZoneTests {
	@Test func `時間帯を変えても時計の数字は変わらず、通知と終わりは一緒に動く`() {
		let document = task("DTSTART;TZID=Asia/Tokyo:20261225T170000", "DUE;TZID=Asia/Tokyo:20261225T170000", "RRULE:FREQ=DAILY;UNTIL=20261231T145959Z",
			"BEGIN:VALARM", "TRIGGER;VALUE=DATE-TIME:20261225T080000Z", "END:VALARM").changed { $0.setTimeZone(newYork) }
		#expect(document.schedule == ["DTSTART;TZID=America/New_York:20261225T170000", "DUE;TZID=America/New_York:20261225T170000", "RRULE:FREQ=DAILY;UNTIL=20270101T045959Z"])
		#expect(document.triggers == ["20261225T220000Z"])
		#expect(document.text.contains("BEGIN:VTIMEZONE\r\nTZID:America/New_York\r\n"))
	}

	@Test func `他の時間帯の期日は、詳細画面ではその時間帯の日時で出し、時刻を外すとその日付が残る`() throws {
		let document = task("DUE;TZID=America/New_York:20261225T200000", "RRULE:FREQ=DAILY;UNTIL=20270101T045959Z")
		let due = try #require(document.details(device: tokyo).due)
		#expect(due.ownDayText(now: observed, device: tokyo) == "2026年12月25日 金曜日")
		#expect(due.ownTimeText(device: tokyo) == "20:00 GMT-5")
		#expect(due.ownTimeText(device: newYork) == "20:00")
		#expect(document.changed { $0.removeTime(device: tokyo) }.schedule == ["DTSTART;VALUE=DATE:20261225", "DUE;VALUE=DATE:20261225", "RRULE:FREQ=DAILY;UNTIL=20261231"])
	}

	@Test func `時間帯は、日本語と英語の都市名と呼び名で探せる`() throws {
		let all = TimeZoneChoice.all(at: observed, locale: Locale(identifier: "ja_JP"))
		func ids(_ query: String) -> [String] { all.filter { $0.matches(query) }.map(\.id) }
		#expect(ids("ニューヨーク") == ["America/New_York"])
		#expect(ids("new york") == ["America/New_York"])
		#expect(ids("米国東部").contains("America/New_York"))
		#expect(ids("イギリス").contains("Europe/London"))
		#expect(all.first { $0.id == "America/New_York" }?.detail.contains("GMT-5") == true)
		#expect(!all.contains { $0.city.isEmpty || $0.city.contains("不明") })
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

/// 詳細画面でリストを選び直したとき。
@Suite struct MovingListTests {
	private let work = home + "work/", href = list + "a.ics"
	private let server = FakeServer(), store: TaskStore, sync: AccountSync

	init() async throws {
		store = try TaskStore(path: ":memory:")
		sync = AccountSync(store: store, transport: FakeTransport(server: server), home: home)
		server.state.withLock { $0.lists[home + "work/"] = "Work" }
		server.put(list + "a.ics", ics("a", "SUMMARY:Alpha", "X-APPLE-SORT-ORDER:3", "X-KEEP:1", "BEGIN:VALARM", "UID:m", "X-WR-ALARMUID:m", "TRIGGER:PT0S", "END:VALARM"))
		#expect(try await sync.sync() == .finished)
	}

	private func moveRenaming(to title: String, base: String? = nil) async throws {
		let base = if let base { base } else { try #require(try await store.item(href)?.current) }
		var document = TaskDocument(base)
		document.setTitle(title, now: observed)
		try await store.commit(document.text, base: base, href: href, movingTo: work)
	}

	private func moved() async throws -> StoredItem {
		let items = try await store.items(in: work)
		#expect(items.count == 1)
		return try #require(items.first)
	}

	@Test func `新しい番号で移した先に作り、元を消す`() async throws {
		try await moveRenaming(to: "Bravo")
		#expect(try await store.items(in: list).isEmpty)
		#expect(try await sync.sync() == .finished)
		#expect(server.text(href) == nil)
		let item = try await moved(), text = try #require(server.text(item.href)), document = TaskDocument(text)
		#expect(item.href == work + document.uid + ".ics" && document.uid != "a")
		#expect(document.title == "Bravo" && text.contains("X-KEEP:1") && !text.contains("SORT-ORDER"))
		let ids = document.alarms[0].filter { ["UID", "X-WR-ALARMUID"].contains($0.name) }.map(\.value)
		#expect(ids.count == 2 && Set(ids).count == 1 && ids[0] != "m")
	}

	@Test func `移した先を作ってから、元を消す`() async throws {
		try await moveRenaming(to: "Bravo")
		#expect(try await sync.sync() == .finished)
		#expect(server.state.withLock { $0.requests.map(\.method).filter { ["PUT", "DELETE"].contains($0) } } == ["PUT", "DELETE"])
	}

	@Test(arguments: [403, 503]) func `移した先に作れない間は、サーバーの元の項目を消さない`(_ status: Int) async throws {
		server.onRequest { $0.method == "PUT" ? .status(status) : .none }
		try await moveRenaming(to: "Bravo")
		_ = try await sync.sync()
		_ = try await sync.sync()
		#expect(server.text(href) != nil && server.requests("DELETE").isEmpty)
		#expect(TaskDocument(try await moved().current!).title == "Bravo")
		// 作れるようになったら、元も消える。断られたものは、編集し直すと送る。
		server.onRequest { _ in .none }
		let item = try await moved()
		_ = try await store.commit(item.current!.replacing("Bravo", with: "Charlie"), base: item.current!, href: item.href, in: work)
		#expect(try await sync.sync() == .finished)
		#expect(server.text(href) == nil && server.text(item.href)?.contains("SUMMARY:Charlie") == true)
	}

	@Test func `送る前にもう一度移しても、最後の移した先ができるまで元を消さない`() async throws {
		try await moveRenaming(to: "Bravo")
		let item = try await moved()
		try await store.commit(item.current!, base: item.current!, href: item.href, movingTo: list)
		server.onRequest { $0.method == "PUT" ? .status(503) : .none }
		_ = try await sync.sync()
		#expect(server.text(href) != nil)
		server.onRequest { _ in .none }
		#expect(try await sync.sync() == .finished)
		#expect(server.text(href) == nil && server.requests("DELETE").count == 1)
		#expect(try await store.items(in: list).count == 1)
	}

	@Test func `送る前に移した先を消したら、元も消える`() async throws {
		try await moveRenaming(to: "Bravo")
		let item = try await moved()
		try await store.delete(item.href)
		#expect(try await sync.sync() == .finished)
		#expect(server.text(href) == nil && server.requests("PUT").isEmpty)
	}

	@Test func `開いている間に届いた変更も、選んでいない競合も、一緒に移る`() async throws {
		let base = try #require(try await store.item(href)?.current)
		server.put(href, ics("a", "SUMMARY:Server", "DESCRIPTION:memo"))
		#expect(try await sync.sync() == .finished)
		try await moveRenaming(to: "Bravo", base: base)
		let item = try await moved()
		#expect(TaskDocument(item.current!).title == "Bravo" && TaskDocument(item.current!).notes == "memo")
		#expect(try await store.conflicts(for: item.href).map(\.summary) == [.title("Server")])
		#expect(try await store.conflicts(for: href).isEmpty)
		// 移した先で競合を片付けてから、さらに元のリストへ戻しても残る。
		try await store.commit(item.current!, base: item.current!, href: item.href, movingTo: list)
		let back = try #require(try await store.items(in: list).first)
		#expect(try await store.conflicts(for: back.href).map(\.summary) == [.title("Server")])
		#expect(try await store.items(in: work).isEmpty)
	}

	@Test func `まだ受け取っていない変更があれば、元のほうも消さずに残す`() async throws {
		server.put(href, ics("a", "SUMMARY:Server"))
		try await moveRenaming(to: "Bravo")
		_ = try await sync.sync()
		_ = try await sync.sync()
		#expect(server.text(href)?.contains("SUMMARY:Server") == true)
		#expect(TaskDocument(server.text(try await moved().href)!).title == "Bravo")
	}

	@Test func `開いている間に他の端末が消していても、書いた内容は移した先に残る`() async throws {
		let base = try #require(try await store.item(href)?.current)
		server.remove(href)
		#expect(try await sync.sync() == .finished)
		try await moveRenaming(to: "Bravo", base: base)
		#expect(TaskDocument(try await moved().current!).title == "Bravo")
		#expect(try await store.item(href) == nil)
	}

	@Test func `回ごとに変えた部品も、同じ新しい番号になる`() async throws {
		server.put(href, ics("a", "SUMMARY:A", "DUE;VALUE=DATE:20261225", "RRULE:FREQ=DAILY", "END:VTODO", "BEGIN:VTODO", "UID:a", "RECURRENCE-ID;VALUE=DATE:20261226", "SUMMARY:B"))
		#expect(try await sync.sync() == .finished)
		let base = try #require(try await store.item(href)?.current)
		try await store.commit(base, base: base, href: href, movingTo: work)
		let text = try await moved().current!
		#expect(!text.contains("UID:a\r\n") && text.components(separatedBy: "UID:" + TaskDocument(text).uid + "\r\n").count == 3)
	}
}
