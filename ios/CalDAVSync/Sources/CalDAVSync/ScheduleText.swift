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
		let offset = timeZone.secondsFromGMT(for: date)
		if offset != device.secondsFromGMT(for: date) {
			let minutes = abs(offset) / 60
			let shift = minutes == 0 ? "" : (offset < 0 ? "-" : "+") + "\(minutes / 60)" + (minutes % 60 == 0 ? "" : ":" + padded(minutes % 60, 2))
			text += "（\(Self.time(date, timeZone)) GMT\(shift)）"
		}
		return text
	}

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
		let interval = self["INTERVAL"].flatMap { Int($0) } ?? 1
		let units = ["DAILY": ("毎日", "日"), "WEEKLY": ("毎週", "週間"), "MONTHLY": ("毎月", "か月"), "YEARLY": ("毎年", "年")]
		guard let (every, unit) = units[self["FREQ"] ?? ""] else { return "カスタム" }
		let base = interval == 1 ? every : "\(interval)\(unit)ごと"
		let extra = names.subtracting(["FREQ", "INTERVAL", "WKST"])
		if extra.isEmpty { return base }
		// 文にできない規則を途中まで書くと、違う日だと誤解させる。
		guard let detail = detail(extra) else { return "カスタム" }
		return base + (interval == 1 ? "" : "の") + detail
	}

	private func detail(_ extra: Set<String>) -> String? {
		let days = (self["BYDAY"] ?? "").split(separator: ",").map(String.init)
		switch (self["FREQ"], extra) {
		case ("WEEKLY", ["BYDAY"]):
			let order = Self.weekdays.map(\.0)
			let sorted = days.compactMap { order.firstIndex(of: $0) }.sorted()
			return !days.isEmpty && sorted.count == days.count ? Self.list(sorted.map { Self.weekdays[$0].1 }) : nil
		case ("MONTHLY", ["BYMONTHDAY"]):
			let numbers = (self["BYMONTHDAY"] ?? "").split(separator: ",").map { Int($0) ?? 0 }
			return !numbers.isEmpty && numbers.allSatisfy { $0 > 0 } ? Self.list(numbers.sorted().map { "\($0)日" }) : nil
		case ("MONTHLY", ["BYDAY"]), ("MONTHLY", ["BYDAY", "BYSETPOS"]):
			guard days.count == 1, extra.count == 1 || days[0].count == 2, let name = Self.weekdays.first(where: { days[0].hasSuffix($0.0) })?.1,
				let ordinal = Int(self["BYSETPOS"] ?? String(days[0].dropLast(2))) else { return nil }
			if ordinal == -1 { return "最後の\(name)" }
			return ordinal > 0 ? "第\(ordinal)\(name)" : nil
		default: return nil
		}
	}

	private static let weekdays = [("SU", "日曜日"), ("MO", "月曜日"), ("TU", "火曜日"), ("WE", "水曜日"), ("TH", "木曜日"), ("FR", "金曜日"), ("SA", "土曜日")]

	private static func list(_ items: [String]) -> String {
		items.count < 2 ? items.joined() : items.dropLast().joined(separator: "、") + "および" + items[items.count - 1]
	}
}
