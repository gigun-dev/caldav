import Foundation

/// 端末で鳴らす通知の 1 件。仕様は docs/modeling/21。
public struct PlannedAlert: Hashable, Sendable, Identifiable {
	public enum Kind: String, Sendable { case task, event }

	public let kind: Kind
	public let href: String
	public let list: String
	public let title: String
	public let body: String
	/// 鳴らす時刻。
	public let date: Date
	/// 期日か、予定のその回の始まり。どの回の通知かを表す。期日のないリマインダーは nil。
	public let start: Date?
	/// 始まりが日付だけなら、その日付。0 時の瞬間は端末の時間帯で変わるので、通知にはこちらを持たせる。
	public let day: String?
	/// 通知から完了にできる。
	public var canComplete = false

	/// 中身が変われば変わる。予約済みのものと比べるだけで、足すものと消すものが決まる。
	public var id: String { [kind.rawValue, href, start.map { "\(Int($0.timeIntervalSince1970))" } ?? "", "\(Int(date.timeIntervalSince1970))", title, body, canComplete ? "" : "読み取り専用"].joined(separator: "\n") }

	/// 通知に持たせる内容。`AlertTarget` で読む。
	public var info: [String: Any] {
		var info: [String: Any] = ["kind": kind.rawValue, "href": href, "list": list]
		if let day { info["day"] = day } else if let start { info["start"] = start.timeIntervalSinceReferenceDate }
		return info
	}
}

/// 押された通知が指すもの。
public struct AlertTarget: Equatable, Sendable {
	public let kind: PlannedAlert.Kind, href: String, list: String, start: Date?

	public init?(_ info: [AnyHashable: Any], device: TimeZone = .current) {
		guard let kind = (info["kind"] as? String).flatMap(PlannedAlert.Kind.init), let href = info["href"] as? String, let list = info["list"] as? String else { return nil }
		(self.kind, self.href, self.list) = (kind, href, list)
		if let day = info["day"] as? String { start = Calendar.gregorian(device).date(iCalendar: day) } else { start = (info["start"] as? Double).map(Date.init(timeIntervalSinceReferenceDate:)) }
	}
}

public struct AlertPlan: Sendable {
	/// 早い順。
	public var alerts: [PlannedAlert] = []
	/// まだ終わっていないリマインダーと、その期日。これにない通知は、出した後でも片付けてよい。
	public var openTasks: [String: Date?] = [:]
}

public struct AlertOptions: Equatable, Sendable {
	public var tasks: Bool, events: Bool
	/// 日付だけのリマインダーを知らせる時刻。0 時からの分。nil は知らせない。
	public var allDayMinutes: Int?
	public init(tasks: Bool = true, events: Bool = true, allDayMinutes: Int? = 9 * 60) { (self.tasks, self.events, self.allDayMinutes) = (tasks, events, allDayMinutes) }
}

/// VALARM(RFC 5545 §3.6.6)のうち、画面と音で知らせるもの。
struct Alarm: Sendable {
	private enum Trigger { case at(Date), after(days: Int, seconds: Int, fromEnd: Bool) }
	private let trigger: Trigger
	private let acknowledged: Date?

	init?(_ lines: [TaskDocument.Line], device: TimeZone) {
		func line(_ name: String) -> TaskDocument.Line? { lines.first { $0.name == name } }
		// 場所の通知の日時は飾り(docs/modeling/06)。「通知なし」の印は ACTION が NONE。
		guard let trigger = line("TRIGGER"), line("X-APPLE-PROXIMITY") == nil, line("PROXIMITY") == nil, ["DISPLAY", "AUDIO"].contains(line("ACTION")?.value.uppercased()) else { return nil }
		if trigger.value.uppercased().contains("P") {
			let length = iCalendarDuration(trigger.value)
			self.trigger = .after(days: length.days, seconds: length.seconds, fromEnd: trigger.parameter("RELATED")?.uppercased() == "END")
		} else {
			guard let date = Due(trigger, device: device)?.date else { return nil }
			self.trigger = .at(date)
		}
		acknowledged = line("ACKNOWLEDGED").flatMap { Due($0, device: device)?.date }
	}

	/// 日時で決めた通知。繰り返しても 1 度しか鳴らない。
	var isAbsolute: Bool { if case .at = trigger { true } else { false } }

	/// 始まりより前に鳴る長さと、後に鳴る長さ。夏時間のずれの分も見込む。
	func reach(length: TimeInterval) -> (before: TimeInterval, after: TimeInterval) {
		guard case .after(let days, let seconds, let fromEnd) = trigger else { return (0, 0) }
		let offset = Double(days) * 86400 + Double(seconds) + (fromEnd ? length : 0)
		return (max(0, -offset) + 86400, max(0, offset) + 86400)
	}

	/// 鳴らす時刻。止めたものは nil(RFC 9074 §6.1)。
	func date(start: Date?, end: Date?, calendar: Calendar) -> Date? {
		let date: Date
		switch trigger {
		case .at(let fixed): date = fixed
		case .after(let days, let seconds, let fromEnd):
			guard let anchor = fromEnd ? end : start, let day = calendar.date(byAdding: .day, value: days, to: anchor) else { return nil }
			date = day.addingTimeInterval(Double(seconds))
		}
		if let acknowledged, acknowledged >= date { return nil }
		return date
	}
}

/// リマインダー 1 件の通知。
private struct TaskAlerts {
	let title: String, notes: String, due: Due?, start: Due?, end: Date?, alarms: [Alarm]

	/// 終わったものは nil。
	init?(_ document: TaskDocument, device: TimeZone) {
		guard document.isTask, !document.isClosed else { return nil }
		func due(_ name: String) -> Due? { document.taskLines([name]).first.flatMap { Due($0, device: device) } }
		(title, notes, start) = (document.title, document.notes, due("DTSTART"))
		self.due = due("DUE") ?? start
		// 期日の代わりに、始まりからの長さで終わりを決めてもよい(RFC 5545 §3.8.6.3)。
		let length = document.taskLines(["DUE"]).isEmpty ? document.taskLines(["DURATION"]).first.map { iCalendarDuration($0.value) } : nil
		if let start, let length, length.days >= 0, length.seconds >= 0 {
			end = Calendar.gregorian(start.timeZone).date(byAdding: .day, value: length.days, to: start.date)?.addingTimeInterval(Double(length.seconds))
		} else { end = self.due?.date }
		alarms = document.alarms.compactMap { Alarm($0, device: device) }
	}

	func alerts(href: String, list: String, canComplete: Bool, options: AlertOptions, device: TimeZone) -> [PlannedAlert] {
		var dates = Set(alarms.compactMap { $0.date(start: (start ?? due)?.date, end: end, calendar: .gregorian((due ?? start)?.timeZone ?? device)) })
		if let due, !due.hasTime, let minutes = options.allDayMinutes {
			// 0 時に分を足すと、夏時間の切り替わる日にずれる。
			let day = Calendar.gregorian(device).date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: due.date)
			if let day { dates.insert(day) }
		}
		return dates.map { date in
			let when = due.flatMap { $0.date == date ? nil : $0.text(now: date, device: device) }
			return PlannedAlert(kind: .task, href: href, list: list, title: title.isEmpty ? "リマインダー" : title, body: [when, notes].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"), date: date, start: due?.date, day: due?.day, canComplete: canComplete)
		}
	}
}

/// 保存先の内容から、次に鳴らす通知を決める。
public actor AlertPlanner {
	private let store: TaskStore
	private let library: EventLibrary
	private var parsed: [String: (text: String, task: TaskAlerts?)] = [:]
	private var device: TimeZone?

	public init(store: TaskStore) {
		self.store = store
		library = EventLibrary(store: store)
	}

	/// `limit` は、iOS が 1 つのアプリに許す予約の数。
	public func plan(now: Date, options: AlertOptions = .init(), device: TimeZone = .current, limit: Int = 64) async throws -> AlertPlan {
		var plan = AlertPlan()
		let tasks = try await tasks(device: device)
		plan.openTasks = tasks.mapValues { $0.task.due?.date }
		if options.tasks {
			let writable = Set(try await store.lists().filter(\.isWritable).map(\.href))
			plan.alerts = tasks.flatMap { $1.task.alerts(href: $0, list: $1.list, canComplete: writable.contains($1.list), options: options, device: device) }.filter { $0.date > now }
		}
		if options.events {
			let events = try await library.events(hidden: [], device: device)
			// 終わりのない繰り返しがあるので、近い所から探す。足りなければ、開かない間も鳴り続けるように 1 年先まで見る。
			// 同じ通知が 2 つ付いた予定もあるので、重なりを除いてから数える。
			var found: Set<PlannedAlert> = []
			for days in [30.0, 400] {
				found = Set(events.flatMap { $0.event.alerts(in: DateInterval(start: now, duration: days * 86400), href: $0.href, list: $0.list, device: device) })
				if found.count >= limit { break }
			}
			plan.alerts += found
		}
		// 同じ時刻の通知が 2 つ付いていても、鳴らすのは 1 度。
		plan.alerts = Array(Set(plan.alerts).sorted { ($0.date, $0.id) < ($1.date, $1.id) }.prefix(limit))
		return plan
	}

	private func tasks(device: TimeZone) async throws -> [String: (list: String, task: TaskAlerts)] {
		if device != self.device { (parsed, self.device) = ([:], device) }
		var next: [String: (text: String, task: TaskAlerts?)] = [:], found: [String: (list: String, task: TaskAlerts)] = [:]
		for item in try await store.taskTexts() {
			let task: TaskAlerts?
			if let known = parsed[item.href], sameBytes(known.text, item.text) { task = known.task } else { task = TaskAlerts(TaskDocument(item.text), device: device) }
			next[item.href] = (item.text, task)
			if let task { found[item.href] = (item.list, task) }
		}
		parsed = next
		return found
	}
}
