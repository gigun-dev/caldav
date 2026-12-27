import Foundation

/// 詳細画面で編集する内容。仕様は docs/modeling/18。
public struct TaskDetails: Equatable, Sendable {
	/// 改行は入らない。改行だけを打ったなら無視し、貼り付けた文字の中の改行は空白にする。
	public var title: String {
		didSet { if title.contains(where: \.isNewline) { title = title.isReturn(from: oldValue) ? oldValue : title.joinedLines } }
	}
	public var notes: String
	public var priority: Priority
	/// nil にすると、繰り返しも一緒になくなる。終了日より後ろへ動かすと、終了日も付いてくる。
	public var due: Due? {
		didSet {
			if due == nil { rule = nil }
			keepEndAfterDue()
		}
	}
	public var rule: RepeatRule? { didSet { keepEndAfterDue() } }
	/// 日時とは別に鳴る。両方を付けてもよい。
	public var place: PlaceAlert?
	/// 回ごとに別の内容を持つ繰り返しは、日時を変えるとその回との対応が崩れるので変えない。
	public let canEditSchedule: Bool

	/// 終わりが最初の回より前だと、1 回も来ない繰り返しになる。
	private mutating func keepEndAfterDue() {
		if let due, case .on(let end) = rule?.end, end < due.date { rule?.end = .on(due.date) }
	}

	public var hasBlankTitle: Bool { title.allSatisfy(\.isWhitespace) }

	/// 時刻を付ける。既定は次の正時で、日付が今日のまま日をまたぐなら翌日にする。
	public mutating func addTime(now: Date, device: TimeZone = .current) {
		let calendar = Calendar.gregorian(device)
		guard let next = calendar.nextDate(after: now, matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime) else { return }
		let day = due?.date ?? now
		let date = calendar.isDate(day, inSameDayAs: now) ? next
			: calendar.date(bySettingHour: calendar.component(.hour, from: next), minute: 0, second: 0, of: day) ?? next
		due = Due(date: date, hasTime: true, timeZone: device)
	}

	/// 日付は、画面に出ていたもの(期日の時間帯での日付)を残す。
	public mutating func removeTime(device: TimeZone = .current) {
		guard let due else { return }
		move(to: Due(day: due.date.keepingClock(from: due.timeZone, to: device), device: device))
	}

	/// 時計の数字はそのままで、どこの時刻かだけを変える。純正と同じ。
	public mutating func setTimeZone(_ zone: TimeZone) {
		guard let due, due.hasTime else { return }
		move(to: Due(date: due.date.keepingClock(from: due.timeZone, to: zone), hasTime: true, timeZone: zone))
	}

	/// 終わりも同じだけ動かす。そのままだと、時差の分だけ早く終わり、最後の回が消えることがある。
	private mutating func move(to new: Due) {
		let (old, end) = (due, rule?.end)
		due = new
		if let old, case .on(let date) = end { rule?.end = .on(date.keepingClock(from: old.timeZone, to: new.timeZone)) }
	}
}

public enum Priority: CaseIterable, Sendable {
	case none, low, medium, high

	/// 純正は 1・5・9 だけを書く。間の値は RFC 5545 §3.8.1.9 の 3 段階に従って読む。
	init(value: Int) {
		self = switch value {
		case 1 ... 4: .high
		case 5: .medium
		case 6 ... 9: .low
		default: .none
		}
	}

	var value: Int? {
		switch self {
		case .none: nil
		case .low: 9
		case .medium: 5
		case .high: 1
		}
	}
}

public struct Due: Equatable, Sendable {
	/// 日付だけなら、その日の 0 時(端末の時間帯)。
	public var date: Date
	public let hasTime: Bool
	/// サーバーに書くときの時間帯。他の時間帯で決めた期日を、時刻だけ直しても元の時間帯のまま残す。
	public let timeZone: TimeZone

	public init(date: Date, hasTime: Bool, timeZone: TimeZone) {
		(self.date, self.hasTime, self.timeZone) = (date, hasTime, timeZone)
	}

	public init(day: Date, device: TimeZone = .current) {
		self.init(date: Calendar.gregorian(device).startOfDay(for: day), hasTime: false, timeZone: device)
	}

	init?(_ line: TaskDocument.Line, device: TimeZone) {
		let value = line.value
		// 名前からも定義からも分からなければ、端末の時間帯とみなす。
		let zone = value.hasSuffix("Z") ? .gmt : line.timeZone ?? line.timeZoneID.flatMap(TimeZone.init(tzid:)) ?? device
		guard let date = Calendar.gregorian(zone).date(iCalendar: value) else { return nil }
		self.init(date: date, hasTime: value.count > 8, timeZone: zone)
	}

	/// 日付だけなら、その日付。
	var day: String? { hasTime ? nil : Calendar.gregorian(timeZone).iCalendarDay(date) }

	func line(_ name: String) -> TaskDocument.Line {
		let calendar = Calendar.gregorian(timeZone)
		if !hasTime { return .init("\(name);VALUE=DATE:\(calendar.iCalendarDay(date))") }
		if timeZone.isUTC { return .init("\(name):\(TaskDocument.utc(date))") }
		return .init("\(name);TZID=\(timeZone.identifier):\(calendar.iCalendarTime(date))")
	}

	public func isOverdue(now: Date, device: TimeZone = .current) -> Bool {
		date < (hasTime ? now : Calendar.gregorian(device).startOfDay(for: now))
	}
}

/// 繰り返しの規則。画面で選べない規則も、変えない限りそのまま残す。
public struct RepeatRule: Equatable, Sendable {
	public enum End: Equatable, Sendable {
		case never
		/// この瞬間の回まで。
		case on(Date)
		case count(Int)

		/// 選んだ日の回まで。純正は「選んだ瞬間」を書くので、当日の回が外れることがある。その日の終わりにして、必ず含める。
		public static func through(_ day: Date, device: TimeZone = .current) -> End {
			.on((Calendar.gregorian(device).dateInterval(of: .day, for: day)?.end ?? day).addingTimeInterval(-1))
		}
	}

	public enum Preset: String, CaseIterable, Sendable {
		case daily = "FREQ=DAILY"
		case weekdays = "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR"
		case weekends = "FREQ=WEEKLY;BYDAY=SU,SA"
		case weekly = "FREQ=WEEKLY"
		case biweekly = "FREQ=WEEKLY;INTERVAL=2"
		case monthly = "FREQ=MONTHLY"
		case every3Months = "FREQ=MONTHLY;INTERVAL=3"
		case every6Months = "FREQ=MONTHLY;INTERVAL=6"
		case yearly = "FREQ=YEARLY"
	}

	/// 終わり方を除いた、`FREQ=WEEKLY` のような部分の並び。
	private let parts: [String]
	public var end: End

	public init(_ preset: Preset, end: End = .never) {
		(parts, self.end) = (preset.rawValue.components(separatedBy: ";"), end)
	}

	init(value: String, device: TimeZone) {
		var parts: [String] = [], end = End.never
		for part in value.uppercased().split(separator: ";").map(String.init) {
			if part.hasPrefix("COUNT="), let count = Int(part.dropFirst(6)), count > 0 { end = .count(count) }
			else if part.hasPrefix("UNTIL="), let date = Calendar.gregorian(part.hasSuffix("Z") ? .gmt : device).date(iCalendar: String(part.dropFirst(6))) {
				end = part.count == "UNTIL=20261225".count ? .through(date, device: device) : .on(date)
			}
			// FREQ は先頭に書く(RFC 5545 §3.3.10)。受け取った規則がそうとは限らない。
			else if part.hasPrefix("FREQ=") { parts.insert(part, at: 0) }
			else { parts.append(part) }
		}
		(self.parts, self.end) = (parts, end)
	}

	/// 比べるための形。省略と同じ意味の値を除き、曜日の順番を揃える。
	private static func normalize(_ parts: [String]) -> Set<String> {
		Set(parts.filter { $0 != "INTERVAL=1" && !$0.hasPrefix("WKST=") }.map { part in
			part.hasPrefix("BYDAY=") ? "BYDAY=" + part.dropFirst(6).split(separator: ",").sorted().joined(separator: ",") : part
		})
	}

	public var preset: Preset? {
		let mine = Self.normalize(parts)
		return Preset.allCases.first { Self.normalize($0.rawValue.components(separatedBy: ";")) == mine }
	}

	subscript(_ name: String) -> String? {
		parts.first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
	}

	/// 始まりの日を動かしたとき、元の日を指していた曜日や日付も動かす。動かさないと、始まりだけが規則から外れる。
	/// いくつも選んだ規則(平日など)は、どれを動かすのか決められないので変えない。
	func moved(from old: Date, to new: Date, in calendar: Calendar) -> RepeatRule {
		let names = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
		func fields(_ date: Date) -> (weekday: String, day: Int, month: Int, isLast: Bool, inLastWeek: Bool) {
			let c = calendar.dateComponents([.weekday, .day, .month], from: date), day = c.day ?? 1
			let length = calendar.range(of: .day, in: .month, for: date)?.count ?? 31
			return (names[(c.weekday ?? 1) - 1], day, c.month ?? 1, day == length, day > length - 7)
		}
		let (a, b) = (fields(old), fields(new))
		guard a.weekday != b.weekday || a.day != b.day || a.month != b.month else { return self }
		let parts = parts.map { part -> String in
			switch part {
			case "BYDAY=\(a.weekday)": return "BYDAY=\(b.weekday)"
			case "BYDAY=\((a.day - 1) / 7 + 1)\(a.weekday)": return "BYDAY=\((b.day - 1) / 7 + 1)\(b.weekday)"
			case "BYDAY=-1\(a.weekday)" where a.inLastWeek: return b.inLastWeek ? "BYDAY=-1\(b.weekday)" : "BYDAY=\((b.day - 1) / 7 + 1)\(b.weekday)"
			case "BYMONTHDAY=\(a.day)": return "BYMONTHDAY=\(b.day)"
			case "BYMONTHDAY=-1" where a.isLast: return b.isLast ? part : "BYMONTHDAY=\(b.day)"
			case "BYMONTH=\(a.month)": return "BYMONTH=\(b.month)"
			default: return part
			}
		}
		return RepeatRule(parts: parts, end: end)
	}

	init(parts: [String], end: End) { (self.parts, self.end) = (parts, end) }

	var names: Set<String> { Set(parts.map { String($0.prefix { $0 != "=" }) }) }

	/// 終わりは期日と同じ型で書く(RFC 5545 §3.3.10)。
	func value(for due: Due, isFloating: Bool = false) -> String {
		let calendar = Calendar.gregorian(due.timeZone)
		let last: [String] = switch end {
		case .never: []
		case .count(let count): ["COUNT=\(count)"]
		case .on(let date) where !due.hasTime: ["UNTIL=\(calendar.iCalendarDay(date))"]
		case .on(let date) where isFloating: ["UNTIL=" + calendar.iCalendarTime(date)]
		case .on(let date): ["UNTIL=" + TaskDocument.utc(date)]
		}
		return (parts + last).joined(separator: ";")
	}
}

// MARK: - 文書との読み書き

extension TaskDocument {
	public func details(device: TimeZone = .current) -> TaskDetails {
		let due = taskLines(["DUE"]).first.flatMap { Due($0, device: device) }
		return TaskDetails(
			title: title, notes: notes, priority: Priority(value: value("PRIORITY").flatMap { Int($0) } ?? 0), due: due,
			rule: due == nil ? nil : value("RRULE").map { RepeatRule(value: $0, device: device) }, place: placeAlert, canEditSchedule: count <= 1
		)
	}

	/// 変えた項目だけを書き換える。
	mutating func apply(_ new: TaskDetails, now: Date, device: TimeZone = .current) {
		let old = details(device: device)
		if !new.hasBlankTitle { setTitle(new.title, now: now) }
		setNotes(new.notes, now: now)
		if new.priority != old.priority {
			replace(["PRIORITY"], with: new.priority.value.map { [Line("PRIORITY:\($0)")] } ?? [])
			touch(now)
		}
		if old.canEditSchedule, new.due != old.due || new.rule != old.rule {
			setSchedule(new, from: old, device: device)
			touch(now)
		}
		if new.place != old.place {
			setPlaceAlert(new.place)
			touch(now)
		}
	}

	private mutating func setSchedule(_ new: TaskDetails, from old: TaskDetails, device: TimeZone) {
		// 純正と同じく、開始と期日を同じ値にする。繰り返しの起点は開始なので、必ず一緒に動かす(docs/modeling/06)。
		replace(["DTSTART", "DUE", "DURATION"], with: new.due.map { [$0.line("DTSTART"), $0.line("DUE")] } ?? [])
		if let due = new.due, due.hasTime, !due.timeZone.isUTC { addTimeZone(due.timeZone, around: due.date) }
		replace(["RRULE"], with: new.due.flatMap { due in new.rule.map { [Line("RRULE:" + $0.value(for: due))] } } ?? [])
		if new.due == nil || (new.rule == nil && old.rule != nil) { replace(["RDATE", "EXDATE"], with: []) }
		if new.due != old.due {
			if let before = old.due, let after = new.due { moveExceptions(from: before, to: after, device: device) }
			replace(["X-APPLE-ALTERNATIVE-DUE-DATE-FOR-CALENDAR"], with: [])
			moveAlarm(from: old.due, to: new.due)
		}
	}

	/// 除く回と足す回(EXDATE、RDATE)は、回の日時と一致して初めて効く。日にちはそのままで、時刻と書き方を期日に揃える。
	private mutating func moveExceptions(from old: Due, to new: Due, device: TimeZone) {
		let (before, after) = (Calendar.gregorian(old.timeZone), Calendar.gregorian(new.hasTime ? new.timeZone : device))
		let clock: Set<Calendar.Component> = [.hour, .minute, .second]
		for name in ["EXDATE", "RDATE"] {
			var moved: [Line] = []
			for line in taskLines([name]) {
				let dates = line.value.split(separator: ",").map { Due(line.replacingValue(String($0)), device: device) }
				guard !dates.contains(where: { $0 == nil }) else { moved.append(line); continue }
				for case let date? in dates {
					// 期日と違う時刻に足した回は、型が変わらない限り動かさない。
					let follows = date.hasTime != new.hasTime || before.dateComponents(clock, from: date.date) == before.dateComponents(clock, from: old.date)
					var parts = (date.hasTime ? before : Calendar.gregorian(date.timeZone)).dateComponents([.year, .month, .day], from: date.date)
					let time = after.dateComponents(clock, from: new.date)
					(parts.hour, parts.minute, parts.second) = (time.hour, time.minute, time.second)
					guard follows, let target = after.date(from: parts) else { moved.append(date.line(name)); continue }
					moved.append(Due(date: target, hasTime: new.hasTime, timeZone: after.timeZone).line(name))
				}
			}
			replace([name], with: moved)
		}
	}

	/// 期日と同じ時刻の通知を、期日に合わせて動かす。場所の通知や、別の時刻に付けた通知には触らない。
	private mutating func moveAlarm(from old: Due?, to new: Due?) {
		removeSnoozes()
		func trigger(_ due: Due?) -> String? { due.flatMap { $0.hasTime ? Self.utc($0.date) : nil } }
		var alarms = alarms
		// 同じ通知が重なっていることがあるので、すべて動かす(docs/modeling/06)。
		let atDue = alarms.indices.filter { i in
			alarms[i].contains { $0.name == "TRIGGER" && $0.value == trigger(old) } && !alarms[i].isPlaceAlarm
		}
		if let time = trigger(new) {
			let line = Line("TRIGGER;VALUE=DATE-TIME:\(time)")
			// 前の時刻で「確認済み」になった印を残すと、新しい時刻に鳴らない。
			for i in atDue {
				alarms[i] = alarms[i].filter { $0.name != "ACKNOWLEDGED" }.map { $0.name == "TRIGGER" ? line : $0 }
			}
			if atDue.isEmpty, old?.hasTime != true {
				let id = UUID().uuidString
				alarms.append(["BEGIN:VALARM", "ACTION:DISPLAY", "DESCRIPTION:Reminder", line.logical, "UID:\(id)", "X-WR-ALARMUID:\(id)", "END:VALARM"].map { Line($0) })
			}
		} else {
			for i in atDue.reversed() { alarms.remove(at: i) }
		}
		// 期日からの長さで決まる通知は、期日がないと時刻を決められない(RFC 5545 §3.8.6.3)。
		if new == nil { alarms.removeAll { !$0.isPlaceAlarm && $0.contains { $0.name == "TRIGGER" && $0.value.contains("P") } } }
		setAlarms(alarms)
	}
}

// MARK: - 日時の書き方

extension Date {
	/// 別の時間帯で、時計に同じ数字が出る瞬間。
	func keepingClock(from old: TimeZone, to new: TimeZone) -> Date {
		let clock = Calendar.gregorian(old).dateComponents([.year, .month, .day, .hour, .minute, .second], from: self)
		return Calendar.gregorian(new).date(from: clock) ?? self
	}
}

extension Calendar {
	static func gregorian(_ zone: TimeZone) -> Calendar {
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = zone
		return calendar
	}

	/// `20261225` か `20261225T170000`。末尾の `Z` は、呼ぶ側が時間帯を UTC にして表す。
	func date(iCalendar text: String) -> Date? {
		let digits = text.utf8.filter { $0 != UInt8(ascii: "T") && $0 != UInt8(ascii: "Z") }.map { Int($0) - 48 }
		guard digits.count == 8 || digits.count == 14, digits.allSatisfy((0 ... 9).contains) else { return nil }
		func number(_ range: Range<Int>) -> Int { range.upperBound > digits.count ? 0 : digits[range].reduce(0) { $0 * 10 + $1 } }
		return date(from: DateComponents(
			year: number(0 ..< 4), month: number(4 ..< 6), day: number(6 ..< 8), hour: number(8 ..< 10), minute: number(10 ..< 12), second: number(12 ..< 14)
		))
	}

	func iCalendarDay(_ date: Date) -> String {
		let c = dateComponents([.year, .month, .day], from: date)
		return padded(c.year, 4) + padded(c.month, 2) + padded(c.day, 2)
	}

	func iCalendarTime(_ date: Date) -> String {
		let c = dateComponents([.hour, .minute, .second], from: date)
		return iCalendarDay(date) + "T" + padded(c.hour, 2) + padded(c.minute, 2) + padded(c.second, 2)
	}
}

func padded(_ number: Int?, _ width: Int) -> String {
	let text = String(number ?? 0)
	return String(repeating: "0", count: max(0, width - text.count)) + text
}

extension String {
	/// 改行 1 つが、挿入されたか、選んだ文字と置き換わっただけか。
	func isReturn(from old: String) -> Bool {
		let parts = split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
		return parts.count == 2 && old.hasPrefix(parts[0]) && old.hasSuffix(parts[1]) && parts[0].count + parts[1].count <= old.count
	}

	var joinedLines: String { String(map { $0.isNewline ? " " : $0 }) }
}

extension TimeZone {
	var isUTC: Bool { ["GMT", "UTC", "Etc/UTC", "Etc/GMT"].contains(identifier) }
}
