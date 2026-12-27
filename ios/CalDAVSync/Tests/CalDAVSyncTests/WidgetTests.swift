import Foundation
import Testing
@testable import CalDAVSync

@Suite struct WidgetTests {
	private let file = FileManager.default.temporaryDirectory.appending(path: "widget-\(UUID()).json")
	private var content: WidgetContent? { WidgetContent(contentsOf: file) }

	private func store(_ tasks: [String: String], in lists: [TaskList] = [TaskList(href: list, name: "買い物", color: "#FF0000")]) async throws -> TaskStore {
		let store = try TaskStore(path: ":memory:", widgetFile: file)
		try await store.replaceLists(lists)
		for (uid, text) in tasks { try await store.restore(list + uid + ".ics", text: text, in: list) }
		return store
	}

	@Test func `終わっていないものだけを、画面と同じ順に、入る分だけ書く`() async throws {
		defer { try? FileManager.default.removeItem(at: file) }
		var tasks = Dictionary(uniqueKeysWithValues: (10 ..< 25).map { ("\($0)", ics("\($0)", "SUMMARY:項目\($0)", "X-APPLE-SORT-ORDER:\($0)")) })
		tasks["done"] = ics("done", "SUMMARY:済み", "STATUS:COMPLETED", "X-APPLE-SORT-ORDER:1")
		tasks["cancelled"] = ics("cancelled", "SUMMARY:中止", "STATUS:CANCELLED", "X-APPLE-SORT-ORDER:2")
		let store = try await self.store(tasks)
		#expect(try await store.writeWidgetContent(nil))
		let found = try #require(content?.lists.first)
		#expect(found.name == "買い物" && found.color == "#FF0000" && found.isWritable && found.count == 15 && found.hasClosed)
		#expect(found.rows.map(\.title) == (10 ..< 22).map { "項目\($0)" })
	}

	@Test func `タスクを置けない場所は出さず、変わらなければ書き直さない`() async throws {
		defer { try? FileManager.default.removeItem(at: file) }
		let store = try await self.store(["a": ics("a", "SUMMARY:A")], in: [TaskList(href: list, name: "T"), TaskList(href: "/dav/calendars/u/cal/", name: "C", holdsTasks: false, holdsEvents: true)])
		#expect(try await store.writeWidgetContent(nil))
		#expect(content?.lists.map(\.href) == [list] && content?.lists.first?.hasClosed == false)
		#expect(try await store.writeWidgetContent(nil) == false)
		try await store.complete(list + "a.ics", now: now)
		#expect(try await store.writeWidgetContent(nil))
		#expect(content?.lists.first?.count == 0 && content?.lists.first?.rows == [] && content?.lists.first?.hasClosed == true)
	}

	@Test func `アカウントを消した後は、残った処理が呼んでも書かない`() async throws {
		let store = try await self.store(["a": ics("a", "SUMMARY:A")])
		_ = try await store.writeWidgetContent(nil)
		await store.removeWidgetContent()
		#expect(content == nil)
		#expect(try await store.writeWidgetContent(nil) == false)
		#expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
	}

	@Test(arguments: [["DUE;VALUE=DATE:20261229"], ["DUE;TZID=Asia/Tokyo:20261229T170000"], ["DTSTART;VALUE=DATE:20261229"]])
	func `繰り返しは、見せた回だけを済ませる`(schedule: [String]) async throws {
		defer { try? FileManager.default.removeItem(at: file) }
		let store = try await self.store(["a": ics("a", ["SUMMARY:A"] + schedule + ["RRULE:FREQ=DAILY"])]), href = list + "a.ics"
		_ = try await store.writeWidgetContent(nil)
		let shown = try #require(content?.lists.first?.rows.first)
		#expect(shown.href == href && shown.occurrence?.hasPrefix("20261229") == true)
		// 描き直しが間に合わず、同じ丸を 2 度押されることがある。
		for _ in 0 ..< 2 { try await store.complete(href, occurrence: shown.occurrence, now: now) }
		_ = try await store.writeWidgetContent(nil)
		#expect(content?.lists.first?.rows.first?.occurrence?.hasPrefix("20261230") == true)
	}

	@Test func `期日のないものも済ませられ、書けないリストでは何もしない`() async throws {
		defer { try? FileManager.default.removeItem(at: file) }
		let store = try await self.store(["a": ics("a", "SUMMARY:A")]), href = list + "a.ics"
		func isCompleted() async throws -> Bool { TaskDocument(try #require(try await store.item(href)?.current)).isCompleted }
		try await store.replaceLists([TaskList(href: list, name: "T", isWritable: false)])
		_ = try await store.writeWidgetContent(nil)
		#expect(content?.lists.first?.isWritable == false)
		try await store.complete(href, occurrence: nil, now: now)
		#expect(try await !isCompleted())
		try await store.replaceLists([TaskList(href: list, name: "T")])
		try await store.complete(href, occurrence: nil, now: now)
		#expect(try await isCompleted())
	}

	@Test func `今日から14日分の予定を、隠したカレンダーの分も書く`() async throws {
		defer { try? FileManager.default.removeItem(at: file) }
		let shown = "/dav/calendars/u/a/", hidden = "/dav/calendars/u/b/"
		let store = try await self.store([:], in: [TaskList(href: shown, name: "仕事", color: "#FF0000", holdsTasks: false, holdsEvents: true), TaskList(href: hidden, name: "家", holdsTasks: false, holdsEvents: true)])
		try await store.restore(shown + "1.ics", text: vevent("SUMMARY:毎日", "DTSTART;TZID=Asia/Tokyo:20261201T100000", "DTEND;TZID=Asia/Tokyo:20261201T110000", "RRULE:FREQ=DAILY"), in: shown)
		try await store.restore(hidden + "2.ics", text: vevent("SUMMARY:終日", "DTSTART;VALUE=DATE:20261228"), in: hidden)
		let library = EventLibrary(store: store), today = date("20261227T092500")
		let schedule = try await library.widgetSchedule(hidden: [hidden], now: today, device: tokyo)
		#expect(try await store.writeWidgetContent(schedule))
		let found = try #require(content?.schedule)
		#expect(found == schedule && found.calendars.map(\.isHidden) == [false, true] && found.end == date("20270110"))
		#expect(found.events(in: [shown], device: tokyo).count == 14)
		#expect(found.events(in: [hidden], device: tokyo).map(\.start) == [date("20261228")])
		// 同じ日のうちは、書き直さない。
		let later = try await library.widgetSchedule(hidden: [hidden], now: today.addingTimeInterval(3600), device: tokyo)
		#expect(try await store.writeWidgetContent(later) == false)
		// 時間帯が変わっても、終日の予定は同じ日付に出す。
		let paris = try #require(TimeZone(identifier: "Europe/Paris")), moved = try #require(found.events(in: [hidden], device: paris).first)
		#expect(Calendar.gregorian(paris).dateComponents([.month, .day, .hour], from: moved.start) == DateComponents(month: 12, day: 28, hour: 0))
	}

	@Test func `終わっていないリマインダーの期日を、予定と同じ日まで書く`() async throws {
		defer { try? FileManager.default.removeItem(at: file) }
		let store = try await self.store([
			"old": ics("old", "SUMMARY:先月", "DUE;VALUE=DATE:20261120"), "day": ics("day", "SUMMARY:日付", "DUE;VALUE=DATE:20261228"),
			"time": ics("time", "SUMMARY:時刻", "DUE;TZID=Asia/Tokyo:20261227T170000"), "none": ics("none", "SUMMARY:期日なし"),
			"far": ics("far", "SUMMARY:先", "DUE;VALUE=DATE:20270110"), "done": ics("done", "SUMMARY:済み", "STATUS:COMPLETED", "DUE;VALUE=DATE:20261227"),
		])
		let schedule = try await EventLibrary(store: store).widgetSchedule(hidden: [], now: date("20261227T092500"), device: tokyo)
		#expect(try await store.writeWidgetContent(schedule))
		let found = try #require(content?.deadlines(device: tokyo))
		#expect(found.end == date("20270110"))
		#expect(found.all.sorted { $0.date < $1.date } == [("先月", "20261120", false), ("時刻", "20261227T170000", true), ("日付", "20261228", false)]
			.map { WidgetContent.Deadline(list: list, title: $0, date: date($1), hasTime: $2) })
		// 時間帯が変わっても、日付だけの期日は同じ日付に、時刻のある期日は同じ瞬間に出す。
		let paris = try #require(TimeZone(identifier: "Europe/Paris")), moved = try #require(content?.deadlines(device: paris)).all
		#expect(Set(moved.map(\.date)) == [date("20261120", paris), date("20261228", paris), date("20261227T170000")])
	}

	@Test func `前の版が書いた内容も読める`() throws {
		defer { try? FileManager.default.removeItem(at: file) }
		try Data(#"{"lists":[],"schedule":{"calendars":[],"events":[],"timeZone":"Asia/Tokyo","end":0}}"#.utf8).write(to: file)
		#expect(content?.lists == [] && content?.schedule != nil && content?.deadlines() == nil)
	}
}
