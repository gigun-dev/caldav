import Foundation

/// 1 日の画面に出す予定。
public struct DaySchedule: Equatable, Sendable {
	/// 時間軸の上の予定。
	public struct Block: Equatable, Sendable, Identifiable {
		public var id: String { occurrence.id }
		public let occurrence: EventOccurrence
		/// 0 時からの分。前の日から続く予定は 0、次の日へ続く予定は 1440 で切る。
		public let start: Int
		public let end: Int
		public fileprivate(set) var column = 0
		/// 右の空いた列まで広げた幅。
		public fileprivate(set) var span = 1
		public fileprivate(set) var columns = 1
		/// 下に重なっている予定の数。この分だけ左をずらす。
		public fileprivate(set) var depth = 0

		public var continuesFromYesterday: Bool
		public var continuesTomorrow: Bool

		/// 短い予定も、読める高さで描く。重なりもその高さで決める。
		public var drawnEnd: Int { max(end, start + 15) }

		fileprivate func overlaps(_ other: Block) -> Bool { start < other.drawnEnd && other.start < drawnEnd }
		/// 開始が近い予定は横に並べ、離れていれば重ねる。
		fileprivate func isBeside(_ other: Block) -> Bool { overlaps(other) && abs(start - other.start) <= 30 }
		fileprivate func isBelow(_ other: Block) -> Bool { overlaps(other) && other.start - start > 30 }
	}

	public var allDay: [EventOccurrence] = []
	/// 下に描くものから順に並ぶ。
	public var timed: [Block] = []

	public init() {}

	init(_ occurrences: [EventOccurrence], on day: DateInterval, calendar: Calendar) {
		let today = occurrences.filter { $0.overlaps(day) }
		allDay = today.filter(\.isAllDay).sorted { a, b in
			func key(_ e: EventOccurrence) -> (Int, Date, String, String) {
				(-(calendar.dateComponents([.day], from: e.start, to: e.end).day ?? 1), e.start, e.title, e.id)
			}
			return key(a) < key(b)
		}
		func minute(_ date: Date) -> Int {
			let parts = calendar.dateComponents([.hour, .minute], from: date)
			return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
		}
		timed = Self.arrange(today.filter { !$0.isAllDay }.map { event in
			let start = event.start < day.start ? 0 : minute(event.start)
			// 夏時間が終わる日は、終わりの時刻が始まりより前に見えることがある。
			let end = event.end >= day.end ? 1440 : max(minute(event.end), start)
			return Block(occurrence: event, start: start, end: end, continuesFromYesterday: event.start < day.start, continuesTomorrow: event.end > day.end)
		})
	}

	/// 並べ方は、純正で測った位置(docs/modeling/20 の 3 節)に合わせた。
	private static func arrange(_ blocks: [Block]) -> [Block] {
		// 長い予定ほど左に置く。
		var placed: [Block] = []
		for var block in blocks.sorted(by: { ($1.end - $1.start, $0.start, $0.id) < ($0.end - $0.start, $1.start, $1.id) }) {
			let taken = Set(placed.filter(block.isBeside).map(\.column))
			block.column = (0...).first { !taken.contains($0) } ?? 0
			placed.append(block)
		}
		placed.sort { ($0.start, $1.end, $0.id) < ($1.start, $0.end, $1.id) }

		// 列の数は、続けて重なっているまとまりごとに決める。
		var group = 0 ..< 0, groupEnd = 0
		func close() { let columns = (placed[group].map(\.column).max() ?? 0) + 1; for i in group { placed[i].columns = columns } }
		for i in placed.indices {
			if placed[i].start >= groupEnd { close(); group = i ..< i }
			group = group.lowerBound ..< i + 1
			groupEnd = max(groupEnd, placed[i].drawnEnd)
		}
		close()

		for i in placed.indices {
			let block = placed[i]
			let walls = placed.filter { $0.column > block.column && (block.isBeside($0) || $0.isBelow(block)) }.map(\.column)
			placed[i].span = (walls.min() ?? block.columns) - block.column
			placed[i].depth = placed[..<i].filter { $0.isBelow(block) && ($0.column ..< $0.column + $0.span).contains(block.column) }.map { $0.depth + 1 }.max() ?? 0
		}
		return placed
	}
}

/// 続いた日の予定。
public struct Agenda: Equatable, Sendable {
	/// 利用者に知らせる予定。
	public struct Notice: Equatable, Sendable, Identifiable {
		public enum Kind: Hashable, Sendable {
			/// 繰り返しを計算できず、最初の回だけを出している。
			case incomplete
			/// 他の端末と同じところを変えていて、採らなかった方の内容が残っている。
			case conflict
			/// サーバーが受け付けなかった。値は状態コード。
			case rejected(Int)
		}

		public var id: String { "\(href) \(kind)" }
		public let href: String
		public let title: String
		public let kind: Kind
	}

	/// 鍵はその日の 0 時。
	public fileprivate(set) var days: [Date: DaySchedule] = [:]
	public fileprivate(set) var notices: [Notice] = []

	public init() {}
}

/// 保存した予定を読み、日ごとに並べる。読み取った結果は、全文が変わるまで使い回す。
public actor EventLibrary {
	private let store: TaskStore
	private var parsed: [String: (text: String, event: CalendarEvent?)] = [:]
	private var device: TimeZone?

	public init(store: TaskStore) { self.store = store }

	/// `day` から `count` 日分。`hidden` のカレンダーは含まない。
	public func agenda(from day: Date, count: Int, hidden: Set<String> = [], device: TimeZone = .current) async throws -> Agenda {
		let calendar = Calendar.gregorian(device)
		let first = calendar.startOfDay(for: day)
		let days = (0 ..< count).compactMap { calendar.date(byAdding: .day, value: $0, to: first).flatMap { calendar.dateInterval(of: .day, for: $0) } }
		var agenda = Agenda()
		guard let last = days.last else { return agenda }
		var occurrences: [EventOccurrence] = []
		let (conflicted, rejected) = try await store.troubles()
		for (href, list, event) in try await events(hidden: hidden, device: device) {
			occurrences += event.occurrences(in: DateInterval(start: first, end: last.end), href: href, list: list)
			let kinds: [Agenda.Notice.Kind?] = [event.isIncomplete ? .incomplete : nil, conflicted.contains(href) ? .conflict : nil, rejected[href].map { .rejected($0) }]
			agenda.notices += kinds.compactMap { $0 }.map { .init(href: href, title: event.title, kind: $0) }
		}
		for day in days { agenda.days[day.start] = DaySchedule(occurrences, on: day, calendar: calendar) }
		return agenda
	}

	/// 週ごとの帯。鍵は `MonthWeek.id`。
	func bars(in weeks: [MonthWeek], hidden: Set<String>, device: TimeZone) async throws -> [Date: MonthBars] {
		let calendar = Calendar.gregorian(device)
		guard let first = weeks.first?.id, let last = weeks.last?.days.last, let end = calendar.dateInterval(of: .day, for: last)?.end else { return [:] }
		let occurrences = try await events(hidden: hidden, device: device).flatMap { $0.event.occurrences(in: DateInterval(start: first, end: end), href: $0.href, list: $0.list) }
		return Dictionary(weeks.map { ($0.id, MonthBars(occurrences, in: $0, calendar: calendar)) }) { first, _ in first }
	}

	private func events(hidden: Set<String>, device: TimeZone) async throws -> [(href: String, list: String, event: CalendarEvent)] {
		let texts = try await store.eventTexts()
		// 終日の予定の日付は、端末の時間帯で決まる。
		if device != self.device { (parsed, self.device) = ([:], device) }
		var next: [String: (text: String, event: CalendarEvent?)] = [:]
		for item in texts {
			if let known = parsed[item.href], sameBytes(known.text, item.text) { next[item.href] = known }
			else { next[item.href] = (item.text, CalendarEvent(item.text, device: device)) }
		}
		parsed = next
		return texts.compactMap { item in
			guard !hidden.contains(item.list), let event = next[item.href]?.event else { return nil }
			return (item.href, item.list, event)
		}
	}
}
