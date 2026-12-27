import Foundation

/// 通知を出す時刻。予定の始まりからの秒で、前なら負。終日の予定は、その日の 0 時から数える。
public struct EventAlert: Hashable, Sendable {
	public let seconds: Int
	public init(seconds: Int) { self.seconds = seconds }

	private static let hour = 3600, day = 86400
	/// 純正の選択肢(docs/modeling/20 の 4 節)。
	public static func choices(isAllDay: Bool) -> [EventAlert] {
		(isAllDay ? [9 * hour, -15 * hour, -day - 15 * hour, -6 * day - 15 * hour]
			: [0, -300, -600, -900, -1800, -hour, -2 * hour, -day, -2 * day, -7 * day]).map(EventAlert.init)
	}
	static func usual(isAllDay: Bool) -> EventAlert { choices(isAllDay: isAllDay)[0] }

	init?(_ alarm: [TaskDocument.Line]) {
		guard let trigger = alarm.first(where: { $0.name == "TRIGGER" }), trigger.value.uppercased().contains("P"), trigger.parameter("RELATED")?.uppercased() != "END",
			alarm.contains(where: { ["ACTION:DISPLAY", "ACTION:AUDIO"].contains($0.logical.uppercased()) }), !alarm.isPlaceAlarm else { return nil }
		let length = iCalendarDuration(trigger.value)
		seconds = length.days * Self.day + length.seconds
	}

	var alarm: [TaskDocument.Line] {
		let size = abs(seconds), (days, rest) = (size / Self.day, size % Self.day)
		let units = [(rest / 3600, "H"), (rest % 3600 / 60, "M"), (rest % 60, "S")].filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }.joined()
		let text = size == 0 ? "PT0S" : (seconds < 0 ? "-P" : "P") + (days > 0 ? "\(days)D" : "") + (units.isEmpty ? "" : "T" + units)
		let id = UUID().uuidString
		return ["BEGIN:VALARM", "ACTION:DISPLAY", "DESCRIPTION:Reminder", "TRIGGER:\(text)", "UID:\(id)", "X-WR-ALARMUID:\(id)", "END:VALARM"].map { .init($0) }
	}
}

/// 予定の入力画面で編集する内容。仕様は docs/modeling/20 の 4 節。
public struct EventDetails: Equatable, Sendable {
	/// 置き場所のカレンダー。
	public var calendar: String
	/// 改行は入らない。改行だけを打ったなら無視し、貼り付けた文字の中の改行は空白にする。
	public var title: String {
		didSet { if title.contains(where: \.isNewline) { title = title.isReturn(from: oldValue) ? oldValue : title.joinedLines } }
	}
	public var location: String
	public var notes: String
	public var url: String
	public private(set) var start: Due
	/// 終日なら、最後の日。
	public private(set) var end: Due
	/// 終わりが最初の回より前だと、1 回も来ない繰り返しになる。始まりが追い越したら、終わりは始まりの日とみなす。
	/// 元の終わりは残し、始まりを戻せば元に戻る。
	public var rule: RepeatRule? {
		get {
			guard var rule = chosenRule, case .on(let last) = rule.end, last < start.date else { return chosenRule }
			rule.end = .through(start.date, device: start.timeZone)
			return rule
		}
		set { chosenRule = newValue }
	}
	private(set) var chosenRule: RepeatRule?
	public var alerts: [EventAlert]
	/// 終日にする前の時刻。戻したときに使う。
	private var clock: (start: Date, end: Date)?

	public static func == (a: Self, b: Self) -> Bool {
		(a.calendar, a.title, a.location, a.notes, a.url) == (b.calendar, b.title, b.location, b.notes, b.url)
			&& (a.start, a.end, a.chosenRule, a.alerts) == (b.start, b.end, b.chosenRule, b.alerts)
	}

	init(calendar: String, title: String = "", location: String = "", notes: String = "", url: String = "", start: Due, end: Due, rule: RepeatRule? = nil, alerts: [EventAlert] = []) {
		(self.calendar, self.title, self.location, self.notes, self.url) = (calendar, title, location, notes, url)
		(self.start, self.end, chosenRule, self.alerts) = (start, end, rule, alerts)
	}

	public var isAllDay: Bool { !start.hasTime }
	public var hasBlankTitle: Bool { title.allSatisfy(\.isWhitespace) }
	public var endsBeforeStart: Bool { end.date < start.date }

	private func calendar(_ due: Due) -> Calendar { .gregorian(due.timeZone) }

	/// 長さを保って、終わりも動かす。
	public mutating func setStart(_ date: Date) {
		if isAllDay {
			let days = calendar(start).dateComponents([.day], from: start.date, to: end.date).day ?? 0
			start.date = calendar(start).startOfDay(for: date)
			end.date = calendar(start).date(byAdding: .day, value: days, to: start.date) ?? start.date
		} else {
			end.date += date.timeIntervalSince(start.date)
			start.date = date
		}
	}

	/// 始まりより前にもできる。保存するときに断る。
	public mutating func setEnd(_ date: Date) { end.date = isAllDay ? calendar(end).startOfDay(for: date) : date }

	public mutating func setAllDay(_ on: Bool, now: Date, device: TimeZone = .current) {
		guard on != isAllDay else { return }
		let calendar = Calendar.gregorian(device)
		if on {
			clock = (start.date, end.date)
			// 夜の 0 時に終わる予定は、次の日にはかからない。
			let last = end.date > start.date ? end.date.addingTimeInterval(-1) : end.date
			(start, end) = (Due(day: start.date, device: device), Due(day: last, device: device))
		} else {
			let from = clock?.start ?? calendar.nextDate(after: now, matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime) ?? now
			let to = clock?.end ?? from.addingTimeInterval(3600)
			func on(_ day: Date, _ time: Date) -> Date {
				let c = calendar.dateComponents([.hour, .minute], from: time)
				return calendar.date(bySettingHour: c.hour ?? 0, minute: c.minute ?? 0, second: 0, of: day) ?? day
			}
			let begin = on(start.date, from)
			var finish = on(end.date, to)
			// 日をまたぐ予定を、終日の 1 日にしてから戻すと、終わりが前に来る。
			if finish < begin || (finish == begin && to > from) { finish = begin.addingTimeInterval(max(to.timeIntervalSince(from), 0)) }
			(start, end) = (Due(date: begin, hasTime: true, timeZone: device), Due(date: finish, hasTime: true, timeZone: device))
		}
		if !alerts.isEmpty { alerts = [.usual(isAllDay: on)] }
	}

	mutating func setTimes(_ start: Due, _ end: Due) { (self.start, self.end) = (start, end) }

	/// `old` から `new` で変えた項目だけを写す。日時と繰り返しは、回ごとに計算が要るので含まない。
	/// `other` を渡すと、それと違う値(その回だけ別に変えた項目)は残す。
	func adopting(_ new: EventDetails, from old: EventDetails, onlyIfSameAs other: EventDetails? = nil) -> EventDetails {
		var copy = self
		func adopt<Value: Equatable>(_ path: WritableKeyPath<EventDetails, Value>) {
			if new[keyPath: path] != old[keyPath: path], other.map({ $0[keyPath: path] == self[keyPath: path] }) ?? true { copy[keyPath: path] = new[keyPath: path] }
		}
		adopt(\.title); adopt(\.location); adopt(\.notes); adopt(\.url); adopt(\.alerts)
		return copy
	}
}

extension TaskDocument {
	static func newEvent(uid: String, now: Date) -> TaskDocument {
		let stamp = utc(now)
		return TaskDocument("""
		BEGIN:VCALENDAR
		VERSION:2.0
		PRODID:-//gigun-dev//caldav ios//EN
		BEGIN:VEVENT
		UID:\(uid)
		DTSTAMP:\(stamp)
		CREATED:\(stamp)
		LAST-MODIFIED:\(stamp)
		SEQUENCE:0
		TRANSP:OPAQUE
		END:VEVENT
		END:VCALENDAR
		""")
	}

	/// 最初の部品の内容。`start` は、繰り返しのその回の始まり。
	func eventDetails(calendar: String, at start: Date? = nil, rule: RepeatRule? = nil, device: TimeZone) -> EventDetails? {
		guard let version = components("VEVENT").first.flatMap({ CalendarEvent.Version($0, device: device) }) else { return nil }
		var from = version.start
		from.date = start ?? from.date
		var to = Due(date: version.end(from: from.date), hasTime: from.hasTime, timeZone: taskLines(["DTEND"]).first.flatMap { Due($0, device: device) }?.timeZone ?? from.timeZone)
		if !to.hasTime { to.date = Calendar.gregorian(to.timeZone).date(byAdding: .day, value: -1, to: to.date) ?? to.date }
		return EventDetails(
			calendar: calendar, title: version.title, location: version.location, notes: notes, url: value("URL") ?? "", start: from, end: to,
			rule: rule ?? value("RRULE").map { RepeatRule(value: $0, device: device) }, alerts: alarms.compactMap(EventAlert.init)
		)
	}

	/// 変えた項目だけを書き換える。繰り返しの規則は、回の扱いと一緒に決めるのでここでは触らない。
	mutating func apply(_ new: EventDetails, from old: EventDetails, now: Date) {
		if !new.hasBlankTitle, !sameBytes(new.title, old.title) { setTitle(new.title, now: now) }
		if !sameBytes(new.notes, old.notes) { setNotes(new.notes, now: now) }
		if !sameBytes(new.location, old.location) {
			setText("LOCATION", new.location)
			// 前の場所の地図を残すと、名前と違う所を指す。
			replace(["X-APPLE-STRUCTURED-LOCATION", "GEO"], with: [])
		}
		if !sameBytes(new.url, old.url) {
			let url = new.url.filter { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
			replace(["URL"], with: url.isEmpty ? [] : [Line("URL;VALUE=URI:\(url)")])
		}
		if new.alerts != old.alerts { setAlerts(new.alerts) }
		if new.start != old.start || new.end != old.end { setTimes(new.start, new.end) }
		touch(now)
	}

	mutating func setTimes(_ start: Due, _ end: Due) {
		let old = (taskLines(["DTSTART"]).first, taskLines(["DTEND"]).first)
		let before = old.0.flatMap { Due($0, device: start.timeZone) }
		var last = end
		// 終日の終わりは、最後の日の次の日を書く(RFC 5545 §3.6.1)。
		if !end.hasTime { last.date = Calendar.gregorian(end.timeZone).date(byAdding: .day, value: 1, to: end.date) ?? end.date }
		replace(["DTSTART"], with: [start.line("DTSTART", like: old.0)])
		// 日数で書いた長さは、夏時間の切り替わる日には 24 時間にならない(RFC 5545 §3.8.5.3)。長さが同じなら、書き方を残す。
		let keepsDuration = old.1 == nil && !taskLines(["DURATION"]).isEmpty && before?.hasTime == start.hasTime && end.timeZone == start.timeZone
			&& components("VEVENT").first.flatMap { CalendarEvent.Version($0, device: start.timeZone) }?.end(from: start.date) == last.date
		if !keepsDuration { replace(["DTEND", "DURATION"], with: [last.line("DTEND", like: old.1 ?? old.0)]) }
		if let before, before.date != start.date {
			removeSnoozes()
			shiftAlarms(by: start.date.timeIntervalSince(before.date))
		}
	}

	/// 画面で扱えない通知(場所、メール、終わりから数えるもの)には触らない。
	private mutating func setAlerts(_ new: [EventAlert]) {
		let before = self
		var wanted = new
		var kept = alarms.filter { alarm in
			guard let alert = EventAlert(alarm) else { return new.isEmpty || !alarm.contains { $0.logical.uppercased() == "ACTION:NONE" } }
			guard let i = wanted.firstIndex(of: alert) else { return false }
			wanted.remove(at: i)
			return true
		}
		kept += wanted.map(\.alarm)
		setAlarms(kept)
		removeOrphanSnoozes(from: [before])
	}
}

extension Due {
	/// 時間帯が同じなら、`old` の書き方(時間帯なし、知らない名前の時間帯)を保つ。
	/// 変えると、同じ予定の中の繰り返しの終わりや除いた回と、書き方が食い違う。
	fileprivate func line(_ name: String, like old: TaskDocument.Line?) -> TaskDocument.Line {
		guard let old, let known = Due(old, device: timeZone), known.hasTime == hasTime, known.timeZone == timeZone else { return line(name) }
		return old.renamed(name).replacingValue(value(at: date, utc: old.value.hasSuffix("Z")))
	}
}
