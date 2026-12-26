import Foundation
import Testing
@testable import CalDAVSync

private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
private let calendar = "/dav/calendars/u/calendar/"
private func at(_ text: String, _ zone: TimeZone = tokyo) -> Date { Calendar.gregorian(zone).date(iCalendar: text)! }
private func alarm(_ trigger: String, _ more: String...) -> [String] { ["BEGIN:VALARM", "ACTION:DISPLAY", trigger] + more + ["END:VALARM"] }
private func event(_ uid: String, _ lines: [String]...) -> String { ics(uid, ["SUMMARY:\(uid)"] + lines.joined()).replacing("VTODO", with: "VEVENT") }

/// 2026-12-28 8:00(日本時間)に決めた通知。
private func plan(tasks: [String] = [], events: [String] = [], options: AlertOptions = .init(), limit: Int = 64, placeLimit: Int = 20, now: Date = at("20261228T080000")) async throws -> AlertPlan {
	let store = try TaskStore(path: ":memory:")
	try await store.replaceLists([TaskList(href: list, name: "T"), TaskList(href: calendar, name: "C", holdsTasks: false, holdsEvents: true)])
	for (home, texts) in [(list, tasks), (calendar, events)] {
		try await store.apply(texts.map { .changed(href: home + TaskDocument($0).uid + ".ics", ServerCopy(text: $0, etag: "1")) }, token: "1", present: nil, to: home)
	}
	return try await AlertPlanner(store: store).plan(now: now, options: options, device: tokyo, limit: limit, placeLimit: placeLimit)
}
private func dates(_ plan: AlertPlan) -> [Date] { plan.alerts.compactMap(\.date) }

@Suite struct AlertPlanTests {
	private let timed = ["SUMMARY:A", "DTSTART;TZID=Asia/Tokyo:20261228T170000", "DUE;TZID=Asia/Tokyo:20261228T170000"]

	@Test func `リマインダーは期日の時刻に鳴り、メモも出す`() async throws {
		let found = try await plan(tasks: [ics("a", timed + ["DESCRIPTION:memo"] + alarm("TRIGGER;VALUE=DATE-TIME:20261228T080000Z"))])
		let alert = try #require(found.alerts.first)
		#expect(found.alerts.count == 1 && alert.date == at("20261228T170000") && alert.title == "A" && alert.body == "memo" && alert.kind == .task && alert.list == list)
		#expect(alert.start == at("20261228T170000"))
	}

	@Test func `前もって鳴る通知には、期日を出す`() async throws {
		let found = try await plan(tasks: [ics("a", timed + alarm("TRIGGER:-PT15M"))])
		#expect(dates(found) == [at("20261228T164500")] && found.alerts.first?.body == "今日 17:00")
	}

	@Test func `日付だけのリマインダーは、設定した時刻に鳴る`() async throws {
		let text = ics("a", "SUMMARY:A", "DTSTART;VALUE=DATE:20261228", "DUE;VALUE=DATE:20261228")
		#expect(try await dates(plan(tasks: [text])) == [at("20261228T090000")])
		#expect(try await dates(plan(tasks: [text], options: .init(allDayMinutes: 20 * 60 + 30))) == [at("20261228T203000")])
		#expect(try await dates(plan(tasks: [text], options: .init(allDayMinutes: nil))).isEmpty)
		#expect(try await dates(plan(tasks: [text], now: at("20261228T093000"))).isEmpty)
	}

	@Test func `終わったもの、過ぎたもの、止めたもの、位置の分からない場所の通知は鳴らさない`() async throws {
		let trigger = "TRIGGER;VALUE=DATE-TIME:20261228T080000Z"
		let silent = [
			ics("done", timed + ["STATUS:COMPLETED"] + alarm(trigger)),
			ics("cancelled", timed + ["STATUS:CANCELLED"] + alarm(trigger)),
			ics("past", timed + alarm("TRIGGER;VALUE=DATE-TIME:20261227T080000Z")),
			ics("stopped", timed + alarm(trigger, "ACKNOWLEDGED:20261228T080001Z")),
			ics("place", timed + alarm(trigger, "X-APPLE-PROXIMITY:ARRIVE")),
			ics("none", timed + alarm(trigger).map { $0 == "ACTION:DISPLAY" ? "ACTION:NONE" : $0 }),
			ics("mail", timed + alarm(trigger).map { $0 == "ACTION:DISPLAY" ? "ACTION:EMAIL" : $0 }),
		]
		let found = try await plan(tasks: silent)
		#expect(found.alerts.isEmpty)
		#expect(Set(found.openTasks.keys) == Set(["past", "stopped", "place", "none", "mail"].map { list + $0 + ".ics" }))
	}

	private func place(_ event: String, _ latitude: Double = 35.5) -> [String] {
		alarm("TRIGGER;VALUE=DATE-TIME:19760401T005545Z", "X-APPLE-PROXIMITY:\(event)", "X-APPLE-STRUCTURED-LOCATION;VALUE=URI;X-APPLE-RADIUS=150;X-TITLE=駅:geo:\(latitude),139.5")
	}

	@Test func `場所の通知は、着いたときか離れたときに、期日の通知とは別に鳴る`() async throws {
		let station = Place(title: "駅", latitude: 35.5, longitude: 139.5, radius: 150)
		let found = try await plan(tasks: [ics("a", timed + ["DESCRIPTION:memo"] + alarm("TRIGGER:PT0S") + place("ARRIVE")), ics("b", ["SUMMARY:B"] + place("DEPART"))])
		#expect(Set(found.alerts.map(\.trigger)) == [.arrive(station), .leave(station), .time(at("20261228T170000"))])
		#expect(Set(found.alerts.map(\.body)) == ["到着: 駅\nmemo", "出発: 駅", "memo"])
		#expect(try await plan(tasks: [ics("a", place("ARRIVE"))], options: .init(tasks: false)).alerts.isEmpty)
		#expect(try await plan(tasks: [ics("a", ["STATUS:COMPLETED"] + place("ARRIVE")), ics("c", place("ARRIVE").map { $0.replacing("DISPLAY", with: "NONE") })]).alerts.isEmpty)
		#expect(try await plan(tasks: [ics("a", place("ARRIVE") + place("ARRIVE") + place("DEPART"))]).alerts.count == 2)
	}

	@Test func `見張れる場所の数を超えたら期日の近いものを選び、時刻の通知の数を減らす`() async throws {
		let daily = event("d", ["DTSTART;TZID=Asia/Tokyo:20260101T100000", "RRULE:FREQ=DAILY"], alarm("TRIGGER:PT0S"))
		let undated = (0..<20).map { ics("u\($0)", ["SUMMARY:U"] + place("ARRIVE", Double($0))) }
		let found = try await plan(tasks: undated + [ics("soon", timed + place("ARRIVE"))], events: [daily])
		#expect(found.alerts.count == 64 && dates(found).count == 44)
		#expect(found.alerts.contains { $0.href == list + "soon.ics" })
		// 許可がないときは、鳴らない場所に枠を使わない。
		let denied = try await plan(tasks: undated, events: [daily], placeLimit: 0)
		#expect(dates(denied).count == 64 && denied.hasPlaces)
	}

	@Test(arguments: [("20261227", PlannedAlert.Level.urgent), ("20261228", .urgent), ("20261229", .quiet), ("20261230", nil)]) func `場所の通知は、期日がまだ先なら鳴らさない`(day: String, level: PlannedAlert.Level?) async throws {
		for due in ["DUE;VALUE=DATE:\(day)", "DUE;TZID=Asia/Tokyo:\(day)T235900"] {
			let found = try await plan(tasks: [ics("a", ["SUMMARY:A", due] + place("ARRIVE"))], options: .init(allDayMinutes: nil))
			#expect(found.alerts.map(\.level) == (level.map { [$0] } ?? []))
			// 当日になれば鳴らすので、位置情報の許可は先に尋ねておく。
			#expect(found.hasPlaces)
		}
	}

	@Test func `車の通知は、予約せずに別に渡す`() async throws {
		let found = try await plan(tasks: [ics("a", ["SUMMARY:A", "DESCRIPTION:memo"] + place("CONNECT")), ics("b", ["SUMMARY:B"] + place("DISCONNECT")), ics("c", ["STATUS:COMPLETED"] + place("CONNECT"))])
		#expect(found.alerts.isEmpty && !found.hasPlaces)
		#expect(Set(found.carAlerts.map { [$0.title, $0.body] }) == [["A", "車に乗りました\nmemo"], ["B", "車から降りました"]])
		#expect(try await plan(tasks: [ics("a", place("CONNECT"))], options: .init(tasks: false)).carAlerts.isEmpty)
	}

	@Test func `即時通知にするのは、時刻と場所のリマインダー`() async throws {
		let allDay = ics("d", "SUMMARY:D", "DUE;VALUE=DATE:20261228"), meeting = event("e", ["DTSTART;TZID=Asia/Tokyo:20261228T100000"], alarm("TRIGGER:PT0S"))
		let found = try await plan(tasks: [ics("a", timed + alarm("TRIGGER:PT0S")), ics("b", place("ARRIVE")), allDay], events: [meeting])
		#expect(Set(found.alerts.filter { $0.level == .urgent }.map(\.href)) == [list + "a.ics", list + "b.ics"])
		#expect(found.alerts.count == 4)
		// 9:00 に付けた通知が、日付だけのリマインダーの 9:00 と重なっても、即時通知のまま。
		let same = ics("s", ["DUE;VALUE=DATE:20261228"] + alarm("TRIGGER;VALUE=DATE-TIME:20261228T000000Z"))
		#expect(try await plan(tasks: [same]).alerts.map(\.level) == [.urgent])
		#expect(try await plan(tasks: [ics("c", place("CONNECT"))]).carAlerts.map(\.level) == [.urgent])
	}

	@Test func `場所の数が多ければ、音なしのものから外す`() async throws {
		let tasks = [ics("tomorrow", ["DUE;VALUE=DATE:20261229"] + place("ARRIVE")), ics("none", place("ARRIVE"))]
		#expect(try await plan(tasks: tasks, options: .init(allDayMinutes: nil), placeLimit: 1).alerts.map(\.href) == [list + "none.ics"])
	}

	@Test func `場所や範囲を変えると、予約を入れ替える`() async throws {
		func id(_ lines: [String]) async throws -> String? { try await plan(tasks: [ics("a", lines)]).alerts.first?.id }
		let first = try await id(place("ARRIVE"))
		#expect(try await id(place("ARRIVE")) == first)
		for other in [place("DEPART"), place("ARRIVE", 36), place("ARRIVE").map { $0.replacing("=150", with: "=200") }] { #expect(try await id(other) != first) }
	}

	@Test func `設定で、リマインダーとカレンダーを別々に止められる`() async throws {
		let task = ics("a", timed + alarm("TRIGGER:PT0S")), meeting = event("b", ["DTSTART;TZID=Asia/Tokyo:20261228T100000"], alarm("TRIGGER:PT0S"))
		#expect(try await plan(tasks: [task], events: [meeting]).alerts.map(\.kind) == [.event, .task])
		#expect(try await plan(tasks: [task], events: [meeting], options: .init(tasks: false)).alerts.map(\.kind) == [.event])
		#expect(try await plan(tasks: [task], events: [meeting], options: .init(events: false)).alerts.map(\.kind) == [.task])
	}

	@Test func `予定は、始まりか終わりからの長さで鳴り、始まりと場所を出す`() async throws {
		let times = ["DTSTART;TZID=Asia/Tokyo:20261229T100000", "DTEND;TZID=Asia/Tokyo:20261229T120000", "LOCATION:Room"]
		let found = try await plan(events: [event("a", times, alarm("TRIGGER:-P1D"), alarm("TRIGGER;RELATED=END:-PT10M"), alarm("TRIGGER:-PT10M"), alarm("TRIGGER:-PT10M"))])
		#expect(dates(found) == [at("20261228T100000"), at("20261229T095000"), at("20261229T115000")])
		#expect(found.alerts.map(\.body) == ["明日 10:00\nRoom", "今日 10:00\nRoom", "今日 10:00\nRoom"])
	}

	@Test func `終日の予定は、端末の時間帯で数える`() async throws {
		let found = try await plan(events: [event("a", ["DTSTART;VALUE=DATE:20261229"], alarm("TRIGGER:-PT15H"), alarm("TRIGGER:PT9H"))])
		#expect(dates(found) == [at("20261228T090000"), at("20261229T090000")] && found.alerts.map(\.body) == ["明日", "今日"])
	}

	@Test func `繰り返しの予定は回ごとに鳴り、変えた回はその内容に従う`() async throws {
		let start = "DTSTART;TZID=Asia/Tokyo:20261228T100000"
		let series = event("a", [start, "RRULE:FREQ=DAILY;COUNT=5", "EXDATE;TZID=Asia/Tokyo:20261229T100000"], alarm("TRIGGER:-PT10M"))
		let moved = ["BEGIN:VEVENT", "UID:a", "SUMMARY:Moved", "RECURRENCE-ID;TZID=Asia/Tokyo:20261230T100000", "DTSTART;TZID=Asia/Tokyo:20261230T150000"] + alarm("TRIGGER:-PT5M") + ["END:VEVENT"]
		let cancelled = ["BEGIN:VEVENT", "UID:a", "RECURRENCE-ID;TZID=Asia/Tokyo:20261231T100000", start.replacing("1228", with: "1231"), "STATUS:CANCELLED"] + alarm("TRIGGER:-PT5M") + ["END:VEVENT"]
		let text = series.replacing("END:VCALENDAR", with: (moved + cancelled + ["END:VCALENDAR"]).joined(separator: "\r\n"))
		let found = try await plan(events: [text])
		#expect(dates(found) == [at("20261228T095000"), at("20261230T145500"), at("20270101T095000")])
		#expect(found.alerts.map(\.title) == ["a", "Moved", "a"])
	}

	@Test func `ずっと先の予定の、ずっと前の通知も見つける`() async throws {
		let far = event("far", ["DTSTART;TZID=Asia/Tokyo:20270301T100000", "RRULE:FREQ=YEARLY"], alarm("TRIGGER:-P60D"))
		#expect(try await dates(plan(events: [far])).first == at("20261231T100000"))
	}

	@Test func `日時で決めた通知は、繰り返しても 1 度だけ鳴る`() async throws {
		let text = event("a", ["DTSTART;TZID=Asia/Tokyo:20261228T100000", "RRULE:FREQ=DAILY"], alarm("TRIGGER;VALUE=DATE-TIME:20261228T003000Z"))
		#expect(try await dates(plan(events: [text])) == [at("20261228T093000")])
	}

	@Test func `日時で決めた通知は、除いていない次の回を指す`() async throws {
		let start = "DTSTART;TZID=Asia/Tokyo:20261228T100000", trigger = alarm("TRIGGER;VALUE=DATE-TIME:20261228T003000Z")
		let found = try await plan(events: [event("a", [start, "RRULE:FREQ=DAILY", "EXDATE;TZID=Asia/Tokyo:20261228T100000"], trigger)])
		#expect(found.alerts.map(\.start) == [at("20261229T100000")])
		#expect(try await plan(events: [event("a", [start, "RRULE:FREQ=DAILY;COUNT=1", "EXDATE;TZID=Asia/Tokyo:20261228T100000"], trigger)]).alerts.isEmpty)
		let late = alarm("TRIGGER;VALUE=DATE-TIME:20261228T013000Z")
		#expect(try await plan(events: [event("a", [start, "RRULE:FREQ=DAILY;COUNT=2", "EXDATE;TZID=Asia/Tokyo:20261229T100000"], late)]).alerts.isEmpty)
		// 1 回だけの予定は、始まった後に決めた通知も鳴る。
		#expect(try await dates(plan(events: [event("a", [start], late)])) == [at("20261228T103000")])
	}

	@Test func `期日の代わりに長さがあれば、終わりはそこから数える`() async throws {
		let found = try await plan(tasks: [ics("a", ["SUMMARY:A", "DTSTART;TZID=Asia/Tokyo:20261228T100000", "DURATION:PT2H"] + alarm("TRIGGER;RELATED=END:-PT10M"))])
		#expect(dates(found) == [at("20261228T115000")])
	}

	@Test func `同じ通知が重なっていても、先の通知を取りこぼさない`() async throws {
		let twice = event("a", ["DTSTART;TZID=Asia/Tokyo:20260101T100000", "RRULE:FREQ=DAILY"], alarm("TRIGGER:PT0S"), alarm("TRIGGER:PT0S"), alarm("TRIGGER:PT0S"))
		#expect(try await plan(events: [twice]).alerts.count == 64)
	}

	@Test func `予約できる数を超えたら、早いものから選ぶ`() async throws {
		let daily = event("a", ["DTSTART;TZID=Asia/Tokyo:20260101T100000", "RRULE:FREQ=DAILY"], alarm("TRIGGER:PT0S"))
		let task = ics("b", "SUMMARY:B", "DUE;VALUE=DATE:20261229")
		let found = try await plan(tasks: [task], events: [daily], limit: 3)
		#expect(dates(found) == [at("20261228T100000"), at("20261229T090000"), at("20261229T100000")])
		#expect(try await plan(events: [daily]).alerts.count == 64)
	}

	@Test func `通知からの完了は、知らせた回だけに効く`() async throws {
		let store = try TaskStore(path: ":memory:"), href = list + "a.ics"
		try await store.replaceLists([TaskList(href: list, name: "T")])
		try await store.restore(href, text: ics("a", timed + ["RRULE:FREQ=DAILY"]), in: list)
		func due() async throws -> String? { TaskDocument(try #require(try await store.item(href)?.current)).value("DUE") }
		let first = at("20261228T170000")
		try await store.complete(href, due: first, now: at("20261228T171000"), device: tokyo)
		#expect(try await due() == "20261229T170000")
		// 2 度押しや、ほかの端末で済ませた後。
		try await store.complete(href, due: first, now: at("20261228T171000"), device: tokyo)
		#expect(try await due() == "20261229T170000")
	}

	@Test(arguments: ["DUE", "DTSTART"]) func `日付だけの通知は、時間帯が変わっても同じ回を指す`(name: String) async throws {
		let kind = name == "DUE" ? list : calendar, text = name == "DUE" ? ics("a", "DUE;VALUE=DATE:20261229") : event("a", ["DTSTART;VALUE=DATE:20261229"], alarm("TRIGGER:PT9H"))
		let found = try #require(try await plan(tasks: name == "DUE" ? [text] : [], events: name == "DUE" ? [] : [text]).alerts.first)
		let newYork = TimeZone(identifier: "America/New_York")!, target = try #require(AlertTarget(found.info, device: newYork))
		#expect(target.start == at("20261229", newYork) && target.href == kind + "a.ics" && target.list == kind && AlertTarget(found.info, device: tokyo)?.start == found.start)
		let store = try TaskStore(path: ":memory:")
		try await store.replaceLists([TaskList(href: kind, name: "T", holdsEvents: true)])
		try await store.restore(target.href, text: text, in: kind)
		if name == "DUE" {
			try await store.complete(target.href, due: target.start, now: at("20261229T120000"), device: newYork)
			#expect(TaskDocument(try #require(try await store.item(target.href)?.current)).isCompleted)
		} else {
			let model = await CalendarModel(store: store, hidden: [], device: newYork)
			#expect(await model.open(target.href, startingAt: try #require(target.start)) != nil)
		}
	}

	@Test func `時刻のある通知は、時間帯が変わっても同じ瞬間を指す`() async throws {
		let found = try #require(try await plan(tasks: [ics("a", timed + alarm("TRIGGER:PT0S"))]).alerts.first)
		#expect(AlertTarget(found.info, device: .gmt)?.start == at("20261228T170000"))
	}

	@Test func `書けないリストのリマインダーは、鳴らすが、通知から完了にしない`() async throws {
		let store = try TaskStore(path: ":memory:"), href = list + "a.ics", text = ics("a", timed + ["RRULE:FREQ=DAILY"] + alarm("TRIGGER:PT0S"))
		try await store.replaceLists([TaskList(href: list, name: "T")])
		try await store.restore(href, text: text, in: list)
		let planner = AlertPlanner(store: store), now = at("20261228T080000")
		let before = try #require(try await planner.plan(now: now, device: tokyo).alerts.first)
		#expect(before.canComplete)
		try await store.replaceLists([TaskList(href: list, name: "T", isWritable: false)])
		let after = try #require(try await planner.plan(now: now, device: tokyo).alerts.first)
		// 予約済みのものも入れ替わるように、識別子も変わる。
		#expect(!after.canComplete && after.id != before.id)
		try await store.complete(href, due: after.start, now: at("20261228T171000"), device: tokyo)
		#expect(try await store.item(href)?.current == text)
	}

	@Test func `取りやめたリマインダーは、通知から完了にしない`() async throws {
		let store = try TaskStore(path: ":memory:"), href = list + "a.ics"
		try await store.replaceLists([TaskList(href: list, name: "T")])
		let text = ics("a", timed + ["STATUS:CANCELLED", "RRULE:FREQ=DAILY"])
		try await store.restore(href, text: text, in: list)
		try await store.complete(href, due: at("20261228T170000"), now: at("20261228T171000"), device: tokyo)
		#expect(try await store.item(href)?.current == text)
	}

	@Test func `通知から、その回の詳細を開く`() async throws {
		let store = try TaskStore(path: ":memory:"), href = calendar + "a.ics"
		try await store.replaceLists([TaskList(href: calendar, name: "C", holdsTasks: false, holdsEvents: true)])
		try await store.restore(href, text: event("a", ["DTSTART;TZID=Asia/Tokyo:20261228T100000", "RRULE:FREQ=DAILY"]), in: calendar)
		let model = await CalendarModel(store: store, hidden: [], device: tokyo)
		let draft = try #require(await model.open(href, startingAt: at("20270105T100000")))
		#expect(draft.occurrence?.start == at("20270105T100000"))
		#expect(await model.selected == at("20270105"))
		#expect(await model.open(href, startingAt: at("20270105T110000")) == nil)
	}
}
