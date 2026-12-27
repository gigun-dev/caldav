import Foundation

// 繰り返しの 1 回分の完了。仕様は docs/modeling/19。

extension TaskDocument {
	/// 完了にする。次の回があれば、完了した回の控え(別の項目)を返し、自身は次の回へ進む。なければその場で完了にする。
	mutating func complete(now: Date, device: TimeZone = .current) throws -> TaskDocument? {
		guard !isCompleted else { return nil }
		guard isRecurring else { markCompleted(now); return nil }
		let rules = taskLines(["RRULE"])
		// 回ごとに内容を変えたものと、日付を足したもの(RDATE)は、次の回へ進めると残りの回が崩れる。
		guard count == 1, properties(["RDATE", "RECURRENCE-ID"]).isEmpty, rules.count == 1,
			let startLine = taskLines(["DTSTART"]).first ?? taskLines(["DUE"]).first, let start = Due(startLine, device: device),
			let due = (taskLines(["DUE"]).first ?? startLine).due(device), start.hasTime == due.hasTime
		else { throw TaskEditError.recurringCompletionUnsupported }
		var rule = RepeatRule(value: rules[0].value, device: device)

		let skipped = Set(taskLines(["EXDATE"]).flatMap { line in
			line.value.split(separator: ",").compactMap { line.replacingValue(String($0)).due(device)?.date }
		})
		// 期限を過ぎていれば、過ぎた回を飛ばして、期日が今より後になる最初の回にする。
		let calendar = Calendar.gregorian(start.timeZone)
		let units: Set<Calendar.Component> = [.day, .hour, .minute, .second]
		let limit = calendar.date(byAdding: calendar.dateComponents(units, from: due.date, to: start.date), to: now) ?? now
		guard let next = try rule.next(after: start, beyond: limit, except: skipped),
			let nextDue = calendar.date(byAdding: calendar.dateComponents(units, from: start.date, to: due.date), to: next)
		else { markCompleted(now); return nil }

		removeSnoozes()
		var record = self
		if case .count(let count) = rule.end {
			rule.end = .count(count - 1)
			replace(["RRULE"], with: [Line("RRULE:" + rule.value(for: due))])
		}
		for (name, old, date) in [("DTSTART", start, next), ("DUE", due, nextDue)] {
			// 時間帯の名前などは元のまま残し、値だけを替える。
			replace([name], with: taskLines([name]).prefix(1).map { $0.replacingValue(old.value(at: date, utc: $0.value.hasSuffix("Z"))) })
		}
		replace(["X-APPLE-ALTERNATIVE-DUE-DATE-FOR-CALENDAR"], with: [])
		shiftAlarms(by: nextDue.timeIntervalSince(due.date))
		setStatus("NEEDS-ACTION", now)

		record.becomeRecord(now)
		return record
	}

	private mutating func becomeRecord(_ now: Date) {
		replace(["RRULE", "EXDATE", "X-APPLE-SORT-ORDER"], with: [])
		replace(["UID"], with: [Line("UID:\(UUID().uuidString)")])
		replace(["CREATED"], with: [Line("CREATED:\(Self.utc(now))")])
		renewAlarmIDs()
		markCompleted(now)
	}

	/// 写した項目の通知に、元と違う番号を付ける。
	mutating func renewAlarmIDs() { renewAlarmIDs(Self.newAlarmIDs(alarms)) }

	static func newAlarmIDs(_ alarms: [[Line]]) -> [String: String] {
		Dictionary(alarms.compactMap(\.alarmID).map { ($0, UUID().uuidString) }) { first, _ in first }
	}

	mutating func renewAlarmIDs(_ ids: [String: String]) {
		setAlarms(alarms.map { alarm in
			let id = alarm.alarmID.flatMap { ids[$0] } ?? UUID().uuidString
			return alarm.map { ["UID", "X-WR-ALARMUID"].contains($0.name) ? $0.replacingValue(id) : $0.isSnooze ? $0.replacingValue(ids[$0.value] ?? $0.value) : $0 }
		})
	}

	/// 日時で決めた通知を動かす。期日からの長さで決まる通知は、期日に付いてくる。
	mutating func shiftAlarms(by seconds: TimeInterval) {
		setAlarms(alarms.map { alarm in
			// 場所の通知と「通知なし」の印の日時は飾りで、純正も動かさない(docs/modeling/06)。
			guard !alarm.isPlaceAlarm, !alarm.contains(where: { $0.logical.uppercased() == "ACTION:NONE" }) else { return alarm }
			return alarm.filter { $0.name != "ACKNOWLEDGED" }.map { line in
				guard line.name == "TRIGGER", let date = Calendar.gregorian(.gmt).date(iCalendar: line.value) else { return line }
				return line.replacingValue(Self.utc(date.addingTimeInterval(seconds)))
			}
		})
	}
}

extension TaskDocument.Line {
	fileprivate func due(_ device: TimeZone) -> Due? { Due(self, device: device) }
	func replacingValue(_ new: String) -> Self { with(String(logical.dropLast(value.count)) + new) }
	func renamed(_ new: String) -> Self { with(new + logical.dropFirst(name.count)) }
	private func with(_ logical: String) -> Self {
		var line = Self(logical)
		line.timeZone = timeZone
		return line
	}
}

extension Due {
	func value(at date: Date, utc: Bool) -> String {
		let calendar = Calendar.gregorian(timeZone)
		return !hasTime ? calendar.iCalendarDay(date) : utc ? TaskDocument.utc(date) : calendar.iCalendarTime(date)
	}
}

// MARK: - 次の回

extension RepeatRule {
	/// `start` より後で `limit` より後の、最初の回(RFC 5545 §3.3.10)。nil は、もう来ない。
	///
	/// Foundation の `Calendar.RecurrenceRule` は使わない。来る日のない規則(毎年 2 月 30 日など)を渡すと、
	/// アプリごと落ちる(iOS 27.3 の SDK で確認)。規則はサーバーから届くので、防ぎきれない。
	func next(after start: Due, beyond limit: Date, except skipped: Set<Date>) throws -> Date? {
		if case .count(let count) = end, count <= 1 { return nil }
		let pattern = try Pattern(self, start: start)
		let earliest = max(start.date, limit)
		// 暦は 400 年で一巡するので、その間隔倍までに来なければ、もう来ない。年は 4 桁までしか書けない(RFC 5545 §3.3.4)。
		let calendar = Calendar.gregorian(start.timeZone)
		let last = min(earliest.addingTimeInterval(400 * 366 * 86400 * Double(pattern.interval)), calendar.date(iCalendar: "99991231T235959") ?? .distantFuture)
		let end: Date = if case .on(let end) = end { min(end, last) } else { last }
		var found: Date?
		pattern.visit(after: earliest, until: end) { date in
			if !skipped.contains(date) { found = date }
			return found == nil
		}
		return found
	}

	/// `from` から `until` までに始まる回。最初の回(`start`)は含まない。
	func dates(after start: Due, from: Date, until: Date) throws -> [Date] {
		let pattern = try Pattern(self, start: start)
		var found: [Date] = []
		switch end {
		case .count(let count):
			// 何回目かを知るには、最初の回から数えるしかない。
			var left = count - 1
			guard left > 0 else { return [] }
			pattern.visit(after: start.date, until: until) { date in
				if date >= from { found.append(date) }
				left -= 1
				return left > 0
			}
		case .never, .on:
			let last: Date = if case .on(let end) = end { min(end, until) } else { until }
			pattern.visit(after: max(start.date, from.addingTimeInterval(-1)), until: last) { found.append($0); return true }
		}
		return found
	}

	private struct Pattern {
		enum Frequency: String { case hourly = "HOURLY", daily = "DAILY", weekly = "WEEKLY", monthly = "MONTHLY", yearly = "YEARLY" }
		struct Weekday { var number: Int, ordinal: Int? }

		let start: Date, hasTime: Bool, calendar: Calendar, frequency: Frequency, interval: Int
		let weekStart: Int, weekdays: [Weekday], months: [Int], monthDays: [Int], positions: [Int]
		/// 日付の計算は UTC で行い、切り替え(夏時間)に左右されないようにする。
		private let days = Calendar.gregorian(.gmt)

		init(_ rule: RepeatRule, start: Due) throws {
			let unsupported = TaskEditError.recurringCompletionUnsupported
			func list(_ name: String) -> [String] { rule[name]?.split(separator: ",").map(String.init) ?? [] }
			func numbers(_ name: String, _ range: ClosedRange<Int>) throws -> [Int] {
				try list(name).map { text in
					guard let number = Int(text), number != 0, range.contains(number) else { throw unsupported }
					return number
				}
			}
			guard let frequency = rule["FREQ"].flatMap(Frequency.init), let interval = Int(rule["INTERVAL"] ?? "1"), (1 ... (frequency == .yearly ? 100 : 1000)).contains(interval),
				rule.names.isSubset(of: frequency == .hourly ? ["FREQ", "INTERVAL", "WKST"] : ["FREQ", "INTERVAL", "WKST", "BYDAY", "BYMONTH", "BYMONTHDAY", "BYSETPOS"]),
				frequency != .hourly || start.hasTime, frequency != .weekly || rule["BYMONTHDAY"] == nil else { throw unsupported }
			let names = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
			weekdays = try list("BYDAY").map { text in
				guard let index = names.firstIndex(of: String(text.suffix(2))) else { throw unsupported }
				let prefix = text.dropLast(2), ordinal = Int(prefix)
				// 「第 n 曜日」は、月ごとと年ごとだけで使える。
				guard prefix.isEmpty || (ordinal != nil && ordinal != 0 && (-53 ... 53).contains(ordinal ?? 0) && (frequency == .monthly || frequency == .yearly)) else { throw unsupported }
				return Weekday(number: index + 1, ordinal: ordinal)
			}
			guard let weekStart = names.firstIndex(of: rule["WKST"] ?? "MO") else { throw unsupported }
			(self.weekStart, self.frequency, self.interval) = (weekStart + 1, frequency, interval)
			(months, monthDays, positions) = try (numbers("BYMONTH", 1 ... 12), numbers("BYMONTHDAY", -31 ... 31), numbers("BYSETPOS", -366 ... 366))
			(self.start, hasTime, calendar) = (start.date, start.hasTime, .gregorian(start.timeZone))
		}

		/// 1 回の間隔の、いちばん長い場合。
		var longestStep: TimeInterval {
			let step: TimeInterval = switch frequency {
			case .hourly: 3600
			case .daily: 86400
			case .weekly: 7 * 86400
			case .monthly: 31 * 86400
			case .yearly: 366 * 86400
			}
			return step * Double(interval)
		}

		/// `earliest` より後で `end` までの回を、早い順に渡す。`body` が false を返したらやめる。
		func visit(after earliest: Date, until end: Date, _ body: (Date) -> Bool) {
			// 大昔に始まった繰り返しで長く待たせないよう、確実に過ぎた回はまとめて飛ばす。
			let passed = max(0, Int(earliest.timeIntervalSince(start) / longestStep) - 1) * interval
			if frequency == .hourly {
				var date = start.addingTimeInterval(Double(passed) * 3600)
				var previous = start
				// 夏時間が終わる日に 2 度来る時刻は、どちらも 1 度目を指す(RFC 5545 §3.3.5、§3.3.10)。
				// 2 度目をただ捨てると、2 時間おきなどで 1 度目を飛び越えたときに、その回がなくなる。
				// 読み替えると数時間早まるので、終わりを少し過ぎた所まで見る。
				while date <= end.addingTimeInterval(3 * 3600) {
					let first = calendar.date(iCalendar: calendar.iCalendarTime(date)) ?? date
					if first > previous, first > earliest, first <= end, !body(first) { return }
					previous = max(previous, first)
					date.addTimeInterval(Double(interval) * 3600)
				}
				return
			}
			let clock = hasTime ? calendar.dateComponents([.hour, .minute, .second], from: start) : DateComponents(hour: 0, minute: 0, second: 0)
			let origin = calendar.dateComponents([.year, .month, .day], from: start)
			guard let first = days.date(from: origin),
				var period = periodStart(of: first).flatMap({ days.date(byAdding: unit, value: passed, to: $0) }) else { return }
			while true {
				// 時間帯のずれは 1 日に満たない。1 日の余裕を見て、終わりを過ぎたら打ち切る。
				if period.addingTimeInterval(-86400) > end { return }
				guard let nextPeriod = days.date(byAdding: unit, value: 1, to: period) else { return }
				if nextPeriod >= first {
					for day in matches(from: period, to: nextPeriod, origin: origin, first: first) {
						var parts = days.dateComponents([.year, .month, .day], from: day)
						(parts.hour, parts.minute, parts.second) = (clock.hour, clock.minute, clock.second)
						// 夏時間の始まりで飛ばされる時刻は、存在しないので数えない。0 時が飛ばされる国でも、日付だけの回はある。
						guard let date = calendar.date(from: parts), !hasTime || (calendar.component(.hour, from: date) == clock.hour
							&& calendar.component(.minute, from: date) == clock.minute) else { continue }
						if date > end { return }
						if date > earliest, !body(date) { return }
					}
				}
				guard let following = days.date(byAdding: unit, value: interval, to: period), following > period else { return }
				period = following
			}
		}

		private var unit: Calendar.Component {
			switch frequency {
			case .hourly, .daily: .day
			case .weekly: .weekOfYear
			case .monthly: .month
			case .yearly: .year
			}
		}

		private func periodStart(of day: Date) -> Date? {
			switch frequency {
			case .hourly, .daily: day
			case .weekly: days.date(byAdding: .day, value: -((days.component(.weekday, from: day) - weekStart + 7) % 7), to: day)
			case .monthly: days.dateInterval(of: .month, for: day)?.start
			case .yearly: days.dateInterval(of: .year, for: day)?.start
			}
		}

		/// 1 つの期間(日、週、月、年)の中で規則に合う日。BYSETPOS は、この並びの何番目かで選ぶ。
		private func matches(from: Date, to: Date, origin: DateComponents, first: Date) -> [Date] {
			var found: [Date] = [], day = from
			while day < to {
				if matches(day, origin) { found.append(day) }
				day.addTimeInterval(86400)
			}
			if !positions.isEmpty {
				found = Set(positions.map { $0 > 0 ? $0 - 1 : found.count + $0 }).filter(found.indices.contains).sorted().map { found[$0] }
			}
			return found.filter { $0 >= first }
		}

		private func matches(_ day: Date, _ origin: DateComponents) -> Bool {
			let c = days.dateComponents([.year, .month, .day, .weekday], from: day)
			guard let month = c.month, let number = c.day, let weekday = c.weekday else { return false }
			if !months.isEmpty, !months.contains(month) { return false }
			let monthLength = days.range(of: .day, in: .month, for: day)?.count ?? 31
			if !monthDays.isEmpty, !monthDays.contains(number), !monthDays.contains(number - monthLength - 1) { return false }
			if !weekdays.isEmpty {
				return weekdays.contains { rule in
					guard rule.number == weekday else { return false }
					guard let ordinal = rule.ordinal else { return true }
					// 年ごとの「第 n 曜日」は、月の指定がなければ年の中で数える。
					let inYear = frequency == .yearly && months.isEmpty
					let index = inYear ? days.ordinality(of: .day, in: .year, for: day) ?? 0 : number
					let length = inYear ? days.range(of: .day, in: .year, for: day)?.count ?? 365 : monthLength
					return ordinal > 0 ? (index - 1) / 7 + 1 == ordinal : (length - index) / 7 + 1 == -ordinal
				}
			}
			guard monthDays.isEmpty else { return true }
			// 規則が日を決めていなければ、開始の日から決まる。
			switch frequency {
			case .hourly, .daily: return true
			case .weekly: return weekday == days.date(from: origin).map { days.component(.weekday, from: $0) }
			case .monthly: return number == origin.day
			case .yearly: return number == origin.day && (!months.isEmpty || month == origin.month)
			}
		}
	}
}
