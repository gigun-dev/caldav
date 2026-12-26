import Foundation
import Synchronization

/// 文書の中の時間帯の名前を、端末が知っている時間帯に読み替える。
///
/// 時刻の計算は端末の時間帯の情報で行い、VTIMEZONE は、どの時間帯かを決めるためだけに読む。サーバーと同じ決め方
/// (docs/modeling/08 の 3 節)。VTIMEZONE をそのまま使うと、古い規則で書かれた予定が 1 時間ずれる。
extension TimeZone {
	/// IANA の名前か、それを末尾に含む名前(`/mozilla.org/20070129_1/Asia/Tokyo`)。
	init?(tzid: String) {
		let parts = tzid.split(separator: "/")
		let names = [tzid] + [3, 2].filter { $0 <= parts.count }.map { parts.suffix($0).joined(separator: "/") }
		guard let zone = names.lazy.compactMap(TimeZone.init(identifier:)).first else { return nil }
		self = zone
	}
}

extension TaskDocument {
	/// 名前だけでは分からない時間帯。鍵は TZID。
	func definedTimeZones(now: Date) -> [String: TimeZone] {
		// ほとんどの文書には、知らない名前がない。全体を調べる前に、名前だけを見る。
		guard lines.contains(where: { $0.raw.utf8.first.map { $0 | 0x20 } == UInt8(ascii: "t") && $0.name == "TZID" && TimeZone(tzid: Self.unescape($0.value)) == nil }) else { return [:] }
		var found: [String: TimeZone] = [:]
		for (id, lines) in timeZones() where TimeZone(tzid: id) == nil {
			// いつの予定かで、当てはまる時間帯が違う。現地の時刻を、そのまま UTC として読んでおく。
			let used = self.lines.filter { $0.timeZoneID == id }.compactMap { Calendar.gregorian(.gmt).date(iCalendar: String($0.value.prefix(15))) }.min() ?? now
			found[id] = lines.first { $0.name == "X-LIC-LOCATION" }.flatMap { TimeZone(tzid: $0.value) } ?? TimeZoneRules.zone(for: lines, id: id, at: used, now: now)
		}
		return found
	}
}

/// VTIMEZONE の中身(RFC 5545 §3.6.5)。
struct TimeZoneRules {
	private struct Observance { let start: Due, from: Int, to: Int, rule: RepeatRule?, added: [Date] }
	private struct Key: Hashable { let definition: [String], id: String, year: Int, today: Int, device: TimeZone }
	/// `zone` は、同じずれ方をする時間帯。なければ、予定ごとに `offsets` からずれを決める。
	private struct Match { let zone: TimeZone?, offsets: Offsets }

	private static let known = Mutex<[Key: Match?]>([:])
	private static let common = Set(TimeZone.abbreviationDictionary.values)

	private let observances: [Observance]

	init?(_ lines: [TaskDocument.Line]) {
		let document = TaskDocument(lines: lines)
		observances = (document.components("STANDARD") + document.components("DAYLIGHT")).compactMap { lines in
			func value(_ name: String) -> String? { lines.first { $0.name == name }?.value }
			guard let from = value("TZOFFSETFROM").flatMap(Self.seconds), let to = value("TZOFFSETTO").flatMap(Self.seconds),
				// 切り替えの時刻は、切り替わる前のずれで書いてある。
				let zone = TimeZone(secondsFromGMT: from), let start = value("DTSTART").flatMap({ Calendar.gregorian(zone).date(iCalendar: $0) }) else { return nil }
			let added = lines.filter { $0.name == "RDATE" }.flatMap { $0.value.split(separator: ",") }.compactMap { Calendar.gregorian(zone).date(iCalendar: String($0)) }
			return Observance(start: Due(date: start, hasTime: true, timeZone: zone), from: from, to: to, rule: value("RRULE").map { RepeatRule(value: Self.withoutClock($0), device: zone) }, added: added)
		}
		if observances.isEmpty { return nil }
	}

	/// `+0900`、`-033000`。
	private static func seconds(_ text: String) -> Int? {
		let digits = text.dropFirst().compactMap(\.wholeNumberValue)
		guard let sign = text.first, sign == "+" || sign == "-", digits.count == text.count - 1, digits.count == 4 || digits.count == 6, digits[2] < 6 else { return nil }
		let total = (digits[0] * 10 + digits[1]) * 3600 + (digits[2] * 10 + digits[3]) * 60 + (digits.count == 6 ? digits[4] * 10 + digits[5] : 0)
		return sign == "-" ? -total : total
	}

	/// 切り替えの時刻は DTSTART にもあり、前後 1 日は比べないので、規則の中の時刻は要らない。
	private static func withoutClock(_ rule: String) -> String {
		rule.split(separator: ";").filter { part in !["BYHOUR=", "BYMINUTE=", "BYSECOND="].contains { part.uppercased().hasPrefix($0) } }.joined(separator: ";")
	}

	private struct Offsets {
		/// 早い順。
		let changes: [(date: Date, to: Int)]
		/// 最初の切り替えより前のずれ。
		let before: Int

		func at(_ date: Date) -> Int { changes.last { $0.date <= date }?.to ?? before }

		/// `span` の間の、週ごとと、切り替えの前後 1 日のずれ。
		/// 切り替えから 1 日以内は比べない。切り替えの時刻を数時間だけ違えて書くサーバーがある。
		func samples(in span: DateInterval) -> [(date: Date, offset: Int)] {
			let day: TimeInterval = 86400
			let dates = stride(from: 0, through: span.duration, by: 7 * day).map { span.start.addingTimeInterval($0) }
				+ changes.filter { span.contains($0.date) }.flatMap { [$0.date.addingTimeInterval(-day), $0.date.addingTimeInterval(day)] }
			var next = 0
			return dates.sorted().compactMap { date in
				while next < changes.count, changes[next].date <= date { next += 1 }
				if next > 0, date.timeIntervalSince(changes[next - 1].date) < day { return nil }
				if next < changes.count, changes[next].date.timeIntervalSince(date) < day { return nil }
				return (date, next > 0 ? changes[next - 1].to : before)
			}
		}
	}

	/// `span` の間のずれ。読めない規則があれば nil。
	private func offsets(in span: DateInterval) -> Offsets? {
		guard let first = observances.min(by: { $0.start.date < $1.start.date }) else { return nil }
		var changes: [(date: Date, to: Int)] = []
		for one in observances {
			var dates = [one.start.date] + one.added
			if let rule = one.rule {
				// 毎年でない切り替えは実在しない。1 時間ごとなどの規則を展開すると、読み込みが止まる。
				guard rule["FREQ"] == "YEARLY" else { return nil }
				// 期間の初めに効いているのは、その前の最後の切り替え。規則がもう終わっていれば、終わる直前にある。
				let years = 1 + (rule["INTERVAL"].flatMap(Double.init) ?? 1)
				let from: Date = switch rule.end {
				case .never: span.start.addingTimeInterval(-years * 366 * 86400)
				case .on(let end): min(span.start, end).addingTimeInterval(-years * 366 * 86400)
				case .count: .distantPast
				}
				guard let more = try? rule.dates(after: one.start, from: from, until: span.end) else { return nil }
				dates += more
			}
			changes += dates.filter { $0 <= span.end }.map { ($0, one.to) }
		}
		return Offsets(changes: changes.sorted { $0.date < $1.date }, before: first.from)
	}

	/// 定義と同じずれ方をする時間帯。`local` は、現地の時刻をそのまま UTC として読んだもの。
	static func zone(for definition: [TaskDocument.Line], id: String, at local: Date, now: Date) -> TimeZone? {
		let calendar = Calendar.gregorian(.gmt)
		let key = Key(definition: definition.map(\.logical), id: id, year: calendar.component(.year, from: local), today: calendar.component(.year, from: now), device: .current)
		let match: Match?
		if let found = known.withLock({ $0[key] }) { match = found } else {
			match = TimeZoneRules(definition)?.match(key)
			known.withLock { $0[key] = .some(match) }
		}
		guard let match else { return nil }
		if let zone = match.zone { return zone }
		// どれとも合わない定義なら、その予定の時のずれに固定する。
		let date = local.addingTimeInterval(-Double(match.offsets.at(local)))
		return TimeZone(secondsFromGMT: match.offsets.at(date))
	}

	/// 結果は年ごとに使い回すので、どの予定から調べても同じになるよう、年の初めから比べる。
	private func match(_ key: Key) -> Match? {
		func span(_ year: Int) -> DateInterval? {
			Calendar.gregorian(.gmt).date(from: DateComponents(year: year, month: 1, day: 1)).map { DateInterval(start: $0, duration: 2 * 366 * 86400) }
		}
		guard let (then, today) = span(key.year).flatMap({ then in span(key.today).map { (then, $0) } }), let offsets = offsets(in: then), let current = self.offsets(in: today) else { return nil }
		let zones = TimeZone.knownTimeZoneIdentifiers.compactMap(TimeZone.init(identifier:))
		func matches(_ samples: [(date: Date, offset: Int)]) -> [TimeZone] {
			samples.isEmpty ? [] : zones.filter { zone in samples.allSatisfy { zone.secondsFromGMT(for: $0.date) == $0.offset } }
		}
		let old = matches(offsets.samples(in: then)), new = matches(current.samples(in: today))
		// 今の規則で書いた昔の予定は、当時のずれとは合わない。そのときは、今と合う時間帯を採る。
		let both = old.filter(Set(new).contains), candidates = [both, old, new].first { !$0.isEmpty } ?? []
		func rank(_ zone: TimeZone) -> Int {
			let city = zone.identifier.split(separator: "/").last.map { $0.replacing("_", with: " ") } ?? ""
			return key.id.localizedStandardContains(city) ? 0 : zone == key.device ? 1 : Self.common.contains(zone.identifier) ? 2 : 3
		}
		return Match(zone: candidates.min { (rank($0), $0.identifier) < (rank($1), $1.identifier) }, offsets: offsets)
	}
}
