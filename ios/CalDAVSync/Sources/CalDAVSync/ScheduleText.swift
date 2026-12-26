import Foundation

/// 一覧と詳細に出す、期日と繰り返しの表記。純正の日本語の表記に合わせる(docs/modeling/18)。
extension Due {
	public func dayText(now: Date, device: TimeZone = .current) -> String {
		let calendar = Calendar.gregorian(device)
		let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
		if let name = [-1: "昨日", 0: "今日", 1: "明日", 2: "明後日"][days] { return name }
		let c = calendar.dateComponents([.year, .month, .day], from: date)
		return "\(padded(c.year, 4))/\(padded(c.month, 2))/\(padded(c.day, 2))"
	}

	public func timeText(device: TimeZone = .current) -> String? { hasTime ? Self.time(date, device) : nil }

	public func text(now: Date, device: TimeZone = .current) -> String {
		var text = dayText(now: now, device: device)
		guard let time = timeText(device: device) else { return text }
		text += " " + time
		if isAway(from: device) { text += "（\(Self.time(date, timeZone)) \(offsetText)）" }
		return text
	}

	/// 詳細画面の日付。端末と時差のある時間帯で決めた期日は、その時間帯の日付で出す。
	public func ownDayText(now: Date, device: TimeZone = .current) -> String {
		guard isAway(from: device) else { return dayText(now: now, device: device) }
		let c = Calendar.gregorian(timeZone).dateComponents([.year, .month, .day, .weekday], from: date)
		return "\(c.year ?? 0)年\(c.month ?? 0)月\(c.day ?? 0)日 \(RepeatPattern.weekdayNames[(c.weekday ?? 1) - 1])"
	}

	/// 詳細画面の時刻。
	public func ownTimeText(device: TimeZone = .current) -> String? {
		isAway(from: device) ? Self.time(date, timeZone) + " " + offsetText : timeText(device: device)
	}

	private func isAway(from device: TimeZone) -> Bool { hasTime && timeZone.secondsFromGMT(for: date) != device.secondsFromGMT(for: date) }

	private var offsetText: String { timeZone.offsetText(at: date) }

	private static func time(_ date: Date, _ zone: TimeZone) -> String {
		let c = Calendar.gregorian(zone).dateComponents([.hour, .minute], from: date)
		return "\(c.hour ?? 0):\(padded(c.minute, 2))"
	}
}

extension EventAlert {
	public func text(isAllDay: Bool) -> String {
		if isAllDay {
			// 当日の 0 時から数えるので、前の日の 9 時は「15 時間前」と書かれている。
			let days = Int((Double(seconds) / 86400).rounded(.down)), minutes = (seconds - days * 86400) / 60
			let day = switch days { case 0: "予定の当日"; case -7: "1週間前"; case ..<0: "\(-days)日前"; default: "\(days)日後" }
			return "\(day)(\(minutes / 60):\(padded(minutes % 60, 2)))"
		}
		if seconds == 0 { return "予定の時刻" }
		let size = abs(seconds)
		let parts = [(size / 86400, "日"), (size % 86400 / 3600, "時間"), (size % 3600 / 60, "分"), (size % 60, "秒")].filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }.joined()
		return (size == 7 * 86400 ? "1週間" : parts) + (seconds < 0 ? "前" : "後")
	}
}

extension RepeatRule {
	public var text: String {
		switch preset {
		case .weekdays: return "平日"
		case .weekends: return "週末"
		default: break
		}
		// 文にできない規則を途中まで書くと、違う日だと誤解させる。
		return RepeatPattern(self)?.text ?? "カスタム"
	}
}

extension RepeatPattern {
	public static let weekdayNames = ["日曜日", "月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日"]

	fileprivate var text: String {
		let (every, step) = switch unit { case .daily: ("毎日", "日"); case .weekly: ("毎週", "週間"); case .monthly: ("毎月", "か月"); case .yearly: ("毎年", "年") }
		let base = interval == 1 ? every : "\(interval)\(step)ごと"
		let detail: String = switch unit {
		case .daily: ""
		case .weekly: Self.list(weekdays.sorted().map { Self.weekdayNames[$0] })
		case .monthly: ordinal?.text ?? Self.list(monthDays.sorted().map { "\($0)日" })
		case .yearly: Self.list(months.sorted().map { "\($0)月" }) + (ordinal.map { "の" + $0.text } ?? "")
		}
		return detail.isEmpty ? base : base + (interval == 1 ? "" : "の") + detail
	}

	/// 純正は曜日と月を「, 」、日にちを「、」で区切る。読みやすいほうに揃える。
	private static func list(_ items: [String]) -> String {
		items.count < 2 ? items.joined() : items.dropLast().joined(separator: "、") + (items.count > 2 ? "、" : "") + "および" + items[items.count - 1]
	}
}

extension RepeatPattern.DayKind {
	public var name: String {
		switch self { case .day: "日"; case .weekday: "平日"; case .weekend: "週末"; default: RepeatPattern.weekdayNames[rawValue] }
	}
}

extension RepeatPattern.Ordinal {
	/// 選択欄での名前。
	public static func name(_ position: Int) -> String { position == -1 ? "最終" : "第\(position)" }

	fileprivate var text: String {
		if kind.isWeekday { return Self.name(position) + kind.name }
		return (position == -1 ? "最後" : position == 1 ? "最初" : "\(position)番目") + "の" + kind.name
	}
}
