import Foundation

/// 編集中の行のボタンで選べる日付。純正の `TTRReminderEditor` に合わせる(docs/modeling/16)。
public struct DueDay: Equatable, Sendable, Identifiable {
	public var id: String { title }
	public let title: String
	/// その日の 0 時(端末の時間帯)。
	public let date: Date

	/// 金曜から日曜の「週末」は、次の週のもの。「来週」は、今か次の週末が明けた日。
	public static func choices(now: Date, device: TimeZone = .current) -> [DueDay] {
		let calendar = Calendar.gregorian(device), today = calendar.startOfDay(for: now)
		guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
			let next = calendar.nextWeekend(startingAfter: now), let following = calendar.nextWeekend(startingAfter: next.end)
		else { return [DueDay(title: "今日", date: today)] }
		let current = calendar.dateIntervalOfWeekend(containing: now)
		let isNear = current == nil && !calendar.isDateInWeekend(tomorrow)
		return [
			DueDay(title: "今日", date: today), DueDay(title: "明日", date: tomorrow),
			DueDay(title: isNear ? "今週末" : "来週末", date: current == nil && !isNear ? following.start : next.start),
			DueDay(title: "来週", date: (current ?? next).end),
		]
	}

	/// 何日か。絵に使う。
	public func number(device: TimeZone = .current) -> Int { Calendar.gregorian(device).component(.day, from: date) }

	public func matches(_ due: Due, device: TimeZone = .current) -> Bool {
		date == due.date.keepingClock(from: due.timeZone, to: device).startOfDay(device)
	}
}

/// 編集中の行のボタンで選べる時刻。純正が日本語のときに使う値。
public enum DueTime: Int, CaseIterable, Sendable {
	case morning = 5, noon = 12, afternoon = 13, evening = 16, night = 19

	public var title: String { "\(rawValue):00" }
	public var name: String {
		switch self {
		case .morning: "午前"
		case .noon: "正午"
		case .afternoon: "午後"
		case .evening: "夕方"
		case .night: "夜間"
		}
	}

	public func matches(_ due: Due) -> Bool {
		let time = Calendar.gregorian(due.timeZone).dateComponents([.hour, .minute], from: due.date)
		return due.hasTime && time.hour == rawValue && time.minute == 0
	}
}

extension RepeatRule.Preset {
	/// 編集中の行のボタンで選べるもの。詳細画面より少ない。
	public static let quick: [Self] = [.daily, .weekdays, .weekends, .weekly, .monthly, .yearly]
}

extension TaskDetails {
	/// 日だけを替える。決めてあった時刻と時間帯は残る。
	public mutating func setDay(_ day: DueDay, device: TimeZone = .current) {
		guard let old = due, old.hasTime else { return due = Due(day: day.date, device: device) }
		setClock(Calendar.gregorian(old.timeZone).dateComponents([.hour, .minute, .second], from: old.date), on: day.date, from: device, in: old.timeZone)
	}

	/// 時刻だけを替える。日付が決まっていなければ何もしない。
	public mutating func setTime(_ time: DueTime) {
		guard let due else { return }
		setClock(DateComponents(hour: time.rawValue), on: due.date, from: due.timeZone, in: due.timeZone)
	}

	private mutating func setClock(_ clock: DateComponents, on day: Date, from: TimeZone, in zone: TimeZone) {
		var parts = Calendar.gregorian(from).dateComponents([.year, .month, .day], from: day)
		(parts.hour, parts.minute, parts.second) = (clock.hour, clock.minute ?? 0, clock.second ?? 0)
		guard let date = Calendar.gregorian(zone).date(from: parts) else { return }
		due = Due(date: date, hasTime: true, timeZone: zone)
	}
}

private extension Date {
	func startOfDay(_ zone: TimeZone) -> Date { Calendar.gregorian(zone).startOfDay(for: self) }
}
