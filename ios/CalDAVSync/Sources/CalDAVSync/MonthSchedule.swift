import Foundation

/// 月の画面の 1 段。月の変わり目の週は、月ごとに別の段になる。
public struct MonthWeek: Hashable, Sendable, Identifiable {
	/// それぞれの日の 0 時。
	public let days: [Date]
	/// 最初の日の列。
	public let column: Int
	public var id: Date { days[0] }

	/// 週の始まりは `calendar` に従う。
	public static func weeks(of month: Date, calendar: Calendar) -> [MonthWeek] {
		guard let interval = calendar.dateInterval(of: .month, for: month) else { return [] }
		var weeks: [MonthWeek] = [], days: [Date] = [], day = interval.start
		func column(_ day: Date) -> Int { (calendar.component(.weekday, from: day) - calendar.firstWeekday + 7) % 7 }
		while day < interval.end {
			if column(day) == 0, let first = days.first { weeks.append(.init(days: days, column: column(first))); days = [] }
			days.append(day)
			guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
			day = calendar.startOfDay(for: next)
		}
		if let first = days.first { weeks.append(.init(days: days, column: column(first))) }
		return weeks
	}
}

/// 1 段に出す予定の帯。
public struct MonthBars: Equatable, Sendable {
	public struct Bar: Equatable, Sendable, Identifiable {
		public var id: String { occurrence.id }
		public let occurrence: EventOccurrence
		/// 上から数えた段。
		public let lane: Int
		/// `MonthWeek.days` の中の位置。
		public let days: Range<Int>
	}

	public private(set) var bars: [Bar] = []
	/// 日ごとの、帯を出せなかった予定の数。
	public private(set) var more: [Int]

	private static let lanes = 3

	/// `occurrences` は、この週に重ならないものを含んでいてもよい。
	init(_ occurrences: [EventOccurrence], in week: MonthWeek, calendar: Calendar) {
		more = week.days.map { _ in 0 }
		let intervals = week.days.compactMap { calendar.dateInterval(of: .day, for: $0) }
		guard let first = intervals.first, let last = intervals.last else { return }
		let whole = DateInterval(start: first.start, end: last.end)
		let found = occurrences.filter { $0.overlaps(whole) }.compactMap { event -> (event: EventOccurrence, days: Range<Int>, isLong: Bool)? in
			guard let from = intervals.firstIndex(where: event.overlaps), let to = intervals.lastIndex(where: event.overlaps) else { return nil }
			return (event, from ..< to + 1, to > from || event.start < first.start || event.end > last.end)
		}
		// 日をまたぐもの、終日、時刻の早いものの順。
		func rank(_ item: (event: EventOccurrence, days: Range<Int>, isLong: Bool)) -> Int { item.isLong ? 0 : item.event.isAllDay ? 1 : 2 }
		let sorted = found.sorted { a, b in
			if rank(a) != rank(b) { return rank(a) < rank(b) }
			if rank(a) == 0, a.days.count != b.days.count { return a.days.count > b.days.count }
			return (a.event.start, a.event.title, a.event.id) < (b.event.start, b.event.title, b.event.id)
		}
		var ends: [Set<Int>] = []
		for item in sorted {
			let lane = ends.firstIndex { $0.isDisjoint(with: item.days) } ?? ends.count
			if lane == ends.count { ends.append([]) }
			ends[lane].formUnion(item.days)
			bars.append(Bar(occurrence: item.event, lane: lane, days: item.days))
		}
		// 帯が途中の日で消えないように、出す段の数は週でそろえる。
		guard ends.count > Self.lanes else { return }
		for bar in bars where bar.lane >= Self.lanes - 1 { for day in bar.days { more[day] += 1 } }
		bars.removeAll { $0.lane >= Self.lanes - 1 }
	}
}
