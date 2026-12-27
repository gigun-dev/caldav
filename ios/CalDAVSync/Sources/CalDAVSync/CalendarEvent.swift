import Foundation

/// 画面に出す予定の 1 回分。
public struct EventOccurrence: Codable, Equatable, Sendable, Identifiable {
	/// 同じ予定の別の回とも区別できる。
	public let id: String
	/// 変える前にその回が始まるはずだった日時。繰り返しのどの回かを表す。
	let key: Date
	public let href: String
	public let list: String
	public let title: String
	public let location: String
	public let start: Date
	/// この瞬間は含まない。長さのない予定は `start` と同じ。
	public let end: Date
	public let isAllDay: Bool
	public let isRecurring: Bool

	func overlaps(_ span: DateInterval) -> Bool {
		start < span.end && (end > span.start || (start == end && start == span.start))
	}
}

/// 1 つの資源の予定。繰り返しと、回ごとに変えたものを含む。仕様は docs/modeling/20。
struct CalendarEvent: Sendable {
	struct Version: Sendable {
		let title: String, location: String, start: Due
		/// 日の長さは夏時間で変わるので、日数と秒を分けて持つ。
		let days: Int, seconds: TimeInterval
		let isCancelled: Bool, alarms: [Alarm]

		init?(_ lines: [TaskDocument.Line], alarms: [[TaskDocument.Line]] = [], device: TimeZone) {
			func line(_ name: String) -> TaskDocument.Line? { lines.first { $0.name == name } }
			func text(_ name: String) -> String { line(name).map { TaskDocument.unescape($0.value) } ?? "" }
			guard let start = line("DTSTART").flatMap({ Due($0, device: device) }) else { return nil }
			(title, location, self.start) = (text("SUMMARY"), text("LOCATION"), start)
			self.alarms = alarms.compactMap { Alarm($0, device: device) }
			isCancelled = line("STATUS")?.value.uppercased() == "CANCELLED"
			// 終わりがなければ、終日は 1 日、時刻のある予定は長さなし(RFC 5545 §3.6.1)。
			var length = (days: 0, seconds: TimeInterval(0))
			if let end = line("DTEND").flatMap({ Due($0, device: device) }) {
				if start.hasTime { length.seconds = end.date.timeIntervalSince(start.date) }
				else { length.days = Calendar.gregorian(device).dateComponents([.day], from: start.date, to: end.date).day ?? 1 }
			} else if let duration = line("DURATION") {
				// 負の長さは予定の長さにはならないので、0 とみなす。
				let (days, seconds) = iCalendarDuration(duration.value)
				length = (max(days, 0), max(TimeInterval(seconds), 0))
			}
			days = max(length.days, start.hasTime ? 0 : 1)
			seconds = start.hasTime ? max(length.seconds, 0) : 0
		}

		func end(from start: Date) -> Date {
			(Calendar.gregorian(self.start.timeZone).date(byAdding: .day, value: days, to: start) ?? start).addingTimeInterval(seconds)
		}
	}

	let master: Version?
	/// 回ごとに変えたもの。鍵は、変える前にその回が始まるはずだった日時。
	let changed: [Date: Version]
	let rule: RepeatRule?
	let added: [Date]
	let excluded: Set<Date>
	let isRecurring: Bool
	/// 繰り返しを計算できず、最初の回だけを出す。
	let isIncomplete: Bool

	var title: String { (master ?? changed.values.first)?.title ?? "" }

	/// 予定が 1 つも読めなければ nil。
	init?(_ text: String, device: TimeZone) {
		var master: Version?, changed: [Date: Version] = [:], rules: [TaskDocument.Line] = [], added: [Date] = [], excluded: Set<Date> = [], readable = true
		let document = TaskDocument(text)
		for (lines, alarms) in zip(document.components("VEVENT"), document.alarms(in: "VEVENT")) {
			guard let version = Version(lines, alarms: alarms, device: device) else { continue }
			if let id = lines.first(where: { $0.name == "RECURRENCE-ID" }) {
				if let date = Due(id, device: device)?.date { changed[date] = version }
				// 「この回から後ろ」をまとめて変えたもの(RFC 5545 §3.2.13)は、まだ展開できない。
				if id.parameter("RANGE") != nil { readable = false }
				continue
			}
			master = version
			rules = lines.filter { $0.name == "RRULE" }
			func dates(_ name: String) -> [Date] {
				lines.filter { $0.name == name }.flatMap { line in
					line.value.split(separator: ",").compactMap { value in
						// 期間(PERIOD)で足した回は、長さがほかの回と違う。
						guard !value.contains("/"), let date = Due(line.replacingValue(String(value)), device: device)?.date else { readable = false; return nil }
						return date
					}
				}
			}
			(added, excluded) = (dates("RDATE"), Set(dates("EXDATE")))
		}
		guard master != nil || !changed.isEmpty else { return nil }
		var rule = rules.first.map { RepeatRule(value: $0.value, device: device) }
		if let parsed = rule, let master {
			do {
				readable = readable && rules.count == 1
				// 2 回目が来ない規則(2 月 30 日など)は、ここで捨てる。残すと、期間を並べるたびに最初の回から探し続ける。
				if try parsed.next(after: master.start, beyond: master.start.date, except: []) == nil { rule = nil }
			} catch { readable = false }
		}
		isRecurring = !rules.isEmpty || !added.isEmpty || !changed.isEmpty
		if !readable { (rule, added) = (nil, []) }
		(self.master, self.changed, self.rule, self.added, self.excluded, isIncomplete) = (master, changed, rule, added, excluded, !readable)
	}

	/// 出す回が残っていない。すべての回を除くと、こうなる。
	var isEmpty: Bool {
		guard changed.isEmpty, !isIncomplete else { return false }
		guard let master else { return true }
		guard excluded.contains(master.start.date), added.allSatisfy(excluded.contains) else { return false }
		guard let rule else { return true }
		if case .count(let count) = rule.end {
			// 除いた数より回数が多ければ、必ず残る。先に見て、大きな回数を並べないようにする。
			return count <= excluded.count && (try? rule.dates(after: master.start, from: master.start.date, until: .distantFuture))?.allSatisfy(excluded.contains) ?? false
		}
		return (try? rule.next(after: master.start, beyond: master.start.date, except: excluded)) == .some(nil)
	}

	/// `span` に少しでもかかる回。
	func occurrences(in span: DateInterval, href: String, list: String) -> [EventOccurrence] {
		func occurrence(_ version: Version, id: Date, start: Date) -> EventOccurrence? {
			let found = EventOccurrence(id: "\(href)#\(Int(id.timeIntervalSinceReferenceDate))", key: id, href: href, list: list, title: version.title, location: version.location,
				start: start, end: version.end(from: start), isAllDay: !version.start.hasTime, isRecurring: isRecurring)
			return !version.isCancelled && found.overlaps(span) ? found : nil
		}
		// 期間より前に始まって、期間にかかる回もある。夏時間のずれの分も見込む。
		let length = master.map { Double($0.days + 1) * 86400 + $0.seconds } ?? 0
		return changed.compactMap { occurrence($1, id: $0, start: $1.start.date) } + starts(from: span.start.addingTimeInterval(-length), until: span.end).compactMap { date in
			master.flatMap { occurrence($0, id: date, start: date) }
		}
	}

	/// 回ごとに変えていない回の始まり。最初の回と足した回は、期間の外でも含む。
	private func starts(from: Date, until: Date) -> Set<Date> {
		guard let master else { return [] }
		var starts = Set([master.start.date] + added)
		if let rule { starts.formUnion((try? rule.dates(after: master.start, from: from, until: until)) ?? []) }
		return starts.subtracting(excluded).subtracting(changed.keys)
	}

	/// `span` の間に鳴らす通知。始まった瞬間は含まない。
	func alerts(in span: DateInterval, href: String, list: String, canSnooze: Bool, device: TimeZone) -> [PlannedAlert] {
		func alerts(_ version: Version, _ alarms: [Alarm], start: Date) -> [PlannedAlert] {
			guard !version.isCancelled else { return [] }
			return alarms.compactMap { alarm in alarm.date(start: start, end: version.end(from: start), calendar: .gregorian(version.start.timeZone)).map { ($0, alarm.key) } }.filter { $0.0 > span.start && $0.0 <= span.end }.map { date, key in
				let first = Due(date: start, hasTime: version.start.hasTime, timeZone: device), when = first.text(now: date, device: device)
				return PlannedAlert(kind: .event, href: href, list: list, title: version.title.isEmpty ? "予定" : version.title, body: [when, version.location].filter { !$0.isEmpty }.joined(separator: "\n"), trigger: .time(date), start: start, day: first.day, snoozes: canSnooze ? [.again] : [], alarm: key)
			}
		}
		var found = changed.values.flatMap { alerts($0, $0.alarms, start: $0.start.date) }
		guard let master, !master.alarms.isEmpty else { return found }
		for alarm in master.alarms where alarm.isAbsolute {
			guard let date = alarm.date(start: nil, end: nil, calendar: .gregorian(device)), date > span.start, date <= span.end else { continue }
			// 知らせた後で最初に始まる回を指す。除いた回を指すと、押しても開けない。繰り返しで残りの回がなければ鳴らさない。
			// 回ごとに変えたものも数える。飛ばすと、その回の知らせが次の回のものになる。
			let coming = starts(from: date, until: date.addingTimeInterval(400 * 86400)).map { ($0, master) } + changed.values.filter { !$0.isCancelled }.map { ($0.start.date, $0) }
			if let (start, version) = coming.filter({ $0.0 >= date }).min(by: { $0.0 < $1.0 }) ?? (isRecurring ? nil : coming.max { $0.0 < $1.0 }) { found += alerts(version, [alarm], start: start) }
		}
		let relative = master.alarms.filter { !$0.isAbsolute }, length = Double(master.days) * 86400 + master.seconds
		let reach = relative.map { $0.reach(length: length) }
		guard let before = reach.map(\.before).max(), let after = reach.map(\.after).max() else { return found }
		return found + starts(from: span.start.addingTimeInterval(-after), until: span.end.addingTimeInterval(before)).flatMap { alerts(master, relative, start: $0) }
	}
}

/// RFC 5545 §3.3.6。前なら、どちらも負。
func iCalendarDuration(_ text: String) -> (days: Int, seconds: Int) {
	var days = 0, seconds = 0, number = 0
	for c in text.uppercased() {
		if let digit = c.wholeNumberValue { number = min(number * 10 + digit, 1_000_000); continue }
		switch c {
		case "W": days += number * 7
		case "D": days += number
		case "H": seconds += number * 3600
		case "M": seconds += number * 60
		case "S": seconds += number
		default: break
		}
		number = 0
	}
	return text.hasPrefix("-") ? (-days, -seconds) : (days, seconds)
}
