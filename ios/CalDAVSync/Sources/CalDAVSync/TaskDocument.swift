import Foundation

/// 1 つの資源(VTODO か VEVENT)の iCalendar 全文と、その部分的な書き換え。
///
/// 値の型(題名、期日…)に読み替えて組み立て直す作りにはしない。クライアントが知らない項目
/// (Apple の独自項目、VALARM、VTIMEZONE)を落とすと、同じリストを使う純正の内容を壊すため。
/// 行を元のまま持ち、変えた行だけを差し替える。
public struct TaskDocument: Sendable {
	struct Line: Sendable {
		/// 折り返しを含む元の行。末尾の改行は含まない。
		var raw: String
		/// 折り返しを戻した行。比較と読み取りに使う。
		var logical: String
		/// 名前だけでは分からない時間帯を、文書の VTIMEZONE から決めたもの。
		var timeZone: TimeZone?

		init(raw: String, logical: String) {
			self.raw = raw
			self.logical = logical
		}

		init(_ logical: String) {
			self.logical = logical
			raw = Self.fold(logical)
		}

		var name: String {
			String(logical.prefix { $0 != ":" && $0 != ";" }).uppercased()
		}

		/// パラメータの引用符の中にある「:」は区切りではない。
		var value: String {
			var quoted = false
			for i in logical.indices {
				if logical[i] == "\"" { quoted.toggle() }
				if logical[i] == ":", !quoted { return String(logical[logical.index(after: i)...]) }
			}
			return ""
		}

		func parameter(_ name: String) -> String? {
			var quoted = false, parts = [""]
			for c in logical.dropLast(value.count + 1) {
				if c == "\"" { quoted.toggle() } else if c == ";", !quoted { parts.append("") } else { parts[parts.count - 1].append(c) }
			}
			return parts.dropFirst().first { $0.uppercased().hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
		}

		/// 空白や「:」を含む名前は、引用符で囲んである。
		var timeZoneID: String? { parameter("TZID")?.trimmingCharacters(in: ["\""]) }

		/// RFC 5545 §3.1: 1 行は改行を除いて 75 オクテットまで。文字の途中では折らない。
		private static func fold(_ line: String) -> String {
			var out = "", width = 0
			for scalar in line.unicodeScalars {
				let size = UTF8.width(scalar)
				if width + size > 75 {
					out += "\r\n "
					width = 1
				}
				out.unicodeScalars.append(scalar)
				width += size
			}
			return out
		}
	}

	private(set) var lines: [Line]
	/// 書き換える部品の種類。1 つの資源に種類は 1 つしか入らない(RFC 4791 §4.1)。
	let kind: String

	init(lines: [Line]) {
		self.lines = lines
		let first = lines.first { ["BEGIN:VTODO", "BEGIN:VEVENT"].contains($0.logical.uppercased()) }
		kind = first?.value.uppercased() ?? "VTODO"
	}

	public init(_ text: String) {
		// Swift は "\r\n" を 1 文字として扱い、"\n" での分割に掛からない。UTF-8 の列で分ける。
		var lines: [Line] = []
		for piece in text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
			let bytes = piece.last == UInt8(ascii: "\r") ? piece.dropLast() : piece
			guard let first = bytes.first else { continue }
			let line = String(decoding: bytes, as: UTF8.self)
			if first == UInt8(ascii: " ") || first == UInt8(ascii: "\t"), !lines.isEmpty {
				lines[lines.count - 1].raw += "\r\n" + line
				lines[lines.count - 1].logical += line.dropFirst()
			} else {
				lines.append(Line(raw: line, logical: line))
			}
		}
		self.init(lines: lines)
		let zones = definedTimeZones(now: .now)
		if !zones.isEmpty { for i in self.lines.indices { self.lines[i].timeZone = self.lines[i].timeZoneID.flatMap { zones[$0] } } }
	}

	/// 改行は必ず CRLF。XML の読み取りは CRLF を LF に変えるので、受け取り方で全文が変わらないように揃える。
	public var text: String {
		lines.map { $0.raw + "\r\n" }.joined()
	}

	/// 種類が `name` の部品ごとの、直下の行。VALARM など入れ子の中は含めない。
	func components(_ name: String) -> [[Line]] {
		var found: [[Line]] = [], stack: [String] = [], current: [Line] = []
		for line in lines {
			switch line.name {
			case "BEGIN":
				stack.append(line.value.uppercased())
				if stack.last == name { current = [] }
			case "END": if stack.popLast() == name { found.append(current) }
			default: if stack.last == name { current.append(line) }
			}
		}
		return found
	}

	/// `components(name)` と同じ並びの、それぞれの部品の VALARM。1 つの形は `alarms` と同じ。違うと、番号のない通知の目印(`alarmKey`)が合わない。
	func alarms(in name: String) -> [[[Line]]] {
		var found: [[[Line]]] = [], stack: [String] = [], current: [[Line]] = [], alarm: [Line] = []
		for line in lines {
			switch line.name {
			case "BEGIN":
				stack.append(line.value.uppercased())
				if stack.last == name { current = [] }
				if stack.last == "VALARM" { alarm = [line] }
			case "END":
				let closed = stack.popLast()
				if closed == "VALARM", stack.last == name { current.append(alarm + [line]) }
				if closed == name { found.append(current) }
			default: if stack.last == "VALARM" { alarm.append(line) }
			}
		}
		return found
	}

	/// 部品の数。1 回だけ変えた繰り返しは、同じ資源に複数の部品がある。
	var count: Int { lines.count { $0.logical.uppercased() == "BEGIN:\(kind)" } }
	var isTask: Bool { kind == "VTODO" && count > 0 }

	/// 最初の部品の直下の行の位置。VALARM など入れ子の中は含めない。
	private var taskLineIndices: [Int] {
		var found: [Int] = [], stack: [String] = []
		for (i, line) in lines.enumerated() {
			switch line.name {
			case "BEGIN": stack.append(line.value.uppercased())
			case "END":
				if stack.popLast() == kind { return found }
			default:
				if stack.last == kind { found.append(i) }
			}
		}
		return found
	}

	func properties(_ names: Set<String>) -> [String] {
		taskLineIndices.map { lines[$0] }.filter { names.contains($0.name) }.map(\.logical)
	}

	func value(_ name: String) -> String? {
		taskLineIndices.lazy.map { lines[$0] }.first { $0.name == name }?.value
	}

	/// `names` の行をすべて `new` に置き換える。元の位置に入れ、なければ部品の先頭側の末尾(入れ子の前)に足す。
	mutating func replace(_ names: Set<String>, with new: [Line]) {
		let task = taskLineIndices
		let old = task.filter { names.contains(lines[$0].name) }
		guard let anchor = old.first ?? insertionPoint(after: task) else { return }
		for i in old.reversed() { lines.remove(at: i) }
		lines.insert(contentsOf: new, at: anchor)
	}

	private func insertionPoint(after task: [Int]) -> Int? {
		guard let begin = lines.firstIndex(where: { $0.logical.uppercased() == "BEGIN:\(kind)" }) else { return nil }
		// 入れ子の前にある最後の行の次。VALARM の後ろに直下の項目がある文書でも、入れ子の中には入らない。
		var i = begin + 1
		while i < lines.count, lines[i].name != "BEGIN", lines[i].name != "END" { i += 1 }
		return i
	}

	func taskLines(_ names: Set<String>) -> [Line] {
		taskLineIndices.map { lines[$0] }.filter { names.contains($0.name) }
	}

	// MARK: 通知

	/// 最初の部品の中の VALARM と、その部品の終わり。
	private var alarmLayout: (alarms: [Range<Int>], end: Int?) {
		var found: [Range<Int>] = [], stack: [String] = [], start = 0
		for (i, line) in lines.enumerated() {
			if line.name == "BEGIN" {
				if stack.last == kind, line.value.uppercased() == "VALARM" { start = i }
				stack.append(line.value.uppercased())
			} else if line.name == "END" {
				let closed = stack.popLast()
				if closed == kind { return (found, i) }
				if closed == "VALARM", stack.last == kind { found.append(start ..< i + 1) }
			}
		}
		return (found, nil)
	}

	var alarms: [[Line]] { alarmLayout.alarms.map { Array(lines[$0]) } }

	mutating func setAlarms(_ new: [[Line]]) {
		let (old, end) = alarmLayout
		guard let anchor = old.first?.lowerBound ?? end else { return }
		for range in old.reversed() { lines.removeSubrange(range) }
		lines.insert(contentsOf: new.joined(), at: anchor)
	}

	/// 別の項目にする。1 回だけ変えた回(別の部品)と通知の番号も、すべて新しくする。
	mutating func renew(uid: String) {
		var stack: [String] = [], alarmIDs: [String: String] = [:]
		for i in lines.indices {
			switch (lines[i].name, stack.last) {
			case ("BEGIN", _): stack.append(lines[i].value.uppercased())
			case ("END", _): stack.removeLast(min(1, stack.count))
			case ("UID", kind): lines[i] = Line("UID:\(uid)")
			case ("UID", "VALARM"), ("X-WR-ALARMUID", "VALARM"):
				// 1 つの通知の 2 つの番号は、同じ値のまま揃える。
				let id = alarmIDs[lines[i].value] ?? UUID().uuidString
				alarmIDs[lines[i].value] = id
				lines[i] = lines[i].replacingValue(id)
			default: break
			}
		}
		// 後で知らせる通知が、写した側の元の通知を指すようにする。
		for i in lines.indices where lines[i].isSnooze {
			if let id = alarmIDs[lines[i].value] { lines[i] = lines[i].replacingValue(id) }
		}
	}

	// MARK: 時間帯

	func timeZones() -> [String: [Line]] {
		var zones: [String: [Line]] = [:], current: [Line] = []
		for line in lines {
			if line.logical.uppercased() == "BEGIN:VTIMEZONE" { current = [line]; continue }
			guard !current.isEmpty else { continue }
			current.append(line)
			if line.logical.uppercased() == "END:VTIMEZONE" {
				if let id = current.first(where: { $0.name == "TZID" })?.value { zones[Self.unescape(id)] = current }
				current = []
			}
		}
		return zones
	}

	/// TZID を使う文書には、その定義が要る(RFC 5545 §3.6.5)。
	mutating func addTimeZone(_ zone: TimeZone, around date: Date) {
		guard timeZones()[zone.identifier] == nil, let begin = lines.firstIndex(where: { $0.logical.uppercased() == "BEGIN:\(kind)" }) else { return }
		lines.insert(contentsOf: zone.definition(around: date).map { Line($0) }, at: begin)
	}

	/// 他の文書から日時を写したとき、その日時が指す VTIMEZONE も持ってくる。
	/// ないと、受け取った側は TZID の意味を決められない。
	mutating func addTimeZones(from other: TaskDocument, usedBy added: [Line]) {
		let mine = timeZones(), theirs = other.timeZones()
		for (id, zone) in theirs.sorted(by: { $0.key < $1.key }) where mine[id] == nil {
			guard added.contains(where: { $0.timeZoneID == id }),
				let begin = lines.firstIndex(where: { $0.logical.uppercased() == "BEGIN:\(kind)" }) else { continue }
			lines.insert(contentsOf: zone, at: begin)
		}
	}
}

/// Swift の `==` は、合成済みと分解された文字(「が」の 2 通りの表し方)を等しいとみなす。
/// サーバーに届いたか、変更があるかの判定に使うと、実際の違いを見落とす。
func sameBytes(_ a: String, _ b: String) -> Bool {
	a.utf8.elementsEqual(b.utf8)
}

func sameBytes(_ a: [String], _ b: [String]) -> Bool {
	a.count == b.count && zip(a, b).allSatisfy { sameBytes($0, $1) }
}

// MARK: - 画面が使う読み書き

public enum TaskEditError: Error, Equatable {
	/// 次の回を決められない繰り返し。STATUS だけ変えると、残りの回がすべて消えるので断る。
	case recurringCompletionUnsupported
}

extension TaskDocument {
	public static func new(uid: String, title: String, now: Date) -> TaskDocument {
		let stamp = utc(now)
		var doc = TaskDocument("""
		BEGIN:VCALENDAR
		VERSION:2.0
		PRODID:-//gigun-dev//caldav ios//EN
		BEGIN:VTODO
		UID:\(uid)
		DTSTAMP:\(stamp)
		CREATED:\(stamp)
		LAST-MODIFIED:\(stamp)
		STATUS:NEEDS-ACTION
		END:VTODO
		END:VCALENDAR
		""")
		doc.setText("SUMMARY", title)
		// 純正は 2001-01-01 からの秒数を並び順に使う(docs/modeling/16)。
		doc.replace(["X-APPLE-SORT-ORDER"], with: [Line("X-APPLE-SORT-ORDER:\(Int(now.timeIntervalSinceReferenceDate))")])
		return doc
	}

	public var uid: String { value("UID") ?? "" }
	public var title: String { value("SUMMARY").map(Self.unescape) ?? "" }
	public var notes: String { value("DESCRIPTION").map(Self.unescape) ?? "" }
	public var isCompleted: Bool { value("STATUS")?.uppercased() == "COMPLETED" }
	/// 済んだか、取りやめた。
	var isClosed: Bool { isCompleted || value("STATUS")?.uppercased() == "CANCELLED" }
	/// 繰り返しは RRULE だけでなく、日付を並べる RDATE だけでも作れる(RFC 5545 §3.8.5.2)。
	/// 1 回だけ変えた繰り返しは、同じ資源に複数の VTODO がある。
	public var isRecurring: Bool { count > 1 || !properties(["RRULE", "RDATE", "RECURRENCE-ID"]).isEmpty }
	/// 題名のほかに、消えると困る中身があるか。
	var hasDetails: Bool {
		let details = [FieldGroup.schedule, .url].flatMap(\.names) + ["LOCATION", "ATTACH", "CATEGORIES"]
		return isRecurring || !notes.isEmpty || !properties(Set(details)).isEmpty || (value("PRIORITY").flatMap { Int($0) } ?? 0) > 0
			|| !alarms.isEmpty
	}
	public var sortOrder: Int? { value("X-APPLE-SORT-ORDER").flatMap { Int($0) } }

	public mutating func setTitle(_ title: String, now: Date) {
		guard !sameBytes(title, self.title) else { return }
		setText("SUMMARY", title)
		touch(now)
	}

	public mutating func setNotes(_ notes: String, now: Date) {
		guard !sameBytes(notes, self.notes) else { return }
		// プロパティごと消すと、純正の端末には古いメモが残り、次の編集で戻ってくる(docs/modeling/06)。
		if notes.isEmpty { replace(["DESCRIPTION"], with: [Line("DESCRIPTION:")]) } else { setText("DESCRIPTION", notes) }
		touch(now)
	}

	public mutating func setSortOrder(_ order: Int, now: Date) {
		guard order != sortOrder else { return }
		replace(["X-APPLE-SORT-ORDER"], with: [Line("X-APPLE-SORT-ORDER:\(order)")])
		touch(now)
	}

	public mutating func reopen(now: Date) {
		guard isCompleted else { return }
		setStatus("NEEDS-ACTION", now)
	}

	/// 繰り返しの項目には `complete` を使う。
	mutating func markCompleted(_ now: Date) {
		setStatus("COMPLETED", now)
		replace(["PERCENT-COMPLETE"], with: [Line("PERCENT-COMPLETE:100")])
		replace(["COMPLETED"], with: [Line("COMPLETED:\(Self.utc(now))")])
	}

	mutating func setStatus(_ status: String, _ now: Date) {
		replace(["STATUS"], with: [Line("STATUS:\(status)")])
		replace(["PERCENT-COMPLETE", "COMPLETED"], with: [])
		touch(now)
	}

	mutating func setText(_ name: String, _ text: String) {
		replace([name], with: text.isEmpty ? [] : [Line("\(name):\(Self.escape(text))")])
	}

	/// 日時を変えた版の番号(RFC 5545 §3.8.7.4)。
	var sequence: Int? { value("SEQUENCE").flatMap { Int($0) } }

	mutating func touch(_ now: Date) {
		let stamp = Self.utc(now)
		replace(["DTSTAMP"], with: [Line("DTSTAMP:\(stamp)")])
		replace(["LAST-MODIFIED"], with: [Line("LAST-MODIFIED:\(stamp)")])
	}

	static func utc(_ date: Date) -> String {
		Calendar.gregorian(.gmt).iCalendarTime(date) + "Z"
	}

	/// RFC 5545 §3.3.11
	static func escape(_ text: String) -> String {
		var out = ""
		for s in text.replacing("\r\n", with: "\n").unicodeScalars {
			switch s {
			case "\\": out += "\\\\"
			case ";": out += "\\;"
			case ",": out += "\\,"
			case "\n", "\r": out += "\\n"
			default: out.unicodeScalars.append(s)
			}
		}
		return out
	}

	static func unescape(_ value: String) -> String {
		var out = String.UnicodeScalarView(), escaped = false
		for s in value.unicodeScalars {
			if escaped {
				out.append(s == "n" || s == "N" ? "\n" : s)
				escaped = false
			} else if s == "\\" {
				escaped = true
			} else {
				out.append(s)
			}
		}
		return String(out)
	}
}
