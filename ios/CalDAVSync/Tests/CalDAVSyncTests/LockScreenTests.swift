import Foundation
import Testing
@testable import CalDAVSync

/// 期待する値は、純正(iOS 27.3)に同じものを入れて見えたもの。今は 12 月 27 日の 12 時 30 分。
@Suite struct LockScreenTests {
	private static let now = date("20261227T123000")

	/// 「題名 今からの分 長さの分」。長さがなければ、その日数だけ先の終日。
	private static func event(_ text: String) -> EventOccurrence {
		let parts = text.split(separator: " ").map(String.init), number = Double(parts[1])!
		let isAllDay = parts.count == 2, start = isAllDay ? date("20261227").addingTimeInterval(number * 86400) : now.addingTimeInterval(number * 60)
		return EventOccurrence(id: parts[0], key: .distantPast, href: parts[0], list: "l", title: parts[0], location: "",
			start: start, end: start.addingTimeInterval(isAllDay ? 86400 : Double(parts[2])! * 60), isAllDay: isAllDay, isRecurring: false)
	}

	private static func next(_ events: [String], at now: Date = now) -> String {
		switch NextEvent(events.map(event), now: now, device: tokyo) {
		case .events(let events): events.map(\.title).joined(separator: "・")
		case .nothing(let isOver): isOver ? "以後予定なし" : "今日の予定なし"
		}
	}

	@Test(arguments: [
		(["昼食 60 60", "会議 150 60", "終日 0"], "昼食"),
		(["始まって3分 -3 60", "夕方 240 60"], "夕方"),
		(["昨日から -900 1200", "夕方 240 60"], "夕方"),
		(["12分前 -12 60"], "12分前"),
		(["16分前 -16 60"], "以後予定なし"),
		(["3分前 -3 60", "8分前 -8 60"], "8分前"),
		(["昨日から -900 1200", "20分前 -20 60"], "昨日から"),
		(["昨日から -900 1200", "3分前 -3 60"], "3分前"),
		(["朝 -180 60"], "以後予定なし"),
		(["すぐ終わった -5 3"], "以後予定なし"),
		(["終日 0"], "今日の予定なし"),
		(["明日 1440 60"], "今日の予定なし"),
		([], "今日の予定なし"),
		(["A 150 60", "B 150 30", "C 180 60"], "A・B"),
	])
	func `次の予定に、純正と同じものを選ぶ`(events: [String], expected: String) {
		#expect(Self.next(events) == expected)
	}

	@Test func `見せるものが変わる時刻ごとに描けば、いつ見ても正しい`() {
		let events = ["昨日から -900 1000", "朝 -30 40", "A 60 60", "B 150 5", "C 150 60", "D 1440 60"]
		let found = events.map(Self.event), end = Self.now.addingTimeInterval(2 * 86400)
		let drawn = [Self.now] + NextEvent.changes(found, from: Self.now, until: end, device: tokyo)
		for minute in 0 ..< 2 * 1440 {
			let time = Self.now.addingTimeInterval(Double(minute) * 60)
			#expect(Self.next(events, at: drawn.last { $0 <= time }!) == Self.next(events, at: time), "\(minute)分後")
		}
	}

	@Test(arguments: [(630, 120, false), (630, 600, false), (630, 720, false), (630, 900, true), (-930, 1200, true), (-750, 1440, false), (0, 0, false)])
	func `日をまたいで12時間を超えるときだけ、日付で出す`(start: Int, length: Int, expected: Bool) {
		#expect(Self.event("A \(start) \(length)").isShownAsDates(device: tokyo) == expected)
	}

	/// 「題名 今からの分」か、「題名 日数日」。
	private static func deadline(_ text: String) -> WidgetContent.Deadline {
		let parts = text.split(separator: " ").map(String.init), hasTime = !parts[1].hasSuffix("日")
		let date = hasTime ? now.addingTimeInterval(Double(parts[1])! * 60) : date("20261227").addingTimeInterval(Double(parts[1].dropLast())! * 86400)
		return WidgetContent.Deadline(list: "l", title: parts[0], date: date, hasTime: hasTime)
	}

	private static func due(_ deadlines: [String], at now: Date = now) -> String {
		switch DueToday(deadlines.map(deadline), now: now, device: tokyo) {
		case .reminder(let next): next.title
		case .overdue(let all): "期限超過: \(all.count)件"
		case .nothing: "なし"
		}
	}

	@Test(arguments: [
		(["時刻 60", "日付 0日"], "日付"),
		(["遅い 240", "早い 60"], "早い"),
		(["昨日 -1日", "過ぎた -60", "夕方 240"], "夕方"),
		(["昨日 -1日", "過ぎた -60"], "期限超過: 2件"),
		(["明日 1日", "明日の朝 1200"], "なし"),
		([], "なし"),
	])
	func `今日が期限のものを、純正と同じ順に選ぶ`(deadlines: [String], expected: String) {
		#expect(Self.due(deadlines) == expected)
	}

	@Test func `期日が来るか日付が変わるごとに描けば、いつ見ても正しい`() {
		let deadlines = ["昨日 -1日", "今日 0日", "早い 60", "遅い 240", "明日 1日", "明日の朝 1200"]
		let drawn = [Self.now] + DueToday.changes(deadlines.map(Self.deadline), from: Self.now, until: Self.now.addingTimeInterval(2 * 86400), device: tokyo)
		for minute in 0 ..< 2 * 1440 {
			let time = Self.now.addingTimeInterval(Double(minute) * 60)
			#expect(Self.due(deadlines, at: drawn.last { $0 <= time }!) == Self.due(deadlines, at: time), "\(minute)分後")
		}
		#expect(Self.due(["早い 60"], at: Self.now.addingTimeInterval(3600)) == "期限超過: 1件")
	}
}
