import Foundation

/// 通知の「後で知らせる」。選択肢と時刻は純正に合わせる(docs/modeling/21)。
public enum Snooze: String, CaseIterable, Sendable {
	case hour, morning, afternoon, evening, tomorrowMorning, day, week
	/// 予定の通知で選べる、ただ 1 つのもの。
	case again

	public var title: String {
		switch self {
		case .hour: "1時間後にリマインダー"
		case .morning, .afternoon, .evening: "\(clock ?? 0):00にリマインダー通知"
		case .tomorrowMorning: "明日の\(clock ?? 0):00にリマインダー通知"
		case .day: "明日再通知"
		case .week: "来週末に再通知"
		case .again: "再通知"
		}
	}

	/// 純正が日本語のときに使う時刻。言語ごとに違い、英語なら 9・15・18 時。
	private var clock: Int? {
		switch self {
		case .morning, .tomorrowMorning: 5
		case .afternoon: 13
		case .evening: 19
		case .hour, .day, .week, .again: nil
		}
	}

	/// リマインダーの通知で、`choices` が返しうる組と、選べないときの空の組。
	public static let menus: [[Snooze]] = {
		let clocks: [[Snooze]] = [[], [.morning], [.afternoon], [.evening], [.tomorrowMorning]]
		let usual = clocks.map { [.hour] + $0 + [.day] }
		return [[]] + usual + usual.map { $0 + [.week] }
	}()

	/// `ringing` は鳴る時刻。場所の通知はいつ鳴るか分からないので nil で、時刻の選択肢を出さない。
	static func choices(ringing: Date?, due: Due?, device: TimeZone) -> [Snooze] {
		let isWeekend = due.map { Calendar.gregorian($0.timeZone).isDateInWeekend($0.date) } ?? false
		return [.hour] + (ringing.map { [next(after: $0, device: device)] } ?? []) + [.day] + (isWeekend ? [.week] : [])
	}

	/// 純正と同じく、あと 80 分もなければ、その次の時刻にする。「1時間後」とほとんど変わらないため。
	private static func next(after date: Date, device: TimeZone) -> Snooze {
		let now = Calendar.gregorian(device).dateComponents([.hour, .minute], from: date), minutes = (now.hour ?? 0) * 60 + (now.minute ?? 0)
		return [(Snooze.morning, 5), (.afternoon, 13), (.evening, 19)].first { $1 * 60 - minutes >= 80 }?.0 ?? .tomorrowMorning
	}

	/// 知らせ直す時刻。`due` は、予定ならその回の始まり。
	func date(now: Date, due: Due?, device: TimeZone) -> Date {
		// 純正と同じく 9 分後。始まりを過ぎてしまうなら、始まる時刻にする。
		if self == .again {
			let later = now.addingTimeInterval(540)
			return due.map { $0.date > now ? min($0.date, later) : later } ?? later
		}
		// 純正は押したときに選び直すので、「13:00」を 12 時に押すと 19 時に鳴る。書いてある時刻に鳴らす。
		if let clock { return Calendar.gregorian(device).nextDate(after: now, matching: DateComponents(hour: clock, minute: 0, second: 0), matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600) }
		guard self != .hour else { return now.addingTimeInterval(3600) }
		// 期日と同じ時刻に知らせる。何日も過ぎてから押されたら、その分だけ先へ進める。日付だけのものを 0 時に鳴らさない。
		let base = due.flatMap { $0.hasTime ? $0 : nil }, start = base?.date ?? now, step = self == .week ? 7 : 1
		let calendar = Calendar.gregorian(base?.timeZone ?? device)
		let passed = max(0, calendar.dateComponents([.day], from: start, to: now).day ?? 0)
		return calendar.date(byAdding: .day, value: (passed / step + 1) * step, to: start) ?? now.addingTimeInterval(Double(step) * 86400)
	}
}

extension [TaskDocument.Line] {
	var alarmID: String? { first { $0.name == "UID" }?.value }
	/// 通知から元の `VALARM` を探すための目印。番号がなければ中身で見分ける。番号のない通知が 2 つあるとき、まだ鳴っていない方を止めないため。
	var alarmKey: String { alarmID ?? filter { $0.name != "ACKNOWLEDGED" }.map(\.logical).joined(separator: "\n") }
	var isAbsolute: Bool { first { $0.name == "TRIGGER" }.map { !$0.value.uppercased().contains("P") } ?? false }
	/// 後で知らせるために足した通知(RFC 9074 §7)なら、元の通知の番号。
	var snoozedID: String? { first(where: \.isSnooze)?.value }
}

extension TaskDocument.Line {
	var isSnooze: Bool { name == "RELATED-TO" && parameter("RELTYPE")?.trimmingCharacters(in: ["\""]).uppercased() == "SNOOZE" }
}

extension TaskDocument {
	/// 鳴った通知を確認済みにし、知らせ直す通知を足す(RFC 9074 §7)。純正と同じく、期日は変えない。
	mutating func snooze(alarm key: String?, until date: Date, now: Date) {
		var alarms = alarms
		// 鳴った通知が消えていても、頼まれた知らせは足し、消えた番号を指しておく。関係を書かないと、期日を変えたときに消せない。
		var original = key.flatMap { $0.contains("\n") ? nil : $0 } ?? UUID().uuidString
		if let rung = alarms.firstIndex(where: { $0.alarmKey == key }) {
			// 知らせ直したものをもう一度後にするときも、元の通知を指す。
			if let id = alarms[rung].snoozedID ?? alarms[rung].alarmID { original = id } else { alarms[rung].insert(Line("UID:\(original)"), at: 1) }
		}
		alarms.removeAll { $0.snoozedID == original }
		for i in alarms.indices where alarms[i].alarmID == original {
			alarms[i].removeAll { $0.name == "ACKNOWLEDGED" }
			alarms[i].insert(Line("ACKNOWLEDGED:\(Self.utc(now))"), at: alarms[i].count - 1)
		}
		let new = UUID().uuidString
		alarms.append(["BEGIN:VALARM", "ACTION:DISPLAY", "DESCRIPTION:Reminder", "TRIGGER;VALUE=DATE-TIME:\(Self.utc(date))", "UID:\(new)",
			"RELATED-TO;RELTYPE=SNOOZE:\(original)", "X-WR-ALARMUID:\(new)", "END:VALARM"].map { Line($0) })
		setAlarms(alarms)
		touch(now)
	}

	/// 知らせ直す約束は、その回の期日に対するもの。期日を変えたか次の回へ進んだら、残さない。
	mutating func removeSnoozes() { setAlarms(alarms.filter { $0.snoozedID == nil }) }

	/// 元の通知を消したか替えたときに、それを後にした約束も消す。`sources` でもう元がなかったものは、消えた後に頼まれたものなので残す。
	mutating func removeOrphanSnoozes(from sources: [TaskDocument]) {
		func paired(_ document: TaskDocument) -> [String] {
			let ids = Set(document.alarms.compactMap(\.alarmID))
			return document.alarms.filter { $0.snoozedID.map(ids.contains) ?? false }.map(\.alarmKey)
		}
		let orphaned = Set(sources.flatMap(paired)).subtracting(paired(self))
		setAlarms(alarms.filter { $0.snoozedID == nil || !orphaned.contains($0.alarmKey) })
	}
}

extension TaskDocument {
	/// 期日。なければ始まり。通知が指す回を決める。
	func anyDue(_ device: TimeZone) -> Due? { (taskLines(["DUE"]).first ?? taskLines(["DTSTART"]).first).flatMap { Due($0, device: device) } }
}
