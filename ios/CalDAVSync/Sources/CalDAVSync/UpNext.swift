import Foundation

/// カレンダーのウィジェット「次はこちら」に出すもの。どの規則も、純正に予定を入れて測った(docs/modeling/22 の 4 節)。
public struct UpNext: Equatable, Sendable {
	public struct Day: Equatable, Sendable {
		public let interval: DateInterval
		public let allDay: [EventOccurrence]
		public let timed: [EventOccurrence]
		var isEmpty: Bool { allDay.isEmpty && timed.isEmpty }
	}

	public let now: Date
	/// 終わった予定は含まない。
	public let today: Day
	public let tomorrow: Day
	/// 明日から先の、予定のある日。
	let later: [Day]
	private let calendar: Calendar
	private static let reach = 7
	/// 小と中では、始まってからこの間だけ出し、次の予定に譲る。
	private static let grace: TimeInterval = 15 * 60

	public init(_ events: [EventOccurrence], now: Date, hidesAllDay: Bool = false, device: TimeZone = .current) {
		let calendar = Calendar.gregorian(device), start = calendar.startOfDay(for: now)
		func day(_ offset: Int) -> Day {
			let date = calendar.date(byAdding: .day, value: offset, to: start) ?? start
			let interval = calendar.dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 86400)
			let found = events.filter { $0.overlaps(interval) && ($0.isAllDay || $0.end > now || $0.start >= now) }
			return Day(interval: interval, allDay: hidesAllDay ? [] : DaySchedule(found, on: interval, calendar: calendar).allDay,
				timed: found.filter { !$0.isAllDay }.sorted { ($0.start, $0.end, $0.id) < ($1.start, $1.end, $1.id) })
		}
		let days = (0 ... Self.reach).map(day)
		(self.now, self.calendar, today, tomorrow, later) = (now, calendar, days[0], days[1], days.dropFirst().filter { !$0.isEmpty })
	}

	/// この後、見せるものが変わる時刻。日付の変わり目、予定の終わり、始まってから譲るとき。
	public static func changes(_ events: [EventOccurrence], from now: Date, until end: Date, device: TimeZone = .current) -> [Date] {
		let calendar = Calendar.gregorian(device)
		var dates = Set(events.filter { !$0.isAllDay }.flatMap { [$0.end, $0.start.addingTimeInterval(grace)] })
		var midnight = now
		while let next = calendar.dateInterval(of: .day, for: midnight)?.end, next <= end { dates.insert(next); midnight = next }
		return dates.filter { $0 > now && $0 <= end }.sorted()
	}

	// MARK: 小と中

	public enum Row: Equatable, Sendable {
		case allDay(EventOccurrence)
		/// 「N 件の終日の予定」
		case allDays([EventOccurrence])
		/// 「その他 N 件の終日の予定」
		case otherAllDays([EventOccurrence])
		case event(EventOccurrence, on: DateInterval, showsLocation: Bool)
		/// 「その他 N 件の予定」
		case others([EventOccurrence])
		case heading(Date)

		public var height: Double {
			switch self {
			case .allDay, .allDays: 19
			case .event(_, _, let showsLocation): showsLocation ? 45 : 31
			case .otherAllDays, .others, .heading: 14
			}
		}
	}

	public static let spacing = 4.0

	/// 積んだ高さ。見出しの上は、もう 1 つ分空ける。
	public static func height(_ rows: [Row]) -> Double {
		rows.enumerated().reduce(0) { sum, row in
			guard row.offset > 0 else { return row.element.height }
			if case .heading = row.element { return sum + spacing * 2 + row.element.height }
			return sum + spacing + row.element.height
		}
	}

	/// 今日の日付の下に積む行と、中の右の列に積む行。`right` が nil なら左だけで、小の並べ方にする。
	public func rows(left: Double, right: Double?) -> (left: [Row], right: [Row]) {
		let timed = today.timed.filter { $0.start < today.interval.start || now < $0.start.addingTimeInterval(Self.grace) }
		var first = Self.allDays(today.allDay, collapses: right == nil && !timed.isEmpty, height: left)
		guard let right else {
			Self.add(timed, on: today.interval, to: &first, height: left)
			return (Self.withLocations(first, height: left), [])
		}
		// 左に入る予定は 1 件だけ。空いていても、2 件目からは右に出る。
		var rest = timed[...]
		if let next = timed.first, Self.height(first + [.event(next, on: today.interval, showsLocation: false)]) <= left {
			first.append(.event(next, on: today.interval, showsLocation: false))
			rest = rest.dropFirst()
		}
		var second: [Row] = []
		if Self.add(Array(rest), on: today.interval, to: &second, height: right) {
			for day in later {
				var rows = second + [.heading(day.interval.start)]
				let room = right - Self.height(rows) - Self.spacing
				rows += Self.allDays(day.allDay, collapses: !day.timed.isEmpty || Self.height(day.allDay.map(Row.allDay)) > room, height: room)
				let isComplete = Self.add(day.timed, on: day.interval, to: &rows, height: right)
				// 見出しだけになる日は出さない。
				if case .heading = rows.last { break }
				guard Self.height(rows) <= right else { break }
				second = rows
				if !isComplete { break }
			}
		}
		return (Self.withLocations(first, height: left), Self.withLocations(second, height: right))
	}

	private static func allDays(_ events: [EventOccurrence], collapses: Bool, height: Double) -> [Row] {
		if collapses, events.count > 1 { return [.allDays(events)] }
		let rows = events.map(Row.allDay)
		// 1 件だけなら「その他 1 件」に替えない。入らなければ、呼んだ側がその日を出さない。
		if rows.count <= 1 || Self.height(rows) <= height { return rows }
		let shown = (0 ..< events.count).last { Self.height(rows.prefix($0) + [.otherAllDays([])]) <= height } ?? 0
		return rows.prefix(shown) + [.otherAllDays(Array(events.dropFirst(shown)))]
	}

	/// 入る分だけ足す。残りの件数の行は、それも入るときだけ足す。すべて入れば真を返す。
	@discardableResult private static func add(_ events: [EventOccurrence], on day: DateInterval, to rows: inout [Row], height: Double) -> Bool {
		var rest = events[...]
		while let next = rest.first, Self.height(rows + [.event(next, on: day, showsLocation: false)]) <= height {
			rows.append(.event(next, on: day, showsLocation: false))
			rest = rest.dropFirst()
		}
		guard !rest.isEmpty else { return true }
		if Self.height(rows + [.others([])]) <= height { rows.append(.others(Array(rest))) }
		return false
	}

	/// 余った高さに、上から順に場所を出す。
	private static func withLocations(_ rows: [Row], height: Double) -> [Row] {
		var rows = rows
		for i in rows.indices {
			guard case .event(let event, let day, _) = rows[i], !event.location.isEmpty else { continue }
			var next = rows
			next[i] = .event(event, on: day, showsLocation: true)
			if Self.height(next) <= height { rows = next }
		}
		return rows
	}

	// MARK: 大と特大

	/// 時間割の 1 列。
	public struct Column: Equatable, Sendable {
		public let day: Day
		/// 出す時刻の範囲。0 時からの時間。
		public let hours: Range<Int>
		/// 下に入らなかった予定。
		public let others: [EventOccurrence]
		let calendar: Calendar

		/// 範囲で切った予定。`shortest` は、いちばん短く描くときの分。
		public func blocks(shortest: Int) -> [DaySchedule.Block] {
			DaySchedule(day.timed, on: day.interval, calendar: calendar, within: hours.lowerBound * 60 ..< hours.upperBound * 60, shortest: shortest).timed
		}
	}

	/// 左右の列。今日の予定が 1 列に入れば右は明日、入らなければ両方とも今日にする。
	/// `hours` は 1 列に出す時間の数。大は 4 〜 7、特大は 8 〜 12。
	public func columns(hours: ClosedRange<Int>) -> (left: Column, right: Column) {
		let current = calendar.component(.hour, from: now), span = Self.span(today, calendar: calendar)
		let needed = max(0, (span?.upperBound ?? 0) - current)
		func clamp(_ count: Int) -> Int { min(max(count, hours.lowerBound), hours.upperBound) }
		func column(_ day: Day, _ start: Int, _ count: Int, last: Bool = true) -> Column {
			let others = last ? day.timed.filter { Self.minutes($0, on: day, calendar: calendar).lowerBound >= (start + count) * 60 } : []
			return Column(day: day, hours: start ..< start + count, others: others, calendar: calendar)
		}
		guard needed <= hours.upperBound else {
			let count = clamp((needed + 1) / 2), start = min(current, 24 - count * 2)
			return (column(today, start, count, last: false), column(today, start + count, count))
		}
		let count = clamp(needed), left = column(today, min(current, 24 - count), count)
		guard let next = Self.span(tomorrow, calendar: calendar) else { return (left, column(tomorrow, 9, hours.upperBound)) }
		let length = clamp(next.count)
		return (left, column(tomorrow, min(next.lowerBound, 24 - length), length))
	}

	private static func minutes(_ event: EventOccurrence, on day: Day, calendar: Calendar) -> ClosedRange<Int> { DaySchedule.minutes(event, on: day.interval, calendar: calendar) }

	/// 予定のある時間。
	private static func span(_ day: Day, calendar: Calendar) -> Range<Int>? {
		let all = day.timed.map { minutes($0, on: day, calendar: calendar) }
		guard let first = all.map(\.lowerBound).min(), let last = all.map(\.upperBound).max() else { return nil }
		return first / 60 ..< max((last + 59) / 60, first / 60 + 1)
	}
}
