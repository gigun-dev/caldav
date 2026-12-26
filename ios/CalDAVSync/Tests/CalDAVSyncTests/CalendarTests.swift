import Foundation
import Testing
@testable import CalDAVSync

private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
private let newYork = TimeZone(identifier: "America/New_York")!

private func date(_ text: String, _ zone: TimeZone = tokyo) -> Date { Calendar.gregorian(zone).date(iCalendar: text)! }

private func vevent(_ lines: String...) -> String {
	(["BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:VEVENT", "UID:e"] + lines + ["END:VEVENT", "END:VCALENDAR"]).map { $0 + "\r\n" }.joined()
}

/// `from` から `to` の日の前までに見える回を、「始まり/終わり」で返す。
private func shown(_ text: String, _ from: String, _ to: String, device: TimeZone = tokyo) throws -> [String] {
	let calendar = Calendar.gregorian(device)
	let event = try #require(CalendarEvent(text, device: device))
	return event.occurrences(in: DateInterval(start: date(from, device), end: date(to, device)), href: "e", list: "l").sorted { $0.start < $1.start }.map { found in
		func text(_ date: Date) -> String { found.isAllDay ? calendar.iCalendarDay(date) : String(calendar.iCalendarTime(date).dropLast(2)) }
		return "\(text(found.start))/\(text(found.end))"
	}
}

@Suite struct EventExpansionTests {
	@Test func 終わりの書き方ごとの長さ() throws {
		#expect(try shown(vevent("DTSTART;TZID=Asia/Tokyo:20270104T100000", "DTEND;TZID=Asia/Tokyo:20270104T113000"), "20270104", "20270105") == ["20270104T1000/20270104T1130"])
		#expect(try shown(vevent("DTSTART;TZID=Asia/Tokyo:20270104T100000", "DURATION:PT1H30M"), "20270104", "20270105") == ["20270104T1000/20270104T1130"])
		#expect(try shown(vevent("DTSTART;TZID=Asia/Tokyo:20270104T000000"), "20270104", "20270105") == ["20270104T0000/20270104T0000"])
		#expect(try shown(vevent("DTSTART;VALUE=DATE:20270104"), "20270104", "20270106") == ["20270104/20270105"])
		#expect(try shown(vevent("DTSTART;VALUE=DATE:20270104", "DURATION:P1W"), "20270110", "20270111") == ["20270104/20270111"])
		// DTEND の日は含まない。
		#expect(try shown(vevent("DTSTART;VALUE=DATE:20270104", "DTEND;VALUE=DATE:20270106"), "20270106", "20270107") == [])
	}

	@Test func 期間より前に始まった回も見える() throws {
		let night = vevent("DTSTART;TZID=Asia/Tokyo:20270101T220000", "DTEND;TZID=Asia/Tokyo:20270102T060000", "RRULE:FREQ=DAILY")
		#expect(try shown(night, "20270110", "20270111") == ["20270109T2200/20270110T0600", "20270110T2200/20270111T0600"])
	}

	@Test func 回数は最初の回から数える() throws {
		// 1 回目から順に 4、6、8、11、13 日。
		let text = vevent("DTSTART;TZID=Asia/Tokyo:20270104T090000", "RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR;COUNT=5", "EXDATE;TZID=Asia/Tokyo:20270106T090000")
		#expect(try shown(text, "20270101", "20270201") == ["20270104T0900/20270104T0900", "20270108T0900/20270108T0900", "20270111T0900/20270111T0900", "20270113T0900/20270113T0900"])
		#expect(try shown(text, "20270112", "20270201") == ["20270113T0900/20270113T0900"])
	}

	@Test func 終了日の回まで見える() throws {
		// 純正は、前の回の日の終わりを UTC で書く(docs/modeling/20 の 6 節)。
		#expect(try shown(vevent("DTSTART;TZID=Asia/Tokyo:20270101T180000", "RRULE:FREQ=WEEKLY;UNTIL=20270108T145959Z"), "20270101", "20270201").count == 2)
		#expect(try shown(vevent("DTSTART;VALUE=DATE:20270101", "RRULE:FREQ=WEEKLY;UNTIL=20270108"), "20270101", "20270201") == ["20270101/20270102", "20270108/20270109"])
	}

	@Test func 回ごとの変更は元の回と入れ替わる() throws {
		let text = [
			"BEGIN:VCALENDAR", "BEGIN:VEVENT", "UID:e", "DTSTART;TZID=Asia/Tokyo:20270104T090000", "DURATION:PT1H", "RRULE:FREQ=DAILY;COUNT=4", "END:VEVENT",
			// 別の日へ移した回、別の時間帯で書いた回、取りやめた回。
			"BEGIN:VEVENT", "UID:e", "RECURRENCE-ID;TZID=Asia/Tokyo:20270105T090000", "DTSTART;TZID=Asia/Tokyo:20270120T150000", "END:VEVENT",
			"BEGIN:VEVENT", "UID:e", "RECURRENCE-ID:20270106T000000Z", "DTSTART;TZID=Asia/Tokyo:20270106T100000", "END:VEVENT",
			"BEGIN:VEVENT", "UID:e", "RECURRENCE-ID;TZID=Asia/Tokyo:20270107T090000", "DTSTART;TZID=Asia/Tokyo:20270107T090000", "STATUS:CANCELLED", "END:VEVENT",
			"END:VCALENDAR",
		].joined(separator: "\r\n")
		#expect(try shown(text, "20270101", "20270115") == ["20270104T0900/20270104T1000", "20270106T1000/20270106T1000"])
		#expect(try shown(text, "20270115", "20270201") == ["20270120T1500/20270120T1500"])
	}

	@Test func 足した回と除いた回() throws {
		let text = vevent("DTSTART;VALUE=DATE:20270104", "RDATE;VALUE=DATE:20270110,20270112", "EXDATE;VALUE=DATE:20270112")
		#expect(try shown(text, "20270101", "20270201") == ["20270104/20270105", "20270110/20270111"])
	}

	@Test func 夏時間をまたいでも現地の時刻を保ち秒の長さは変えない() throws {
		// 2027-03-14 の 2 時に 1 時間進む。
		let daily = vevent("DTSTART;TZID=America/New_York:20270313T090000", "DTEND;TZID=America/New_York:20270313T100000", "RRULE:FREQ=DAILY")
		#expect(try shown(daily, "20270313", "20270315", device: newYork) == ["20270313T0900/20270313T1000", "20270314T0900/20270314T1000"])
		let night = "DTSTART;TZID=America/New_York:20270313T220000"
		// RFC 5545 §3.8.5.3: DTEND なら実際の長さ、DURATION の日数なら同じ時刻まで。
		#expect(try shown(vevent(night, "DTEND;TZID=America/New_York:20270314T220000"), "20270313", "20270314", device: newYork) == ["20270313T2200/20270314T2200"])
		#expect(try shown(vevent(night, "DURATION:PT24H"), "20270313", "20270314", device: newYork) == ["20270313T2200/20270314T2300"])
		#expect(try shown(vevent(night, "DURATION:P1D"), "20270313", "20270314", device: newYork) == ["20270313T2200/20270314T2200"])
	}

	@Test(arguments: ["COUNT=4", "UNTIL=20271107T083000Z"]) func 夏時間が終わる日に2度来る時刻は1回と数える(_ end: String) throws {
		let hourly = vevent("DTSTART;TZID=America/New_York:20271107T003000", "DURATION:PT10M", "RRULE:FREQ=HOURLY;\(end)")
		#expect(try shown(hourly, "20271107", "20271108", device: newYork).map { String($0.prefix(13)) } == ["20271107T0030", "20271107T0130", "20271107T0230", "20271107T0330"])
	}

	@Test(arguments: ["COUNT=3", "UNTIL=20271107T083000Z"]) func 夏時間が終わる日の2度目だけに当たる回は1度目に読み替える(_ end: String) throws {
		let hourly = vevent("DTSTART;TZID=America/New_York:20271107T003000", "DURATION:PT10M", "RRULE:FREQ=HOURLY;INTERVAL=2;\(end)")
		#expect(try shown(hourly, "20271107", "20271108", device: newYork).map { String($0.prefix(13)) } == ["20271107T0030", "20271107T0130", "20271107T0330"])
	}

	@Test(arguments: ["RRULE:FREQ=YEARLY;BYWEEKNO=20", "RRULE:FREQ=MINUTELY", "RRULE:FREQ=DAILY;BYHOUR=9,10", "RDATE;VALUE=PERIOD:20270105T000000Z/PT1H"])
	func 計算できない繰り返しは最初の回だけを出して知らせる(_ rule: String) throws {
		let text = vevent("DTSTART;TZID=Asia/Tokyo:20270104T090000", rule)
		#expect(try #require(CalendarEvent(text, device: tokyo)).isIncomplete)
		#expect(try shown(text, "20270101", "20280101") == ["20270104T0900/20270104T0900"])
	}

	@Test func ある回から後ろをまとめて変えた繰り返しは知らせる() throws {
		let text = vevent("DTSTART;TZID=Asia/Tokyo:20270104T090000", "RRULE:FREQ=DAILY", "END:VEVENT", "BEGIN:VEVENT",
			"RECURRENCE-ID;RANGE=THISANDFUTURE;TZID=Asia/Tokyo:20270106T090000", "DTSTART;TZID=Asia/Tokyo:20270106T100000")
		#expect(try #require(CalendarEvent(text, device: tokyo)).isIncomplete)
	}

	@Test(.timeLimit(.minutes(1))) func 来る日のない繰り返しは最初の回だけで計算をやめる() throws {
		let text = vevent("DTSTART;VALUE=DATE:00010101", "RRULE:FREQ=DAILY;BYMONTH=2;BYMONTHDAY=30;COUNT=5")
		let event = try #require(CalendarEvent(text, device: tokyo))
		#expect(!event.isIncomplete)
		let clock = ContinuousClock()
		#expect(clock.measure { _ = event.occurrences(in: DateInterval(start: date("20270101"), duration: 86400 * 21), href: "e", list: "l") } < .milliseconds(50))
	}

	@Test func 引用符で囲んだ時間帯の名前を読む() throws {
		#expect(try shown(vevent(#"DTSTART;TZID="America/New_York":20270104T090000"#), "20270104", "20270106") == ["20270104T2300/20270104T2300"])
	}

	@Test func 予定でないものと日時を読めないものは出さない() {
		#expect(CalendarEvent(ics("t", "SUMMARY:タスク"), device: tokyo) == nil)
		#expect(CalendarEvent(vevent("SUMMARY:日時なし"), device: tokyo) == nil)
	}
}

@Suite struct DayLayoutTests {
	private static let day = Calendar.gregorian(tokyo).dateInterval(of: .day, for: date("20270104"))!

	private static func schedule(_ events: [(String, String, String)]) -> DaySchedule {
		DaySchedule(events.map { title, start, end in
			let allDay = start.count == 8
			return EventOccurrence(id: title, key: .distantPast, href: title, list: "l", title: title, location: "", start: date(start), end: date(end), isAllDay: allDay, isRecurring: false)
		}, on: day, calendar: .gregorian(tokyo))
	}

	/// 予定の「時刻-時刻」と、左端と幅(純正の座標。時間軸は 69 から 399)。
	private static func frames(_ times: [String]) -> [String: ClosedRange<Double>] {
		let schedule = schedule(times.map { text in
			let parts = text.split(separator: "-").map { $0.split(separator: ":").map { padded(Int($0), 2) }.joined() }
			return (text, "20270104T\(parts[0])00", "20270104T\(parts[1])00")
		})
		return Dictionary(uniqueKeysWithValues: schedule.timed.map { block in
			let width = 330 / Double(block.columns), left = 69 + width * Double(block.column)
			return (block.id, left + 11 * Double(block.depth) ... left + width * Double(block.span))
		})
	}

	/// 純正カレンダー(iOS 27.3)で測った左端と幅。
	@Test(arguments: [
		["8:00-9:00": (69, 165), "8:30-9:30": (234, 165)],
		["14:00-16:00": (69, 165), "14:30-15:00": (234, 165), "15:15-15:45": (80, 319)],
		["14:00-15:00": (69, 165), "14:30-15:30": (234, 165), "15:00-16:00": (69, 165)],
		["8:00-10:00": (69, 165), "8:15-10:00": (234, 165), "8:45-10:00": (80, 154), "9:00-9:15": (245, 154)],
		["13:00-15:00": (69, 330), "14:00-16:00": (80, 319), "15:00-17:00": (91, 308), "16:00-18:00": (102, 297)],
		["14:00-17:00": (69, 165), "14:30-15:00": (234, 165), "15:00-16:00": (80, 154), "15:30-16:30": (234, 165)],
		["8:00-12:00": (69, 330), "11:00-12:00": (80, 319)],
	] as [[String: (Double, Double)]])
	func 重なりを純正と同じ位置に置く(_ expected: [String: (Double, Double)]) throws {
		let frames = Self.frames(Array(expected.keys))
		for (name, (left, width)) in expected {
			let frame = try #require(frames[name])
			#expect(abs(frame.lowerBound - left) < 1 && abs(frame.upperBound - left - width) < 1, "\(name): \(frame)")
		}
	}

	@Test func 同時の予定は等分する() {
		let schedule = Self.schedule((1 ... 7).map { ("M\($0)", "20270104T100000", "20270104T110000") })
		#expect(schedule.timed.map(\.column) == Array(0 ... 6))
		#expect(schedule.timed.allSatisfy { $0.columns == 7 && $0.span == 1 && $0.depth == 0 })
	}

	@Test func 同じ列の予定どうしは必ずずらす() {
		var random = SystemRandomNumberGenerator()
		for _ in 0 ..< 300 {
			let events = (0 ..< 12).map { i in
				let start = Int.random(in: 0 ..< 80, using: &random) * 15, end = min(start + Int.random(in: 0 ... 16, using: &random) * 15, 1425)
				func time(_ m: Int) -> String { "20270104T\(padded(m / 60, 2))\(padded(m % 60, 2))00" }
				return ("e\(i)", time(start), time(end))
			}
			let blocks = Self.schedule(events).timed
			for (i, a) in blocks.enumerated() {
				#expect(a.column + a.span <= a.columns && a.span > 0)
				for b in blocks[..<i] where a.column == b.column && a.start < b.drawnEnd { #expect(a.depth > b.depth) }
			}
		}
	}

	@Test func 日をまたぐ予定はその日の分だけを描く() {
		let schedule = Self.schedule([("夜勤", "20270103T220000", "20270104T060000"), ("出張", "20270104T220000", "20270105T060000"), ("昨日まで", "20270103T220000", "20270104T000000"), ("長さなし", "20270104T120000", "20270104T120000")])
		#expect(schedule.timed.map(\.id) == ["夜勤", "長さなし", "出張"])
		#expect(schedule.timed.map { [$0.start, $0.end, $0.drawnEnd] } == [[0, 360, 360], [720, 720, 735], [1320, 1440, 1440]])
		#expect(schedule.timed.map(\.continuesTomorrow) == [false, false, true])
	}

	@Test func 終日は長いものから並べる() {
		#expect(Self.schedule([("1日", "20270104", "20270105"), ("3日", "20270103", "20270106")]).allDay.map(\.id) == ["3日", "1日"])
	}
}

@Suite struct MonthLayoutTests {
	private static func calendar(_ firstWeekday: Int = 1) -> Calendar {
		var calendar = Calendar.gregorian(tokyo)
		calendar.firstWeekday = firstWeekday
		return calendar
	}

	private static func bars(_ week: Int, _ events: [(String, String, String)]) -> MonthBars {
		MonthBars(events.map { title, start, end in
			EventOccurrence(id: title, key: .distantPast, href: title, list: "l", title: title, location: "", start: date(start), end: date(end), isAllDay: start.count == 8, isRecurring: false)
		}, in: MonthWeek.weeks(of: date("20261201"), calendar: calendar())[week], calendar: calendar())
	}
	/// 「段 題名 始まりの日..終わりの日」。日は週の中の位置。
	private static func text(_ bars: MonthBars) -> [String] {
		bars.bars.map { "\($0.lane) \($0.id) \($0.days.lowerBound)..\($0.days.upperBound - 1)" }.sorted()
	}

	@Test func 月の変わり目の週は月ごとの段に分かれる() {
		func shape(_ month: String, _ first: Int) -> [[Int]] { MonthWeek.weeks(of: date(month), calendar: Self.calendar(first)).map { [$0.column, $0.days.count] } }
		#expect(shape("20261215", 1) == [[2, 5], [0, 7], [0, 7], [0, 7], [0, 5]])
		#expect(shape("20270101", 1) == [[5, 2], [0, 7], [0, 7], [0, 7], [0, 7], [0, 1]])
		#expect(shape("20270101", 2) == [[4, 3], [0, 7], [0, 7], [0, 7], [0, 7]])
		// 日曜から始まる 28 日の月は、ちょうど 4 段。
		#expect(shape("20260201", 1) == [[0, 7], [0, 7], [0, 7], [0, 7]])
	}

	@Test func 日をまたぐ予定は1本につながり終日と時刻の順に積む() {
		let bars = Self.bars(4, [("会議", "20261228T090000", "20261228T100000"), ("夜勤", "20261228T220000", "20261229T060000"), ("終日", "20261228", "20261229"), ("旅行", "20261229", "20270102")])
		#expect(Self.text(bars) == ["0 旅行 2..4", "0 終日 1..1", "1 夜勤 1..2", "2 会議 1..1"])
		#expect(bars.more == [0, 0, 0, 0, 0])
	}

	@Test func 四件以上の日がある週は2段と残りの数にする() {
		let many = (0 ..< 8).map { ("X\($0)", "20261221T0\($0)0000", "20261221T0\($0)3000") }
		let bars = Self.bars(3, many + [("Y", "20261222T090000", "20261222T100000")])
		#expect(Self.text(bars) == ["0 X0 1..1", "0 Y 2..2", "1 X1 1..1"])
		#expect(bars.more == [0, 6, 0, 0, 0, 0, 0])
	}

	@Test func 夜の0時に終わる予定は次の日に出さない() {
		#expect(Self.text(Self.bars(3, [("夜", "20261221T220000", "20261222T000000"), ("点", "20261222T000000", "20261222T000000")])) == ["0 夜 1..1", "0 点 2..2"].sorted())
	}
}

@Suite struct CalendarSyncTests {
	private let calendar = "/dav/calendars/u/calendar/"

	private func response(_ components: String?) throws -> [TaskList] {
		let set = components.map { "<c:supported-calendar-component-set>\($0)</c:supported-calendar-component-set>" } ?? ""
		return try Multistatus(Data("""
		<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:response><d:href>\(calendar)</d:href><d:propstat><d:prop>\
		<d:resourcetype><d:collection/><c:calendar/></d:resourcetype>\(set)</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>
		""".utf8)).taskLists
	}

	@Test func 置けるものの種類を読む() throws {
		#expect(try response(#"<c:comp name="VEVENT"/>"#).map { [$0.holdsTasks, $0.holdsEvents] } == [[false, true]])
		#expect(try response(#"<c:comp name="VTODO"/>"#).map { [$0.holdsTasks, $0.holdsEvents] } == [[true, false]])
		#expect(try response(nil).map { [$0.holdsTasks, $0.holdsEvents] } == [[true, true]])
		#expect(try response(#"<c:comp name="VJOURNAL"/>"#).isEmpty)
	}

	@Test func サーバーの予定が日ごとに並びタスクの一覧には混ざらない() async throws {
		let server = FakeServer()
		server.state.withLock { $0.lists[calendar] = "Calendar" }
		server.put(calendar + "a.ics", vevent("SUMMARY:朝会", "DTSTART;TZID=Asia/Tokyo:20270104T090000", "DTEND;TZID=Asia/Tokyo:20270104T091500", "RRULE:FREQ=DAILY"))
		server.put(calendar + "b.ics", vevent("SUMMARY:計算できない", "DTSTART;TZID=Asia/Tokyo:20260104T090000", "RRULE:FREQ=MINUTELY").replacing("UID:e", with: "UID:b"))
		server.put(calendar + "t.ics", ics("t", "SUMMARY:タスク"))
		let device = try await Device(server)
		_ = try await AccountSync(store: device.store, transport: FakeTransport(server: server), home: home).sync()
		#expect(try await device.store.rows(in: calendar).map(\.title) == ["タスク"])

		let library = EventLibrary(store: device.store)
		func titles(hidden: Set<String> = []) async throws -> [[String]] {
			try await library.agenda(from: date("20270103"), count: 3, hidden: hidden, device: tokyo).days.sorted { $0.key < $1.key }.map { $0.value.timed.map(\.occurrence.title) }
		}
		#expect(try await titles() == [[], ["朝会"], ["朝会"]])
		#expect(try await library.agenda(from: date("20270103"), count: 1, device: tokyo).notices.map(\.title) == ["計算できない"])
		#expect(try await titles(hidden: [calendar]) == [[], [], []])

		// 読み取った結果の使い回しが、変更を隠さない。
		server.put(calendar + "a.ics", vevent("SUMMARY:夕会", "DTSTART;TZID=Asia/Tokyo:20270104T170000"))
		_ = try await AccountSync(store: device.store, transport: FakeTransport(server: server), home: home).sync()
		#expect(try await titles() == [[], ["夕会"], []])
	}

	@MainActor @Test func 日を選ぶとすぐ変わり離れた日の予定も読む() async throws {
		let store = try TaskStore(path: ":memory:")
		try await store.replaceLists([TaskList(href: calendar, name: "c", holdsTasks: false, holdsEvents: true)])
		let text = vevent("SUMMARY:毎週", "DTSTART;TZID=Asia/Tokyo:20270104T090000", "RRULE:FREQ=WEEKLY")
		try await store.apply([.changed(href: calendar + "a.ics", ServerCopy(text: text, etag: "1"))], token: "1", present: nil, to: calendar)
		let model = CalendarModel(store: store, hidden: [], now: date("20270104T120000"), device: tokyo, firstWeekday: 1)
		await model.load()
		#expect(model.agenda.days[model.selected]?.timed.count == 1)
		model.select(date("20270607T150000"))
		#expect(model.selected == date("20270607"))
		for _ in 0 ..< 200 where model.agenda.days[model.selected] == nil { try await Task.sleep(for: .milliseconds(10)) }
		#expect(model.agenda.days[model.selected]?.timed.count == 1)

		// 月の画面は、選んだ日と別に送れる。
		func titles(_ week: String) -> [String]? { model.bars[date(week)]?.bars.map(\.occurrence.title) }
		await model.loadMonths()
		#expect(titles("20270103") == ["毎週"])
		for month in ["20270901", "20280301", "20290601"] { model.show(month: date(month)) }
		for _ in 0 ..< 200 where titles("20290603") == nil { try await Task.sleep(for: .milliseconds(10)) }
		#expect(titles("20290603") == ["毎週"])
		// 読んでいる途中なら、終わりを待たずに戻る。読み直した結果はその後に入る。
		await model.setHidden([calendar])
		for _ in 0 ..< 200 where titles("20290603") != [] { try await Task.sleep(for: .milliseconds(10)) }
		#expect(titles("20290603") == [])
	}

	@Test(arguments: [1, 2]) func 古い版の保存先を内容を残したまま開く(_ version: Int) async throws {
		let path = FileManager.default.temporaryDirectory.appending(path: "caldavsync-\(UUID().uuidString).sqlite").path
		defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
		do {
			let store = try TaskStore(path: path)
			try await store.addList(list)
			try await store.create(title: "残る", in: list, now: now)
		}
		do {
			let old = try Database(path: path)
			try old.execute("ALTER TABLE items DROP COLUMN moved_to; PRAGMA user_version = \(version);")
			if version < 2 { try old.execute("ALTER TABLE lists DROP COLUMN tasks; ALTER TABLE lists DROP COLUMN events;") }
		}
		let store = try TaskStore(path: path)
		#expect(try await store.rows(in: list).map(\.title) == ["残る"])
		#expect(try await store.lists().map { [$0.holdsTasks, $0.holdsEvents] } == [[true, false]])
	}
}
