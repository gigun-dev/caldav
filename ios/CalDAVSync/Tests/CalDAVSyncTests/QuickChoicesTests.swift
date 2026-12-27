import Foundation
import Testing
@testable import CalDAVSync

@Suite struct QuickChoicesTests {
	/// 純正の関数(`TTRReminderEditor`)を、同じ日時で呼んだ答え。
	@Test(arguments: [
		("20261221T150000", "今週末", "20261226", "20261228"), ("20261224T150000", "今週末", "20261226", "20261228"),
		("20261225T000000", "来週末", "20270102", "20261228"), ("20261225T230000", "来週末", "20270102", "20261228"),
		("20261226T150000", "来週末", "20270102", "20261228"), ("20261227T000000", "来週末", "20270102", "20261228"),
		("20261227T230000", "来週末", "20270102", "20261228"), ("20261228T150000", "今週末", "20270102", "20270104"),
	]) func `金曜から日曜の週末は次の週のもので、来週は週末が明けた日`(now: String, name: String, weekend: String, nextWeek: String) {
		let choices = DueDay.choices(now: date(now), device: tokyo)
		#expect(choices.map(\.title) == ["今日", "明日", name, "来週"])
		#expect(choices[2].date == date(weekend) && choices[3].date == date(nextWeek))
	}

	@Test func `日付を替えても時刻と時間帯は残り、時刻を替えても日付は残る`() {
		let newYork = TimeZone(identifier: "America/New_York")!
		var details = TaskDocument(ics("a", "SUMMARY:A")).details(device: tokyo)
		details.setTime(.night)
		#expect(details.due == nil)
		let days = DueDay.choices(now: date("20261227T150000"), device: tokyo)
		details.setDay(days[1], device: tokyo)
		#expect(details.due == Due(day: date("20261228"), device: tokyo))
		details.setTime(.night)
		#expect(details.due == Due(date: date("20261228T190000"), hasTime: true, timeZone: tokyo))
		details.due = Due(date: date("20261228T230000", newYork), hasTime: true, timeZone: newYork)
		#expect(days.map { $0.matches(details.due!, device: tokyo) } == [false, true, false, true])
		details.setDay(days[0], device: tokyo)
		#expect(details.due == Due(date: date("20261227T230000", newYork), hasTime: true, timeZone: newYork))
		details.setTime(.morning)
		#expect(details.due == Due(date: date("20261227T050000", newYork), hasTime: true, timeZone: newYork) && DueTime.morning.matches(details.due!))
	}
}
