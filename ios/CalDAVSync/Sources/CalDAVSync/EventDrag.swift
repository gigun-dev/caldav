import Foundation

/// 時間軸の上で動かしている予定の日時。仕様は docs/modeling/20 の 4 節。
/// 位置は、画面に出ている日の 0 時からの、時計の分で数える。前の日なら負、次の日なら 1440 以上。
public struct EventDrag: Equatable, Sendable {
	public enum Part: Sendable { case whole, start, end }

	public private(set) var start: Date
	public private(set) var end: Date
	private let original: DateInterval
	private let calendar: Calendar

	private static let step = 15, day = 1440
	/// つまみでは、これより短くできない。
	private static let shortest: TimeInterval = 30 * 60

	private init(start: Date, end: Date, device: TimeZone) {
		(self.start, self.end, original, calendar) = (start, end, DateInterval(start: start, end: max(start, end)), .gregorian(device))
	}

	public init(_ occurrence: EventOccurrence, device: TimeZone = .current) { self.init(start: occurrence.start, end: occurrence.end, device: device) }

	/// 空きを押さえたとき。1 時間の枠の中央を、押さえた所に合わせる。
	public init(around minute: Double, on day: Date, device: TimeZone = .current) {
		self.init(start: day, end: day.addingTimeInterval(3600), device: device)
		move(.whole, to: min(max(minute - 30, 0), Double(Self.day - 60)), on: day)
	}

	public var hasMoved: Bool { start != original.start || end != original.end }

	public var changesDay: Bool { !calendar.isDate(start, inSameDayAs: original.start) }

	public mutating func reset() { (start, end) = (original.start, original.end) }

	public func minutes(on day: Date) -> (start: Int, end: Int) { (minute(start, on: day), minute(end, on: day)) }

	/// `part` の端(全体なら始まり)を、`minute` にいちばん近い 15 分の刻みへ動かす。
	public mutating func move(_ part: Part, to minute: Double, on day: Date) {
		let minute = Int((minute / Double(Self.step)).rounded()) * Self.step
		// 元が 30 分より短ければ、その長さまで。
		let shortest = min(Self.shortest, original.duration)
		switch part {
		case .whole:
			// 出ている日から外れると、つかんだ予定が見えなくなる。
			let first = date(min(minute, Self.day - Self.step), on: day), length = original.duration
			start = max(first, date(Self.step, on: day).addingTimeInterval(-max(length, Double(Self.step * 60))))
			end = start.addingTimeInterval(length)
		case .start: start = min(date(max(minute, 0), on: day), end.addingTimeInterval(-shortest))
		case .end: end = max(date(min(minute, Self.day), on: day), start.addingTimeInterval(shortest))
		}
	}

	private func minute(_ date: Date, on day: Date) -> Int {
		let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: calendar.startOfDay(for: date)).day ?? 0
		let clock = calendar.dateComponents([.hour, .minute], from: date)
		return days * Self.day + (clock.hour ?? 0) * 60 + (clock.minute ?? 0)
	}

	private func date(_ minute: Int, on day: Date) -> Date {
		let days = Int((Double(minute) / Double(Self.day)).rounded(.down)), clock = minute - days * Self.day
		let target = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: day)) ?? day
		return calendar.date(bySettingHour: clock / 60, minute: clock % 60, second: 0, of: target) ?? target
	}
}
