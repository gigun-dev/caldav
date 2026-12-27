import Foundation

// ロック画面のウィジェットに出すもの。どの規則も、純正に予定とリマインダーを入れて測った(docs/modeling/22 の 6 節)。

/// 「次の予定」。今日だけを見て、終日の予定は数えない。
public enum NextEvent: Equatable, Sendable {
	/// 同じ時刻に始まるものは、まとめて出す。
	case events([EventOccurrence])
	/// `isOver` は、今日の予定がもう済んだとき。
	case nothing(isOver: Bool)

	public init(_ events: [EventOccurrence], now: Date, device: TimeZone = .current) {
		let calendar = Calendar.gregorian(device), start = calendar.startOfDay(for: now)
		let today = calendar.dateInterval(of: .day, for: now) ?? DateInterval(start: start, duration: 86400)
		let timed = events.filter { !$0.isAllDay && $0.overlaps(today) }.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
		// 始まったばかりのものより、これから始まるものを先に見る。
		let next = timed.first { $0.start > now }
			?? timed.first { $0.start >= start && now < $0.start.addingTimeInterval(UpNext.grace) && $0.end > now }
			?? timed.first { $0.start < start && $0.end > now }
		self = next.map { next in .events(timed.filter { $0.start == next.start }) } ?? .nothing(isOver: !timed.isEmpty)
	}

	/// この後、見せるものが変わる時刻。
	public static func changes(_ events: [EventOccurrence], from now: Date, until end: Date, device: TimeZone = .current) -> [Date] {
		let starts = events.filter { !$0.isAllDay }.map(\.start).filter { $0 > now && $0 <= end }
		return Set(UpNext.changes(events, from: now, until: end, device: device) + starts).sorted()
	}
}

extension EventOccurrence {
	/// 次の日へ続いても、12 時間までは時刻で出す。それより長ければ日付で出す。
	public func isShownAsDates(device: TimeZone = .current) -> Bool {
		let day = Calendar.gregorian(device).dateInterval(of: .day, for: start)
		return end > day?.end ?? end && end.timeIntervalSince(start) > 12 * 3600
	}
}

/// 「今日が期限」。
public enum DueToday: Equatable, Sendable {
	case reminder(WidgetContent.Deadline)
	case overdue([WidgetContent.Deadline])
	case nothing

	public init(_ deadlines: [WidgetContent.Deadline], now: Date, device: TimeZone = .current) {
		let today = Calendar.gregorian(device).startOfDay(for: now), tomorrow = Calendar.gregorian(device).dateInterval(of: .day, for: now)?.end ?? now
		// 期日ちょうどから過ぎたとみなす。描くのはその時刻で、次に描くまで替わらないため。
		let overdue = deadlines.filter { $0.hasTime ? $0.date <= now : $0.date < today }
		let next = deadlines.filter { $0.date < tomorrow && !overdue.contains($0) }.min { ($0.hasTime ? 1 : 0, $0.date) < ($1.hasTime ? 1 : 0, $1.date) }
		self = next.map(DueToday.reminder) ?? (overdue.isEmpty ? .nothing : .overdue(overdue))
	}

	/// この後、見せるものが変わる時刻。
	public static func changes(_ deadlines: [WidgetContent.Deadline], from now: Date, until end: Date, device: TimeZone = .current) -> [Date] {
		let times = deadlines.filter(\.hasTime).map(\.date).filter { $0 > now && $0 <= end }
		return Set(UpNext.changes([], from: now, until: end, device: device) + times).sorted()
	}
}
