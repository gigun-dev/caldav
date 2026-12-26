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
		#expect(try await store.writeWidgetContent())
		let found = try #require(content?.lists.first)
		#expect(found.name == "買い物" && found.color == "#FF0000" && found.isWritable && found.count == 15 && found.hasClosed)
		#expect(found.rows.map(\.title) == (10 ..< 22).map { "項目\($0)" })
	}

	@Test func `タスクを置けない場所は出さず、変わらなければ書き直さない`() async throws {
		defer { try? FileManager.default.removeItem(at: file) }
		let store = try await self.store(["a": ics("a", "SUMMARY:A")], in: [TaskList(href: list, name: "T"), TaskList(href: "/dav/calendars/u/cal/", name: "C", holdsTasks: false, holdsEvents: true)])
		#expect(try await store.writeWidgetContent())
		#expect(content?.lists.map(\.href) == [list] && content?.lists.first?.hasClosed == false)
		#expect(try await store.writeWidgetContent() == false)
		try await store.complete(list + "a.ics", now: now)
		#expect(try await store.writeWidgetContent())
		#expect(content?.lists.first?.count == 0 && content?.lists.first?.rows == [] && content?.lists.first?.hasClosed == true)
	}

	@Test func `アカウントを消した後は、残った処理が呼んでも書かない`() async throws {
		let store = try await self.store(["a": ics("a", "SUMMARY:A")])
		_ = try await store.writeWidgetContent()
		await store.removeWidgetContent()
		#expect(content == nil)
		#expect(try await store.writeWidgetContent() == false)
		#expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
	}

	@Test(arguments: [["DUE;VALUE=DATE:20261229"], ["DUE;TZID=Asia/Tokyo:20261229T170000"], ["DTSTART;VALUE=DATE:20261229"]])
	func `繰り返しは、見せた回だけを済ませる`(schedule: [String]) async throws {
		defer { try? FileManager.default.removeItem(at: file) }
		let store = try await self.store(["a": ics("a", ["SUMMARY:A"] + schedule + ["RRULE:FREQ=DAILY"])]), href = list + "a.ics"
		_ = try await store.writeWidgetContent()
		let shown = try #require(content?.lists.first?.rows.first)
		#expect(shown.href == href && shown.occurrence?.hasPrefix("20261229") == true)
		// 描き直しが間に合わず、同じ丸を 2 度押されることがある。
		for _ in 0 ..< 2 { try await store.complete(href, occurrence: shown.occurrence, now: now) }
		_ = try await store.writeWidgetContent()
		#expect(content?.lists.first?.rows.first?.occurrence?.hasPrefix("20261230") == true)
	}

	@Test func `期日のないものも済ませられ、書けないリストでは何もしない`() async throws {
		defer { try? FileManager.default.removeItem(at: file) }
		let store = try await self.store(["a": ics("a", "SUMMARY:A")]), href = list + "a.ics"
		func isCompleted() async throws -> Bool { TaskDocument(try #require(try await store.item(href)?.current)).isCompleted }
		try await store.replaceLists([TaskList(href: list, name: "T", isWritable: false)])
		_ = try await store.writeWidgetContent()
		#expect(content?.lists.first?.isWritable == false)
		try await store.complete(href, occurrence: nil, now: now)
		#expect(try await !isCompleted())
		try await store.replaceLists([TaskList(href: list, name: "T")])
		try await store.complete(href, occurrence: nil, now: now)
		#expect(try await isCompleted())
	}
}
