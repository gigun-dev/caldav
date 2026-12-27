import Foundation
import Testing
@testable import CalDAVSync

private let href = list + "e.ics"
private func times(_ start: String, _ end: String) -> [String] { ["DTSTART;TZID=Asia/Tokyo:\(start)", "DTEND;TZID=Asia/Tokyo:\(end)"] }
private func alarm(_ id: String, _ trigger: String) -> [String] { ["BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER\(trigger)", "UID:\(id)", "END:VALARM"] }
private func event(_ lines: [String]) -> String { ics("e", ["SUMMARY:会議"] + lines).replacing("VTODO", with: "VEVENT") }
/// 12 月 28 日 10:00 からの予定。15 分前に知らせる。
private let single = event(times("20261228T100000", "20261228T110000") + alarm("o", ":-PT15M"))
private let daily = event(times("20261228T100000", "20261228T110000") + ["RRULE:FREQ=DAILY"] + alarm("o", ":-PT15M"))

private func makeStore(_ text: String, isWritable: Bool = true) async throws -> TaskStore {
	let store = try TaskStore(path: ":memory:")
	try await store.replaceLists([TaskList(href: list, name: "C", isWritable: isWritable, holdsTasks: false, holdsEvents: true)])
	try await store.restore(href, text: text, in: list)
	return store
}
private func plan(_ store: TaskStore, at now: String, limit: Int = 3) async throws -> [PlannedAlert] { try await AlertPlanner(store: store).plan(now: date(now), device: tokyo, limit: limit).alerts }
/// `now` の後で最初に鳴る通知を、`pressed` に後にする。
private func snooze(_ store: TaskStore, after now: String, pressed: String) async throws {
	let rung = try #require(try await plan(store, at: now).first)
	try await store.snooze(try #require(AlertTarget(rung.info, device: tokyo)), .again, now: date(pressed), device: tokyo)
}
private func text(_ store: TaskStore) async throws -> String { try #require(try await store.item(href)?.current) }

@Suite struct EventSnoozeTests {
	/// 純正の EventKit に同じ場面を渡した答え。
	@Test(arguments: [
		("20261228T094500", "20261228T095400"), ("20261228T095500", "20261228T100000"), ("20261228T095030", "20261228T095930"),
		("20261228T100000", "20261228T100900"), ("20261228T100300", "20261228T101200"),
	]) func `9 分後に知らせ、始まりを過ぎるなら始まる時刻にする`(pressed: String, rings: String) async throws {
		let store = try await makeStore(single)
		try await snooze(store, after: "20261228T080000", pressed: pressed)
		let next = try await plan(store, at: pressed)
		#expect(next.map(\.date) == [date(rings)] && next[0].start == date("20261228T100000") && next[0].body == "今日 10:00" && next[0].snoozes == [.again])
		#expect(TaskDocument(try await text(store)).alarms.first { $0.alarmID == "o" }?.contains { $0.name == "ACKNOWLEDGED" } == true)
	}

	@Test func `もう一度後にすると、足した通知を入れ替える`() async throws {
		let store = try await makeStore(single)
		try await snooze(store, after: "20261228T080000", pressed: "20261228T100000")
		try await snooze(store, after: "20261228T100000", pressed: "20261228T100900")
		#expect(TaskDocument(try await text(store)).alarms.count == 2)
		#expect(try await plan(store, at: "20261228T100900").map(\.date) == [date("20261228T101800")])
	}

	@Test(arguments: [single, daily]) func `番号のない通知にも番号を付け、確認済みにする`(text original: String) async throws {
		let store = try await makeStore(original.replacing("UID:o\r\n", with: ""))
		try await snooze(store, after: "20261228T080000", pressed: "20261228T094500")
		let alarms = try #require(TaskDocument(try await text(store)).alarms(in: "VEVENT").last)
		#expect(alarms.count == 2 && alarms[0].contains { $0.name == "ACKNOWLEDGED" } && alarms[0].alarmID != nil && alarms[1].snoozedID == alarms[0].alarmID)
	}

	@Test func `終日の予定も後にできる`() async throws {
		let store = try await makeStore(event(["DTSTART;VALUE=DATE:20261228"] + alarm("o", ":PT9H")))
		try await snooze(store, after: "20261228T080000", pressed: "20261228T090000")
		let next = try await plan(store, at: "20261228T090000")
		#expect(next.map(\.date) == [date("20261228T090900")] && next[0].body == "今日")
	}

	@Test func `繰り返しの予定では、その回だけを別にし、ほかの回は変えない`() async throws {
		let store = try await makeStore(daily)
		try await snooze(store, after: "20261228T120000", pressed: "20261229T094500")
		let saved = try await text(store), alarms = TaskDocument(saved).alarms(in: "VEVENT")
		#expect(saved.contains("RECURRENCE-ID;TZID=Asia/Tokyo:20261229T100000") && saved.contains("RRULE:FREQ=DAILY"))
		#expect(alarms.map(\.count) == [1, 2] && !alarms[0][0].contains { $0.name == "ACKNOWLEDGED" })
		let next = try await plan(store, at: "20261229T094500")
		#expect(next.map(\.date) == [date("20261229T095400"), date("20261230T094500"), date("20261231T094500")] && next[0].start == date("20261229T100000"))
		// 別にした回を、もう一度後にする。
		try await snooze(store, after: "20261229T094500", pressed: "20261229T095400")
		#expect(TaskDocument(try await text(store)).alarms(in: "VEVENT").map(\.count) == [1, 2])
		#expect(try await plan(store, at: "20261229T095400").first?.date == date("20261229T100000"))
	}

	/// 9:00 と 9:30 に 1 度だけ鳴る。
	private let fixed = event(times("20261228T100000", "20261228T110000") + ["RRULE:FREQ=DAILY;COUNT=3"] + alarm("o", ";VALUE=DATE-TIME:20261229T000000Z") + alarm("p", ";VALUE=DATE-TIME:20261229T003000Z"))

	@Test func `日時で決めた通知を後にしても、もう 1 つは同じ回のものとして 1 度だけ鳴る`() async throws {
		let store = try await makeStore(fixed)
		try await snooze(store, after: "20261228T120000", pressed: "20261229T090000")
		let next = try await plan(store, at: "20261229T090000")
		#expect(next.map(\.date) == [date("20261229T090900"), date("20261229T093000")] && next.map(\.start) == [date("20261229T100000"), date("20261229T100000")])
		// 元の予定の方を止める。その回を消しても、次の回のものとして鳴り直さない。
		let alarms = TaskDocument(try await text(store)).alarms(in: "VEVENT")
		#expect(alarms.map(\.count) == [2, 1] && alarms[0].map { alarm in alarm.contains { $0.name == "ACKNOWLEDGED" } } == [true, false] && alarms[1][0].snoozedID == "o")
	}

	@Test func `日時で決めた通知をもう一度後にすると、元の予定の確認済みの時刻も進む`() async throws {
		let store = try await makeStore(fixed)
		try await snooze(store, after: "20261228T120000", pressed: "20261229T090000")
		try await snooze(store, after: "20261229T090000", pressed: "20261229T090900")
		let alarms = TaskDocument(try await text(store)).alarms(in: "VEVENT")
		#expect(alarms[0][0].contains { $0.logical == "ACKNOWLEDGED:20261229T000900Z" } && alarms[1].count == 1 && alarms[1][0].snoozedID == "o")
	}

	@Test(arguments: [true, false]) func `別のカレンダーへ移すか分けても、後にした約束は元の予定の通知を指す`(moves: Bool) async throws {
		let store = try await makeStore(fixed)
		try await snooze(store, after: "20261228T120000", pressed: "20261229T090000")
		let saved = try await text(store)
		// 最初の回からなら分けずに移し、2 回目からなら分ける。
		let day = moves ? "20261228T100000" : "20261229T100000"
		let occurrence = try #require(CalendarEvent(saved, device: tokyo)?.occurrences(in: DateInterval(start: date(day), duration: 1), href: href, list: list).first)
		var draft = try #require(EventDraft(occurrence, text: saved, device: tokyo))
		if moves { draft.details.calendar = "/other/" } else { draft.details.title = "B" }
		let created = try #require(draft.saving(.following, now: date("20261229T090100")).created.first)
		let alarms = TaskDocument(created.text).alarms(in: "VEVENT"), original = try #require(alarms[0][0].alarmID)
		#expect(original != "o" && alarms[1].first?.snoozedID == original)
	}

	@Test func `日時で決めた通知に番号がなくても、元の予定の通知を指す`() async throws {
		let store = try await makeStore(fixed.replacing("UID:o\r\n", with: ""))
		try await snooze(store, after: "20261228T120000", pressed: "20261229T090000")
		let alarms = TaskDocument(try await text(store)).alarms(in: "VEVENT")
		#expect(alarms[0][0].alarmID != nil && alarms[1][0].snoozedID == alarms[0][0].alarmID && alarms[0][0].contains { $0.name == "ACKNOWLEDGED" })
	}

	@Test func `1 回だけ変えても、日時で決めた通知は 1 度だけ鳴る`() async throws {
		let occurrence = try #require(CalendarEvent(fixed, device: tokyo)?.occurrences(in: DateInterval(start: date("20261229T100000"), duration: 1), href: href, list: list).first)
		var draft = try #require(EventDraft(occurrence, text: fixed, device: tokyo))
		draft.details.title = "B"
		let store = try await makeStore(fixed)
		try await store.apply(draft.saving(.this, now: date("20261228T120000")))
		let next = try await plan(store, at: "20261228T120000", limit: 9)
		#expect(next.map(\.date) == [date("20261229T090000"), date("20261229T093000")] && next.map(\.title) == ["B", "B"])
	}

	@Test func `その回がなくなっていたか書けないカレンダーなら、何もしない`() async throws {
		let rung = try #require(try await plan(makeStore(daily), at: "20261228T120000").first), target = try #require(AlertTarget(rung.info, device: tokyo))
		let gone = daily.replacing("RRULE:FREQ=DAILY", with: "RRULE:FREQ=DAILY\r\nEXDATE;TZID=Asia/Tokyo:20261229T100000")
		for (text, isWritable) in [(gone, true), (single, true), (single.replacing("SUMMARY:会議", with: "STATUS:CANCELLED"), true), (daily, false)] {
			let store = try await makeStore(text, isWritable: isWritable)
			try await store.snooze(target, .again, now: date("20261229T094500"), device: tokyo)
			#expect(try await store.item(href)?.current == text)
		}
		#expect(try await plan(makeStore(daily, isWritable: false), at: "20261228T120000").map(\.snoozes) == [[], [], []])
	}

	@Test func `同じ時刻の通知が 2 つあっても、鳴らすのは 1 度`() async throws {
		let store = try await makeStore(event(times("20261228T100000", "20261228T110000") + alarm("o", ":-PT15M") + alarm("p", ":-PT15M")))
		#expect(try await plan(store, at: "20261228T080000").count == 1)
		try await snooze(store, after: "20261228T080000", pressed: "20261228T094500")
		#expect(try await plan(store, at: "20261228T094500").map(\.date) == [date("20261228T095400")])
	}

	@Test func `始まりを変えるか通知を消すと、後にした約束も消える`() async throws {
		let store = try await makeStore(single)
		try await snooze(store, after: "20261228T080000", pressed: "20261228T094500")
		let saved = TaskDocument(try await text(store)), old = try #require(saved.eventDetails(calendar: list, device: tokyo))
		#expect(old.alerts.count == 1)
		var (titled, moved, silent) = (old, old, old)
		titled.title = "B"
		moved.setStart(date("20261230T100000"))
		silent.alerts = []
		for (new, count) in [(titled, 2), (moved, 1), (silent, 0)] {
			var copy = saved
			copy.apply(new, from: old, now: now)
			#expect(copy.alarms.count == count)
		}
	}

	@Test func `予定を写すと、後にした約束は写した側の通知を指す`() {
		var copy = TaskDocument(event(times("20261228T100000", "20261228T110000") + alarm("o", ":-PT15M")))
		copy.snooze(alarm: "o", until: date("20261228T095400"), now: now)
		copy.renewAlarmIDs()
		#expect(copy.alarms[0].alarmID != "o" && copy.alarms[1].snoozedID == copy.alarms[0].alarmID)
	}
}
