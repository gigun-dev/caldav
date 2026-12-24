import Foundation
import Testing
@testable import CalDAVSync

@Suite struct TaskDocumentTests {
	@Test func `読んで書き戻しても 1 バイトも変わらない`() throws {
		let directory = Fixtures.directory.appending(path: "../../domain/ical/fixtures/real-ios").standardizedFileURL
		let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "ics" }
		#expect(files.count > 10)
		for file in files {
			let text = try String(contentsOf: file, encoding: .utf8)
			#expect(sameBytes(TaskDocument(text).text, text), "\(file.lastPathComponent)")
		}
	}

	@Test func `題名だけを変えても、通知や知らない項目は残る`() {
		var doc = TaskDocument(ics("a", "SUMMARY:A", "X-FUTURE;P=\"a:b\":1", "BEGIN:VALARM", "DESCRIPTION:通知の文", "END:VALARM"))
		doc.setTitle("B, C; \\ 1\n2", now: now)
		doc.setNotes("メモ", now: now)
		#expect(doc.title == "B, C; \\ 1\n2")
		#expect(doc.notes == "メモ")
		#expect(doc.text.contains("SUMMARY:B\\, C\\; \\\\ 1\\n2\r\n"))
		#expect(doc.text.contains("X-FUTURE;P=\"a:b\":1\r\n"))
		#expect(doc.text.contains("BEGIN:VALARM\r\nDESCRIPTION:通知の文\r\nEND:VALARM\r\n"))
	}

	@Test func `長い題名は 75 オクテット以内で折り、文字の途中では切らない`() {
		let title = String(repeating: "あ🎄", count: 60)
		let doc = TaskDocument.new(uid: "a", title: title, now: now)
		for line in doc.text.utf8.split(separator: UInt8(ascii: "\n")) { #expect(line.count <= 76) } // CR を含む
		#expect(TaskDocument(doc.text).title == title)
	}

	@Test func `完了と取り消しで、3 項目が付いて外れる`() throws {
		var doc = TaskDocument.new(uid: "a", title: "A", now: now)
		try doc.setCompleted(true, now: now)
		#expect(doc.properties(["STATUS", "PERCENT-COMPLETE", "COMPLETED"]).count == 3)
		try doc.setCompleted(false, now: now)
		#expect(doc.properties(["STATUS", "PERCENT-COMPLETE", "COMPLETED"]) == ["STATUS:NEEDS-ACTION"])
		#expect(doc.sortOrder == 819_765_685)
	}

	@Test(arguments: [
		["RRULE:FREQ=DAILY"],
		["DTSTART;VALUE=DATE:20270101", "RDATE;VALUE=DATE:20270105,20270109"],
		["END:VTODO", "BEGIN:VTODO", "UID:a", "RECURRENCE-ID:20270101T000000Z", "SUMMARY:1 回だけ"],
	])
	func `繰り返しは、残りの回を消さないよう完了を断る`(_ lines: [String]) {
		var doc = TaskDocument(ics("a", ["SUMMARY:A"] + lines))
		#expect(throws: TaskEditError.recurringCompletionUnsupported) { try doc.setCompleted(true, now: now) }
	}

	@Test func `見た目が同じ文字でも、表し方が違えば別の内容として扱う`() {
		let composed = "が", decomposed = "か\u{3099}"
		#expect(composed == decomposed)
		#expect(!sameBytes(composed, decomposed))
	}
}

@Suite struct MergeTests {
	@Test(arguments: try Fixtures.mergeCases())
	func `サーバーと共有する例のとおりに合わせる`(_ c: MergeCase) {
		let merged = merge(base: ics("m", c.base), local: c.local.map { ics("m", $0) }, remote: c.remote.map { ics("m", $0) })
		let lines = merged.text.map { text in
			text.split(separator: "\r\n").map(String.init).filter { !["BEGIN", "END", "VERSION", "PRODID", "UID", "DTSTAMP"].contains(TaskDocument.Line($0).name) }
		}
		#expect(lines?.sorted() == c.result?.sorted())
		let conflicts = merged.alternatives.map {
			switch $0 {
			case .field(let group, _): group
			case .deletion: "deleted"
			case .document: "document"
			}
		}
		#expect(conflicts.sorted() == c.conflicts.sorted())
	}

	@Test func `端末の日時を採るとき、その時間帯の定義も移す`() {
		let zone = "BEGIN:VTIMEZONE\r\nTZID:Asia/Tokyo\r\nBEGIN:STANDARD\r\nDTSTART:19700101T000000\r\nTZOFFSETFROM:+0900\r\nTZOFFSETTO:+0900\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n"
		let local = ics("a", "SUMMARY:A", "DUE;TZID=Asia/Tokyo:20270511T090000").replacing("BEGIN:VTODO", with: zone + "BEGIN:VTODO")
		let merged = merge(base: ics("a", "SUMMARY:A"), local: local, remote: ics("a", "SUMMARY:B"))
		#expect(merged.text?.contains(zone + "BEGIN:VTODO") == true)
		#expect(merged.text?.contains("SUMMARY:B") == true)
	}

	@Test func `複数の回がある資源は混ぜず、サーバーの全文を残す`() {
		func series(_ title: String) -> String {
			ics("a", "SUMMARY:\(title)", "RRULE:FREQ=DAILY", "END:VTODO", "BEGIN:VTODO", "UID:a", "RECURRENCE-ID:20270101T000000Z", "SUMMARY:1 回だけ")
		}
		let merged = merge(base: series("A"), local: series("B"), remote: series("C"))
		#expect(merged.text == series("B"))
		#expect(merged.alternatives == [.document(series("C"))])
	}
}
