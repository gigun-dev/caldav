import Foundation

extension TimeZone {
	/// `date` の 1 年前から先を表す VTIMEZONE。毎年の規則にできない時間帯では、およそ 8 年先まで。
	func definition(around date: Date) -> [String] {
		struct Change { var date: Date, from: Int, to: Int, isDaylight: Bool }
		var changes: [Change] = [], cursor = date.addingTimeInterval(-366 * 86400)
		let limit = cursor.addingTimeInterval(9 * 366 * 86400)
		while let next = nextDaylightSavingTimeTransition(after: cursor), next > cursor, next < limit {
			changes.append(Change(date: next, from: secondsFromGMT(for: next.addingTimeInterval(-1)), to: secondsFromGMT(for: next), isDaylight: isDaylightSavingTime(for: next)))
			cursor = next
		}
		var lines = ["BEGIN:VTIMEZONE", "TZID:\(identifier)"]
		// 切り替えがないか、最初の切り替えが `date` より後なら、それまでのずれも要る。
		if changes.first.map({ $0.date > date }) ?? true {
			let offset = Self.offset(secondsFromGMT(for: date)), kind = changes.first?.isDaylight == false ? "DAYLIGHT" : "STANDARD"
			lines += ["BEGIN:\(kind)", "DTSTART:19700101T000000", "TZOFFSETFROM:\(offset)", "TZOFFSETTO:\(offset)", "END:\(kind)"]
		}
		for daylight in [false, true] {
			let same = changes.filter { $0.isDaylight == daylight }
			guard let first = same.first else { continue }
			// 切り替えの時刻は、切り替わる前のずれで書く。
			let calendar = Calendar.gregorian(TimeZone(secondsFromGMT: first.from) ?? .gmt)
			let kind = daylight ? "DAYLIGHT" : "STANDARD"
			lines += ["BEGIN:\(kind)", "DTSTART:\(calendar.iCalendarTime(first.date))", "TZOFFSETFROM:\(Self.offset(first.from))", "TZOFFSETTO:\(Self.offset(first.to))"]
			if let rule = Self.yearlyRule(same.map(\.date), calendar) { lines.append("RRULE:\(rule)") }
			// 「第 n 曜日」で表せない国(断食月に合わせるモロッコなど)は、日付を並べる。
			else { lines += same.dropFirst().map { "RDATE:\(calendar.iCalendarTime($0.date))" } }
			lines.append("END:\(kind)")
		}
		return lines + ["END:VTIMEZONE"]
	}

	/// 毎年同じ月の、同じ「第 n 曜日」か「最後の曜日」の、同じ時刻なら、その規則。
	private static func yearlyRule(_ dates: [Date], _ calendar: Calendar) -> String? {
		let parts = dates.map { calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute], from: $0) }
		guard dates.count > 1, let first = parts.first, let month = first.month, let weekday = first.weekday,
			zip(parts, parts.dropFirst()).allSatisfy({ $1.year == ($0.year ?? 0) + 1 }),
			parts.allSatisfy({ $0.month == month && $0.weekday == weekday && $0.hour == first.hour && $0.minute == first.minute }) else { return nil }
		let ordinals = Set(parts.map { (($0.day ?? 1) - 1) / 7 + 1 })
		let areLast = dates.allSatisfy { calendar.component(.month, from: $0.addingTimeInterval(7 * 86400)) != month }
		guard let ordinal = areLast ? -1 : ordinals.count == 1 ? ordinals.first : nil else { return nil }
		return "FREQ=YEARLY;BYMONTH=\(month);BYDAY=\(ordinal)\(["SU", "MO", "TU", "WE", "TH", "FR", "SA"][weekday - 1])"
	}

	private static func offset(_ seconds: Int) -> String {
		let minutes = abs(seconds) / 60
		return (seconds < 0 ? "-" : "+") + padded(minutes / 60, 2) + padded(minutes % 60, 2)
	}
}
