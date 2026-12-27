import Foundation

/// 端末で鳴らす通知の 1 件。仕様は docs/modeling/21。
public struct PlannedAlert: Hashable, Sendable, Identifiable {
	public enum Kind: String, Sendable { case task, event }

	public let kind: Kind
	public let href: String
	public let list: String
	public let title: String
	public let body: String
	public enum Trigger: Hashable, Sendable { case time(Date), arrive(Place), leave(Place), enterCar, leaveCar }
	public let trigger: Trigger
	/// 純正と同じく、期日の時刻と場所のリマインダーは、集中モードの間も出す(即時通知)。`quiet` は一覧に足すだけで、音も画面の点灯もない。
	public enum Level: String, Sendable { case quiet, usual, urgent }
	public var level = Level.usual
	/// 期日か、予定のその回の始まり。どの回の通知かを表す。期日のないリマインダーは nil。
	public let start: Date?
	/// 始まりが日付だけなら、その日付。0 時の瞬間は端末の時間帯で変わるので、通知にはこちらを持たせる。
	public let day: String?
	/// 通知から完了にできる。
	public var canComplete = false
	/// 長押しで選べる「後で知らせる」。
	public var snoozes: [Snooze] = []
	/// 元の `VALARM` の目印(`alarmKey`)。
	var alarm: String?
	/// 同じものが 2 つあっても、鳴らすのは 1 度。
	fileprivate var occasion: [String] { [kind.rawValue, href, start.map { "\($0.timeIntervalSince1970)" } ?? "", triggerID] }

	/// 鳴らす時刻。場所や車で鳴るものは nil。
	public var date: Date? { if case .time(let date) = trigger { date } else { nil } }

	/// 中身が変われば変わる。予約済みのものと比べるだけで、足すものと消すものが決まる。
	public var id: String { [kind.rawValue, href, start.map { "\(Int($0.timeIntervalSince1970))" } ?? "", triggerID, level.rawValue, title, body, canComplete ? "" : "読み取り専用", snoozes.map(\.rawValue).joined(separator: ","), alarm ?? ""].joined(separator: "\n") }

	private var triggerID: String {
		func id(_ name: String, _ place: Place) -> String { "\(name) \(place.latitude),\(place.longitude),\(place.radius)" }
		return switch trigger {
		case .time(let date): "\(Int(date.timeIntervalSince1970))"
		case .arrive(let place): id("着", place)
		case .leave(let place): id("発", place)
		case .enterCar: "乗車"
		case .leaveCar: "降車"
		}
	}

	/// 通知に持たせる内容。`AlertTarget` で読む。
	public var info: [String: Any] {
		var info: [String: Any] = ["kind": kind.rawValue, "href": href, "list": list]
		if let day { info["day"] = day } else if let start { info["start"] = start.timeIntervalSinceReferenceDate }
		info["alarm"] = alarm
		return info
	}
}

/// 押された通知が指すもの。
public struct AlertTarget: Equatable, Sendable {
	public let kind: PlannedAlert.Kind, href: String, list: String, start: Date?
	var alarm: String?

	/// リストだけを開くとき。
	public init(list: String) { (kind, href, self.list, start) = (.task, "", list, nil) }

	/// リストの一覧を開くとき。
	public static let allLists = AlertTarget(list: "")

	/// 新しいリマインダーを書き始めるとき。どのリストに足すかは、リストを読み終えてから画面が決める。
	public static let newTask = AlertTarget(list: "new")

	/// 予定を開くとき。
	public init(event href: String, start: Date) { (kind, self.href, list, self.start) = (.event, href, "", start) }

	/// カレンダーのその日だけを開くとき。
	public init(day: Date) { self.init(event: "", start: day) }

	public init?(_ info: [AnyHashable: Any], device: TimeZone = .current) {
		guard let kind = (info["kind"] as? String).flatMap(PlannedAlert.Kind.init), let href = info["href"] as? String, let list = info["list"] as? String else { return nil }
		(self.kind, self.href, self.list, alarm) = (kind, href, list, info["alarm"] as? String)
		if let day = info["day"] as? String { start = Calendar.gregorian(device).date(iCalendar: day) } else { start = (info["start"] as? Double).map(Date.init(timeIntervalSinceReferenceDate:)) }
	}
}

public struct AlertPlan: Sendable {
	/// 場所で鳴るもの、時刻の早い順。
	public var alerts: [PlannedAlert] = []
	/// 場所で鳴らしたいものがある。`plan` で場所を除いたときも、期日がまだ先のときも分かる。
	public var hasPlaces = false
	/// 車とつながったとき・切れたときに、すぐ出すもの。前もって予約する方法はない。
	public var carAlerts: [PlannedAlert] = []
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
	let key: String

	init?(_ lines: [TaskDocument.Line], device: TimeZone) {
		func line(_ name: String) -> TaskDocument.Line? { lines.first { $0.name == name } }
		// 場所の通知の日時は飾り(docs/modeling/06)。「通知なし」の印は ACTION が NONE。
		guard let trigger = line("TRIGGER"), !lines.isPlaceAlarm, ["DISPLAY", "AUDIO"].contains(line("ACTION")?.value.uppercased()) else { return nil }
		if trigger.value.uppercased().contains("P") {
			let length = iCalendarDuration(trigger.value)
			self.trigger = .after(days: length.days, seconds: length.seconds, fromEnd: trigger.parameter("RELATED")?.uppercased() == "END")
		} else {
			guard let date = Due(trigger, device: device)?.date else { return nil }
			self.trigger = .at(date)
		}
		key = lines.alarmKey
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
	let title: String, notes: String, due: Due?, start: Due?, end: Date?, alarms: [Alarm], places: [PlaceAlert: String]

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
		places = Dictionary(document.placeAlerts.map { ($0.alert, $0.key) }) { first, _ in first }
	}

	func alerts(href: String, list: String, canComplete: Bool, now: Date, options: AlertOptions, device: TimeZone) -> [PlannedAlert] {
		// 同じ時刻の通知が重なっていても、鳴らすのは 1 度。
		var times: [Date: String?] = Dictionary(alarms.compactMap { alarm in alarm.date(start: (start ?? due)?.date, end: end, calendar: .gregorian((due ?? start)?.timeZone ?? device)).map { ($0, alarm.key) } }) { first, _ in first }
		// 純正の「今日の通知」は、即時通知ではない。
		var allDay: Date?
		if let due, !due.hasTime, let minutes = options.allDayMinutes {
			// 0 時に分を足すと、夏時間の切り替わる日にずれる。
			let day = Calendar.gregorian(device).date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: due.date)
			// 同じ時刻に付けた通知があれば、そちらを出す。
			if let day, times[day] == nil { (times[day], allDay) = (.some(nil), day) }
		}
		func alert(_ trigger: PlannedAlert.Trigger, _ id: String?, _ reason: String?, _ level: PlannedAlert.Level = .urgent) -> PlannedAlert {
			var ringing: Date?
			if case .time(let date) = trigger { ringing = date }
			// 純正の「今日の通知」では、後で知らせることを選べない。
			let snoozes = canComplete && level != .usual ? Snooze.choices(ringing: ringing, due: due, device: device) : []
			return PlannedAlert(kind: .task, href: href, list: list, title: title.isEmpty ? "リマインダー" : title, body: [reason, notes].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"), trigger: trigger, level: level, start: due?.date, day: due?.day, canComplete: canComplete, snoozes: snoozes, alarm: id)
		}
		let timed = times.map { date, id in alert(.time(date), id, due.flatMap { $0.date == date ? nil : $0.text(now: date, device: device) }, date == allDay ? .usual : .urgent) }
		let level = placeLevel(now: now, device: device)
		return timed + places.compactMap { place, id in
			switch place {
			case .arrive(let spot): level.map { alert(.arrive(spot), id, place.notice, $0) }
			case .leave(let spot): level.map { alert(.leave(spot), id, place.notice, $0) }
			case .enterCar: alert(.enterCar, id, place.notice)
			case .leaveCar: alert(.leaveCar, id, place.notice)
			}
		}
	}

	/// 純正は、期日が明日以降なら、場所に着いても知らせない。
	/// 純正は着いたときに期日を見るが、こちらは前もって予約するしかなく、当日に一度も動けないと鳴らし損ねる。
	/// そこで前の日のうちに音なしで予約し、当日に動けたときに即時通知へ替える。
	private func placeLevel(now: Date, device: TimeZone) -> PlannedAlert.Level? {
		guard let due else { return .urgent }
		let calendar = Calendar.gregorian(device)
		let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: due.date)).day ?? 0
		return days <= 0 ? .urgent : days == 1 ? .quiet : nil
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

	/// `limit` は、iOS が 1 つのアプリに許す予約の数。`placeLimit` は、そのうち見張ってもらえる場所の数。
	/// 位置情報の許可がなければ `placeLimit` を 0 にする。鳴らないものに枠を使うと、時刻の通知が減る。
	public func plan(now: Date, options: AlertOptions = .init(), device: TimeZone = .current, limit: Int = 64, placeLimit: Int = 20) async throws -> AlertPlan {
		var plan = AlertPlan()
		let tasks = try await tasks(device: device)
		plan.openTasks = tasks.mapValues { $0.task.due?.date }
		let writable = Set(try await store.lists().filter(\.isWritable).map(\.href))
		if options.tasks {
			plan.hasPlaces = tasks.values.contains { $0.task.places.keys.contains { $0.place != nil } }
			plan.alerts = tasks.flatMap { $1.task.alerts(href: $0, list: $1.list, canComplete: writable.contains($1.list), now: now, options: options, device: device) }.filter { $0.date.map { $0 > now } ?? true }
			let isCar = { (alert: PlannedAlert) in alert.trigger == .enterCar || alert.trigger == .leaveCar }
			(plan.carAlerts, plan.alerts) = (plan.alerts.filter(isCar), plan.alerts.filter { !isCar($0) })
		}
		if options.events {
			let events = try await library.events(hidden: [], device: device)
			// 終わりのない繰り返しがあるので、近い所から探す。足りなければ、開かない間も鳴り続けるように 1 年先まで見る。
			// 同じ通知が 2 つ付いた予定もあるので、重なりを除いてから数える。
			var found: [PlannedAlert] = []
			for days in [30.0, 400] {
				var known: Set<[String]> = []
				found = events.flatMap { $0.event.alerts(in: DateInterval(start: now, duration: days * 86400), href: $0.href, list: $0.list, canSnooze: writable.contains($0.list), device: device) }.filter { known.insert($0.occasion).inserted }
				if found.count >= limit { break }
			}
			plan.alerts += found
		}
		// 同じ時刻の通知が 2 つ付いていても、鳴らすのは 1 度。
		let sorted = Set(plan.alerts).sorted { ($0.date ?? .distantPast, $0.id) < ($1.date ?? .distantPast, $1.id) }
		// 場所の分も予約の数に入る。多ければ、今日鳴らすものを先に、期日の近いものを選ぶ。
		let places = sorted.filter { $0.date == nil }.sorted { ($0.level == .quiet ? 1 : 0, $0.start ?? .distantFuture, $0.id) < ($1.level == .quiet ? 1 : 0, $1.start ?? .distantFuture, $1.id) }.prefix(min(limit, placeLimit))
		plan.alerts = Array(places) + sorted.filter { $0.date != nil }.prefix(limit - places.count)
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
