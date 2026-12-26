import Foundation

/// 「カスタム」の画面で選べる形の繰り返し。純正の画面と、書かれる規則に合わせる(docs/modeling/18 の 3 節)。
///
/// 曜日・日にち・月が空なら、規則には書かず、期日から決まる。純正も、期日と同じ日だけを選んだときは書かない。
public struct RepeatPattern: Equatable, Sendable {
	public enum Unit: String, CaseIterable, Sendable { case daily = "DAILY", weekly = "WEEKLY", monthly = "MONTHLY", yearly = "YEARLY" }

	/// 「第 n ○○」の○○。先頭の 7 つは曜日で、`rawValue` は日曜日からの番号。
	public enum DayKind: Int, CaseIterable, Sendable {
		case sunday, monday, tuesday, wednesday, thursday, friday, saturday, day, weekday, weekend

		var isWeekday: Bool { rawValue < 7 }
		var codes: [String] {
			switch self {
			case .day: RepeatPattern.codes
			case .weekday: Array(RepeatPattern.codes[1 ... 5])
			case .weekend: ["SU", "SA"]
			default: [RepeatPattern.codes[rawValue]]
			}
		}
	}

	public struct Ordinal: Equatable, Sendable {
		/// -1 は最後。
		public static let positions = [1, 2, 3, 4, 5, -1]
		public var position: Int, kind: DayKind
		public init(_ position: Int, _ kind: DayKind) { (self.position, self.kind) = (position, kind) }

		var parts: [String] {
			kind.isWeekday ? ["BYDAY=\(position)\(kind.codes[0])"] : ["BYSETPOS=\(position)", "BYDAY=" + kind.codes.joined(separator: ",")]
		}
	}

	static let codes = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]

	public var unit = Unit.daily
	public var interval = 1
	/// 日曜日が 0。
	public private(set) var weekdays: Set<Int> = []
	public private(set) var monthDays: Set<Int> = []
	public private(set) var months: Set<Int> = []
	/// 「週と曜日」で決めるとき。毎月と毎年で使う。
	public var ordinal: Ordinal?
	/// 隔週などで、どの週を数えるかを決める週の始まり。画面にはないので、受け取ったものを残す。
	private var weekStart: String?

	public init() {}

	/// 画面で表せない規則は nil。一部だけを読むと、違う日だと誤解させる。
	public init?(_ rule: RepeatRule) {
		guard let unit = rule["FREQ"].flatMap(Unit.init), let interval = Int(rule["INTERVAL"] ?? "1"), interval > 0,
			rule["WKST"].map(Self.codes.contains) ?? true else { return nil }
		(self.unit, self.interval, weekStart) = (unit, interval, rule["WKST"])
		func list(_ name: String) -> [String] { rule[name]?.split(separator: ",", omittingEmptySubsequences: false).map(String.init) ?? [] }
		func numbers(_ name: String, _ range: ClosedRange<Int>) -> Set<Int>? {
			let found = list(name).map { Int($0).flatMap { range.contains($0) ? $0 : nil } }
			return found.contains(nil) ? nil : Set(found.compactMap(\.self))
		}
		guard let monthDays = numbers("BYMONTHDAY", 1 ... 31), let months = numbers("BYMONTH", 1 ... 12) else { return nil }
		(self.monthDays, self.months) = (monthDays, months)
		let names = rule.names.subtracting(["FREQ", "INTERVAL", "WKST"]), days = list("BYDAY")

		switch (unit, names) {
		case (_, []), (.monthly, ["BYMONTHDAY"]), (.yearly, ["BYMONTH"]): break
		case (.weekly, ["BYDAY"]):
			weekdays = Set(days.compactMap(Self.codes.firstIndex))
			guard weekdays.count == days.count else { return nil }
		case (.monthly, ["BYDAY"]), (.monthly, ["BYDAY", "BYSETPOS"]), (.yearly, ["BYMONTH", "BYDAY"]), (.yearly, ["BYMONTH", "BYDAY", "BYSETPOS"]),
			(.monthly, ["BYMONTH", "BYDAY"]), (.monthly, ["BYMONTH", "BYDAY", "BYSETPOS"]):
			guard let ordinal = Self.ordinal(days, position: rule["BYSETPOS"]) else { return nil }
			self.ordinal = ordinal
			if unit == .monthly, !months.isEmpty {
				guard interval == 1 else { return nil }
				self.unit = .yearly
			} else if unit == .yearly, months.count > 1, names.contains("BYSETPOS") {
				// 年の中の候補全体から n 番目を選ぶので(RFC 5545 §3.3.10)、「それぞれの月の」ではない。
				return nil
			}
		default: return nil
		}
	}

	private static func ordinal(_ days: [String], position: String?) -> Ordinal? {
		let found: Ordinal? = if let position {
			Int(position).flatMap { number in DayKind.allCases.first { Set($0.codes) == Set(days) }.map { Ordinal(number, $0) } }
		} else if days.count == 1, let number = Int(days[0].dropLast(2)), let index = codes.firstIndex(of: String(days[0].suffix(2))) {
			DayKind(rawValue: index).map { Ordinal(number, $0) }
		} else { nil }
		return found.flatMap { Ordinal.positions.contains($0.position) ? $0 : nil }
	}

	// MARK: 画面で選ぶ

	/// 期日から決まる値。何も選んでいないときに、選んであるものとして見せる。
	public struct Start: Equatable, Sendable {
		public let weekday: Int, day: Int, month: Int
		public init(_ date: Date, timeZone: TimeZone) {
			let c = Calendar.gregorian(timeZone).dateComponents([.weekday, .day, .month], from: date)
			(weekday, day, month) = ((c.weekday ?? 1) - 1, c.day ?? 1, c.month ?? 1)
		}
	}

	public func weekdays(from start: Start) -> Set<Int> { weekdays.isEmpty ? [start.weekday] : weekdays }
	public func monthDays(from start: Start) -> Set<Int> { monthDays.isEmpty ? [start.day] : monthDays }
	public func months(from start: Start) -> Set<Int> { months.isEmpty ? [start.month] : months }

	public mutating func toggle(weekday: Int, from start: Start) { Self.toggle(weekday, in: &weekdays, default: start.weekday) }
	public mutating func toggle(monthDay: Int, from start: Start) { Self.toggle(monthDay, in: &monthDays, default: start.day) }
	public mutating func toggle(month: Int, from start: Start) { Self.toggle(month, in: &months, default: start.month) }

	/// 最後の 1 つは外せない。
	private static func toggle(_ value: Int, in set: inout Set<Int>, default start: Int) {
		let next = (set.isEmpty ? [start] : set).symmetricDifference([value])
		if !next.isEmpty { set = next == [start] ? [] : next }
	}

	/// nil は、1 つの規則では書けない組み合わせ。
	public func rule(from start: Start, end: RepeatRule.End) -> RepeatRule? {
		func part(_ name: String, _ values: Set<Int>) -> [String] { values.isEmpty ? [] : ["\(name)=" + values.sorted().map(String.init).joined(separator: ",")] }
		var frequency = unit, details: [String] = []
		switch unit {
		case .daily: break
		case .weekly:
			details = weekdays.isEmpty ? [] : ["BYDAY=" + weekdays.sorted().map { Self.codes[$0] }.joined(separator: ",")]
			if let weekStart { details.append("WKST=" + weekStart) }
		case .monthly: details = ordinal?.parts ?? part("BYMONTHDAY", monthDays)
		case .yearly:
			guard let ordinal else { details = part("BYMONTH", months); break }
			let months = months(from: start)
			// 「1 月と 12 月の最後の週末」を毎年の規則で書くと、12 月にしか来ない。純正と同じく、月を絞った毎月の規則にする。
			if months.count > 1, !ordinal.kind.isWeekday {
				guard interval == 1 else { return nil }
				frequency = .monthly
			}
			details = part("BYMONTH", months) + ordinal.parts
		}
		return RepeatRule(parts: ["FREQ=\(frequency.rawValue)"] + (interval == 1 ? [] : ["INTERVAL=\(interval)"]) + details, end: end)
	}
}
