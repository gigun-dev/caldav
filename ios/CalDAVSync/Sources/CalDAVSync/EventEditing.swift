import Foundation

/// 繰り返しの予定を変えるとき、どの回までを変えるか。
public enum EventScope: Sendable { case this, following }

/// 保存先へ一度に書く内容。
public struct EventChange: Sendable {
	struct New: Sendable { let list: String, text: String, href: String }

	/// 元の予定。`edited` の nil は削除。`base` は、開いたときの全文。
	var original: (href: String, list: String, base: String, edited: String?)?
	var created: [New] = []

	/// 変えた後の予定がある所。
	var href: String? { created.first?.href ?? original?.href }
}

/// 開いている予定と、その編集。仕様は docs/modeling/20 の 4〜6 節。
public struct EventDraft: Sendable, Identifiable {
	public let id = UUID()
	public let original: EventDetails
	public var details: EventDetails
	/// 新しい予定なら nil。
	public let occurrence: EventOccurrence?
	/// 「今後の予定」を変えられるか。計算できない繰り返しの途中の回では、残りの回を分けられない。
	public let canChangeSeries: Bool
	private let base: String
	private let device: TimeZone

	public var isNew: Bool { occurrence == nil }
	public var isRecurring: Bool { occurrence?.isRecurring ?? false }
	public var hasChanges: Bool { details != original }

	/// 今日なら次の正時から、ほかの日なら今と同じ時の 0 分から、1 時間。純正と同じ(docs/modeling/20 の 4 節)。
	public init(on day: Date, in list: String, now: Date, device: TimeZone = .current) {
		let calendar = Calendar.gregorian(device)
		let next = calendar.nextDate(after: now, matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime) ?? now
		let start = calendar.isDate(day, inSameDayAs: now) ? next : calendar.date(bySettingHour: calendar.component(.hour, from: now), minute: 0, second: 0, of: day) ?? next
		self.init(from: start, to: start.addingTimeInterval(3600), in: list, device: device)
	}

	init(from start: Date, to end: Date, in list: String, device: TimeZone) {
		original = EventDetails(calendar: list, start: Due(date: start, hasTime: true, timeZone: device), end: Due(date: end, hasTime: true, timeZone: device))
		(details, occurrence, canChangeSeries, base, self.device) = (original, nil, true, "", device)
	}

	init?(_ occurrence: EventOccurrence, text: String, device: TimeZone) {
		let parts = EventParts(text, device: device), key = occurrence.key
		guard let event = CalendarEvent(text, device: device), let shown = parts.index(of: key) ?? parts.master,
			let details = parts.events[shown].eventDetails(calendar: occurrence.list, at: occurrence.start, rule: parts.rule, device: device) else { return nil }
		(original, self.details, self.occurrence, base, self.device) = (details, details, occurrence, text, device)
		// 日付を足した回(RDATE)は規則に合わないので、そこから規則を始め直せない。
		canChangeSeries = event.master.map { $0.start.date == key || (!event.isIncomplete && (event.rule == nil || !event.added.contains(key))) } ?? false
	}

	/// 時間軸で動かした日時にする。
	public mutating func move(to drag: EventDrag) {
		details.setStart(drag.start)
		details.setEnd(drag.end)
	}

	/// 保存するときに選んでもらう範囲。空なら、選ばずに保存する。
	public var saveScopes: [EventScope] {
		guard isRecurring else { return [] }
		guard canChangeSeries else { return [.this] }
		// 終日かどうかも、純正はその回だけを変えさせない。
		let changesAll = details.chosenRule != original.chosenRule || details.calendar != original.calendar || details.isAllDay != original.isAllDay
		return changesAll ? [.following] : [.this, .following]
	}

	public var deleteScopes: [EventScope] { !isRecurring ? [] : canChangeSeries ? [.this, .following] : [.this] }

	// MARK: 保存する内容

	func saving(_ scope: EventScope, now: Date) -> EventChange {
		guard let occurrence else {
			let uid = UUID().uuidString
			var parts = EventParts(TaskDocument.newEvent(uid: uid, now: now).text, device: device)
			parts.events[0].apply(details, from: EventDetails(calendar: "", start: details.start, end: details.end), now: now)
			parts.events[0].setTimes(details.start, details.end)
			parts.setRule(details.rule)
			return EventChange(created: [new(parts, uid: uid)])
		}
		var parts = EventParts(base, device: device)
		if isRecurring, scope == .this {
			parts.changeOne(occurrence.key, to: details, from: original, now: now)
			return change(parts)
		}
		let moves = details.calendar != original.calendar
		var rest: EventParts?
		if isRecurring, let split = parts.split(at: occurrence.key, now: now) { (rest, parts) = (split.before, split.after) }
		parts.changeAll(from: occurrence.key, to: details, from: original, now: now)
		guard rest != nil || moves else { return change(parts) }

		// 置き場所を移すときも、番号を変える。同じ番号のままだと、送る前に元のカレンダーへ戻したとき、削除を待つ元の項目と名前がぶつかる。
		let uid = UUID().uuidString
		parts.renew(uid: uid, now: now)
		return EventChange(original: (occurrence.href, occurrence.list, base, rest.flatMap(remaining)), created: [new(parts, uid: uid)])
	}

	func deleting(_ scope: EventScope, now: Date) -> EventChange {
		guard let occurrence else { return EventChange() }
		var parts = EventParts(base, device: device), edited: String?
		if isRecurring, scope == .this {
			parts.removeOne(occurrence.key, now: now)
			edited = remaining(parts)
		} else if isRecurring, let split = parts.split(at: occurrence.key, now: now) {
			edited = remaining(split.before)
		}
		return EventChange(original: (occurrence.href, occurrence.list, base, edited))
	}

	private func change(_ parts: EventParts) -> EventChange {
		guard let occurrence else { return EventChange() }
		return EventChange(original: (occurrence.href, occurrence.list, base, parts.text))
	}

	private func new(_ parts: EventParts, uid: String) -> EventChange.New {
		.init(list: details.calendar, text: parts.text, href: details.calendar + uid + ".ics")
	}

	/// 出す回が残っていなければ nil(資源ごと消す)。空の予定を残すと、どの画面にも出ないまま溜まる。
	private func remaining(_ parts: EventParts) -> String? {
		CalendarEvent(parts.text, device: device).map(\.isEmpty) ?? true ? nil : parts.text
	}
}

/// 知らせた回の通知を後にした内容。その回がもうなければ nil。
func snoozing(_ text: String, _ target: AlertTarget, _ choice: Snooze, now: Date, device: TimeZone) -> String? {
	guard let start = target.start, let event = CalendarEvent(text, device: device),
		let shown = event.occurrences(in: DateInterval(start: start, duration: 1), href: target.href, list: target.list).first(where: { $0.start == start }) else { return nil }
	var parts = EventParts(text, device: device)
	parts.snooze(shown.key, isRecurring: event.isRecurring, alarm: target.alarm, until: choice.date(now: now, due: Due(date: start, hasTime: true, timeZone: device), device: device), now: now)
	return parts.text
}

/// 1 つの資源を、予定の部品ごとに分けたもの。回ごとの変更は、同じ資源の別の部品になる(RFC 5545 §3.8.4.4)。
private struct EventParts {
	typealias Line = TaskDocument.Line

	private var shell: [Line] = []
	/// 予定の部品があった位置。
	private var position: Int?
	var events: [TaskDocument] = []
	let device: TimeZone

	init(_ text: String, device: TimeZone) {
		self.device = device
		var current: [Line]?
		for line in TaskDocument(text).lines {
			let marker = line.logical.uppercased()
			if marker == "BEGIN:VEVENT" { (current, position) = ([], position ?? shell.count) }
			if current != nil { current?.append(line) } else { shell.append(line) }
			if marker == "END:VEVENT", let lines = current { events.append(TaskDocument(lines: lines)); current = nil }
		}
	}

	var text: String {
		var lines = shell
		lines.insert(contentsOf: events.flatMap(\.lines), at: position ?? max(shell.count - 1, 0))
		var document = TaskDocument(lines: lines)
		for due in events.flatMap({ $0.taskLines(["DTSTART", "DTEND"]) }).compactMap({ Due($0, device: device) }) where due.hasTime && !due.timeZone.isUTC {
			// 届いた文書の知らない名前や、時間帯のない日時に、使わない定義を足さない。
			if lines.contains(where: { $0.timeZoneID == due.timeZone.identifier }) { document.addTimeZone(due.timeZone, around: due.date) }
		}
		return document.text
	}

	/// 元の予定。回ごとの変更だけが届いた資源にはない。
	var master: Int? { events.firstIndex { $0.value("RECURRENCE-ID") == nil } }
	var rule: RepeatRule? { master.flatMap { events[$0].value("RRULE") }.map { RepeatRule(value: $0, device: device) } }

	private func key(_ event: TaskDocument) -> Date? { event.taskLines(["RECURRENCE-ID"]).first.flatMap { Due($0, device: device)?.date } }
	func index(of key: Date) -> Int? { events.firstIndex { self.key($0) == key } }

	/// 元の予定の開始と同じ書き方の日時。書き方が違うと、どの回のことか分からないクライアントがある。
	private func line(_ name: String, at date: Date) -> Line? {
		guard let master, let line = events[master].taskLines(["DTSTART"]).first, let start = Due(line, device: device) else { return nil }
		return line.renamed(name).replacingValue(start.value(at: date, utc: line.value.hasSuffix("Z")))
	}

	/// 期間(PERIOD)で足した回など、読めない日時を含む行は nil。
	private func dates(in line: Line) -> [Date]? {
		let values = line.value.split(separator: ",")
		let dates = values.compactMap { $0.contains("/") ? nil : Due(line.replacingValue(String($0)), device: device)?.date }
		return dates.count == values.count ? dates : nil
	}

	private func dates(_ name: String) -> [Date] { master.map { events[$0].taskLines([name]).compactMap(dates(in:)).joined() }.map(Array.init) ?? [] }

	/// 読めない行は、そのまま残す。
	private mutating func setDates(_ name: String, _ dates: [Date]) {
		guard let master else { return }
		let unread = events[master].taskLines([name]).filter { self.dates(in: $0) == nil }
		events[master].replace([name], with: unread + dates.compactMap { line(name, at: $0) })
	}

	/// 終わりは、書いてある開始と同じ型にする。開始に時間帯がなければ、終わりにも付けない(RFC 5545 §3.3.10)。
	mutating func setRule(_ rule: RepeatRule?) {
		guard let master, let line = events[master].taskLines(["DTSTART"]).first, let start = Due(line, device: device) else { return }
		let isFloating = start.hasTime && line.parameter("TZID") == nil && !line.value.hasSuffix("Z")
		events[master].replace(["RRULE"], with: rule.map { [Line("RRULE:" + $0.value(for: start, isFloating: isFloating))] } ?? [])
	}

	private mutating func raiseSequence() {
		guard let master else { return }
		events[master].replace(["SEQUENCE"], with: [Line("SEQUENCE:\((events[master].sequence ?? 0) + 1)")])
	}

	/// 元の予定を `key` の回から始める。長さは変えない。
	private mutating func start(at key: Date) {
		guard let master, let first = events[master].eventDetails(calendar: "", device: device), first.start.date != key,
			let moved = events[master].eventDetails(calendar: "", at: key, device: device) else { return }
		events[master].setTimes(moved.start, moved.end)
	}

	// MARK: 1 回だけ

	mutating func changeOne(_ key: Date, to new: EventDetails, from old: EventDetails, now: Date) {
		if let index = index(of: key) { events[index].apply(new, from: old, now: now); return }
		guard var event = detached(key) else { return }
		event.renewAlarmIDs()
		event.apply(new, from: old, now: now)
		events.append(event)
	}

	/// 元の予定から、`key` の回だけを写したもの。
	private func detached(_ key: Date) -> TaskDocument? {
		guard let master, let id = line("RECURRENCE-ID", at: key) else { return nil }
		var one = self
		one.start(at: key)
		var event = one.events[master]
		event.replace(["RRULE", "RDATE", "EXDATE", "EXRULE"], with: [])
		event.replace(["RECURRENCE-ID"], with: [id])
		// 日時で決めた通知は、繰り返しても 1 度しか鳴らない。写すと、元の予定の分と合わせて 2 度鳴る。
		event.setAlarms(events[master].alarms.filter { !ringsOnce($0) })
		return event
	}

	/// 通知を後にする。純正と同じく、繰り返しならその回だけを別にする。元の予定に足すと、ほかの回の通知と見分けられない。
	mutating func snooze(_ key: Date, isRecurring: Bool, alarm: String?, until date: Date, now: Date) {
		guard isRecurring else {
			if let target = index(of: key) ?? master { events[target].snooze(alarm: alarm, until: date, now: now) }
			return
		}
		if index(of: key) == nil, let event = detached(key) { events.append(event) }
		guard let target = index(of: key) else { return }
		// もう一度後にするときは、元の通知までたどる。
		var original = events[target].alarms.first { $0.alarmKey == alarm }?.snoozedID ?? alarm
		// 日時で決めた通知は元の予定にあり、ほかの端末もそこを見て止める。後で知らせる通知は、その回に足す。
		if let master, let i = events[master].alarms.firstIndex(where: { $0.alarmKey == original && ringsOnce($0) }) {
			var alarms = events[master].alarms
			if alarms[i].alarmID == nil { alarms[i].insert(Line("UID:\(UUID().uuidString)"), at: 1) }
			alarms[i].acknowledge(now)
			original = alarms[i].alarmID
			events[master].setAlarms(alarms)
			events[master].touch(now)
		}
		events[target].snooze(alarm: original, until: date, now: now)
	}

	private func ringsOnce(_ alarm: [Line]) -> Bool { Alarm(alarm, device: device)?.isAbsolute == true }

	mutating func removeOne(_ key: Date, now: Date) {
		events = events.filter { self.key($0) != key }
		guard let master, let line = line("EXDATE", at: key) else { return }
		events[master].replace(["EXDATE"], with: events[master].taskLines(["EXDATE"]) + [line])
		events[master].touch(now)
	}

	// MARK: 今後のすべて

	/// `key` の回の前と後ろに分ける。最初の回なら、前がないので nil。
	func split(at key: Date, now: Date) -> (before: EventParts, after: EventParts)? {
		guard let master, let start = events[master].taskLines(["DTSTART"]).first.flatMap({ Due($0, device: device) }), start.date < key else { return nil }
		var before = self, after = self
		// 前後が元は 1 つだった印。純正と同じ書き方(docs/modeling/20 の 6 節)。
		let mark = "RELATED-TO;RELTYPE=X-CALENDARSERVER-RECURRENCE-SET"
		let links = events[master].taskLines(["RELATED-TO"])
		if !links.contains(where: { $0.logical.uppercased().hasPrefix(mark + ":") }) {
			let link = Line("\(mark):\(UUID().uuidString)")
			before.events[master].replace(["RELATED-TO"], with: links + [link])
			after.events[master].replace(["RELATED-TO"], with: links + [link])
		}
		if let rule {
			let earlier = [start.date] + ((try? rule.dates(after: start, from: start.date, until: key.addingTimeInterval(-1))) ?? [])
			var (first, second) = (rule, rule)
			let dayEnd = Calendar.gregorian(start.timeZone).dateInterval(of: .day, for: earlier.last ?? start.date)?.end ?? key
			// 1 日に何度も来る繰り返しでは、日の終わりまでにすると、分けた回も含んでしまう。
			first.end = .on(min(dayEnd, key).addingTimeInterval(-1))
			if case .count(let count) = rule.end { second.end = .count(max(count - earlier.count, 1)) }
			before.setRule(first)
			after.setRule(second)
		}
		for name in ["RDATE", "EXDATE"] {
			let dates = dates(name)
			before.setDates(name, dates.filter { $0 < key })
			after.setDates(name, dates.filter { $0 > key })
		}
		before.events = before.events.filter { self.key($0) ?? start.date < key }
		after.events = after.events.filter { self.key($0) ?? key >= key }
		after.start(at: key)
		before.raiseSequence()
		if let master = before.master { before.events[master].touch(now) }
		return (before, after)
	}

	/// 別の予定として作り直す。
	mutating func renew(uid: String, now: Date) {
		// 後で知らせる通知は、別の部品にある元の通知を指すことがある。部品ごとに番号を替えると、つながりが切れる。
		let alarmIDs = TaskDocument.newAlarmIDs(events.flatMap(\.alarms))
		for i in events.indices {
			events[i].replace(["UID"], with: [Line("UID:\(uid)")])
			events[i].replace(["CREATED"], with: [Line("CREATED:\(TaskDocument.utc(now))")])
			events[i].replace(["SEQUENCE"], with: [Line("SEQUENCE:0")])
			events[i].renewAlarmIDs(alarmIDs)
		}
	}

	/// `key` の回から始まる繰り返し(か、1 回だけの予定)の全体を変える。`old` は、画面で開いた回の内容。
	/// 1 回だけ別に変えてある回は、その回だけの違いを残し、残りの変更を受け取る。
	mutating func changeAll(from key: Date, to new: EventDetails, from old: EventDetails, now: Date) {
		guard let master, let before = events[master].eventDetails(calendar: "", device: device) else { return }
		let movesStart = new.start != old.start, changesRule = new.chosenRule != old.chosenRule
		var after = before.adopting(new, from: old)
		if movesStart {
			after.setTimes(new.start, new.end)
		} else if new.end != old.end, new.isAllDay == before.isAllDay {
			// 別の時刻に変えた回から終わりだけを変えたら、広げるのは長さだけ。その回の時刻まで広げると、残りの回が動いてしまう。
			after.setTimes(before.start, end(new, from: before.start.date))
		}

		let from = Calendar.gregorian(before.start.timeZone), to = Calendar.gregorian(after.start.timeZone)
		let clock: Set<Calendar.Component> = [.hour, .minute, .second]
		func day(_ date: Date, in calendar: Calendar) -> Date { Calendar.gregorian(.gmt).date(from: calendar.dateComponents([.year, .month, .day], from: date)) ?? date }
		let shift = Int(day(after.start.date, in: to).timeIntervalSince(day(before.start.date, in: from)) / 86400)

		let rule = rule, delta = after.start.date.timeIntervalSince(before.start.date)
		// 1 日に何度も来るので、日付ではなく、ずらした長さで合わせる。
		let isHourly = rule?["FREQ"] == "HOURLY"
		var next = changesRule ? new.rule : rule
		var followsStart = true
		if !changesRule, movesStart, let rule {
			// 曜日や日付は、書き込む側の時間帯で数える。
			var moved = rule.moved(from: from.startOfDay(for: before.start.date), to: to.date(from: from.dateComponents([.year, .month, .day], from: after.start.date)) ?? after.start.date, in: from)
			followsStart = moved != rule || shift % 7 == 0 || (rule["BYDAY"] == nil && rule["BYMONTHDAY"] == nil)
			if case .on(let last) = rule.end, isHourly {
				moved.end = .on(last.addingTimeInterval(delta))
			} else if case .on(let last) = rule.end {
				// 終わりが最後の回の時刻ちょうどだと、時刻を遅らせたときに最後の回が外れる。
				let time = from.dateComponents(clock, from: last), start = from.dateComponents(clock, from: before.start.date)
				func seconds(_ c: DateComponents) -> Int { (c.hour ?? 0) * 3600 + (c.minute ?? 0) * 60 + (c.second ?? 0) }
				let days = (followsStart ? shift : 0) - (seconds(time) < seconds(start) ? 1 : 0)
				let end = Calendar.gregorian(.gmt).date(byAdding: .day, value: days, to: day(last, in: from)) ?? last
				moved.end = .through(max(to.date(from: Calendar.gregorian(.gmt).dateComponents([.year, .month, .day], from: end)) ?? last, after.start.date), device: after.start.timeZone)
			}
			next = moved
		}

		/// 「第 1 月曜日」を「第 1 日曜日」に動かしたときなどは、ずれる日数が月ごとに違う。同じ月の回に合わせる。
		/// 日付を足した回(RDATE)は規則に合わないので、合わせると、いつもの回に重なって消える。
		func sameMonth(_ date: Date) -> Date? {
			guard !changesRule, let rule, let next, ["MONTHLY", "YEARLY"].contains(next["FREQ"] ?? ""),
				(try? rule.dates(after: before.start, from: date, until: date).contains(date)) ?? false,
				let old = from.dateInterval(of: .month, for: date)?.start, let first = from.dateInterval(of: .month, for: before.start.date)?.start,
				let target = to.dateInterval(of: .month, for: after.start.date)?.start,
				let months = from.dateComponents([.month], from: first, to: old).month,
				let month = to.date(byAdding: .month, value: months, to: target).flatMap({ to.dateInterval(of: .month, for: $0) }),
				let found = try? next.dates(after: after.start, from: month.start, until: month.end.addingTimeInterval(-1)), found.count == 1 else { return nil }
			return found[0]
		}

		/// 除いた回や別に変えた回は、日時が一致して初めて効く。始まりと同じだけ動かす。
		func moved(_ date: Date) -> Date? {
			if date == key { return after.start.date }
			guard movesStart else { return date }
			if isHourly { return date.addingTimeInterval(delta) }
			if followsStart, let found = sameMonth(date) { return found }
			var parts = from.dateComponents([.year, .month, .day], from: date)
			parts.day = (parts.day ?? 1) + (followsStart ? shift : 0)
			let time = to.dateComponents(clock, from: after.start.date)
			(parts.hour, parts.minute, parts.second) = (time.hour, time.minute, time.second)
			return to.date(from: parts)
		}
		let added = next == nil && changesRule ? [] : dates("RDATE").compactMap(moved)
		func occurs(_ date: Date) -> Bool {
			if date == after.start.date || added.contains(date) { return true }
			guard let next else { return false }
			// 計算できない規則では確かめられない。残しておけば、少なくとも失わない。
			return (try? next.dates(after: after.start, from: date, until: date).contains(date)) ?? true
		}
		let excluded = dates("EXDATE").compactMap(moved).filter(occurs)

		events[master].apply(after, from: before, now: now)
		if movesStart || changesRule {
			setRule(next)
			// 繰り返しをやめたら、読めない日時の回も残さない。
			if next == nil, changesRule { events[master].replace(["RDATE"], with: []) }
			setDates("RDATE", added)
			setDates("EXDATE", excluded)
		}
		if movesStart || changesRule || after.end != before.end { raiseSequence() }

		var gone: Set<Int> = []
		for i in events.indices where i != master {
			guard let id = self.key(events[i]) else { continue }
			guard let target = moved(id), occurs(target), let line = line("RECURRENCE-ID", at: target) else { gone.insert(i); continue }
			guard let mine = events[i].eventDetails(calendar: "", device: device) else { continue }
			var changed = mine.adopting(new, from: old, onlyIfSameAs: before)
			if id == key {
				// 画面で開いていた回なので、見えているとおりにする。
				changed = mine.adopting(new, from: old)
				if movesStart || new.end != old.end { changed.setTimes(new.start, new.end) }
			} else if mine.start.date == id, let was = eventLength(before), was == eventLength(mine), movesStart || after.end != before.end {
				var start = after.start
				start.date = target
				changed.setTimes(start, end(after, from: target))
			}
			events[i].apply(changed, from: mine, now: now)
			events[i].replace(["RECURRENCE-ID"], with: [line])
		}
		events = events.enumerated().filter { !gone.contains($0.offset) }.map(\.element)
	}

	/// 長さを保って `start` から始めたときの終わり。
	private func end(_ details: EventDetails, from start: Date) -> Due {
		var end = details.end
		end.date = details.isAllDay ? Calendar.gregorian(details.start.timeZone).date(byAdding: .day, value: eventLength(details)?.day ?? 0, to: start) ?? start
			: start.addingTimeInterval(details.end.date.timeIntervalSince(details.start.date))
		return end
	}

	private func eventLength(_ details: EventDetails) -> DateComponents? {
		details.isAllDay ? Calendar.gregorian(details.start.timeZone).dateComponents([.day], from: details.start.date, to: details.end.date)
			: DateComponents(second: Int(details.end.date.timeIntervalSince(details.start.date)))
	}
}
