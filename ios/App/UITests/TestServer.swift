import Foundation

/// 別の端末の代わり。`bun run test/support/in-memory-server.ts` が動いていること。
struct TestServer {
	let url = ProcessInfo.processInfo.environment["CALDAV_TEST_URL"] ?? "http://127.0.0.1:18900"
	private let list = "/dav/calendars/u/tasks/", calendar = "/dav/calendars/u/calendar/"

	private func send(_ method: String, _ path: String, headers: [String: String] = [:], body: String? = nil) async throws -> (Int, String) {
		var request = URLRequest(url: URL(string: url + path)!)
		request.httpMethod = method
		request.httpBody = body.map { Data($0.utf8) }
		request.cachePolicy = .reloadIgnoringLocalCacheData
		request.setValue("Basic " + Data("u:p".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
		for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
		let (data, response) = try await URLSession.shared.data(for: request)
		return ((response as! HTTPURLResponse).statusCode, String(decoding: data, as: UTF8.self))
	}

	private func paths(in home: String? = nil) async throws -> [String] {
		let (_, body) = try await send("PROPFIND", home ?? list, headers: ["Depth": "1"])
		return body.matches(of: /<d:href>([^<]+\.ics)<\/d:href>/).map { String($0.1) }
	}

	func removeAll() async throws { for path in try await paths() { _ = try await send("DELETE", path) } }

	/// 並び順どおりの題名。
	func items() async throws -> [String] {
		var found: [(Int, String)] = []
		for path in try await paths() {
			let text = try await send("GET", path).1
			func value(_ name: String) -> String? { text.split(whereSeparator: \.isNewline).first { $0.hasPrefix(name + ":") }.map { String($0.dropFirst(name.count + 1)) } }
			let done = value("STATUS") == "COMPLETED" ? "✓" : ""
			found.append((value("X-APPLE-SORT-ORDER").flatMap { Int($0) } ?? .max, done + (value("SUMMARY") ?? "")))
		}
		return found.sorted { $0 < $1 }.map(\.1)
	}

	/// 題名の項目か予定の全文。
	func text(of title: String) async throws -> String? {
		for path in try await paths() + paths(in: calendar) {
			let text = try await send("GET", path).1
			if text.contains("SUMMARY:\(title)\r\n") { return text }
		}
		return nil
	}

	private let work = "/dav/calendars/u/work/"

	/// 移す先にする、もう 1 つのリスト。
	func addWorkList() async throws {
		_ = try await send("MKCOL", work, headers: ["Content-Type": "application/xml"], body: """
		<mkcol xmlns="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav"><set><prop><resourcetype><collection/><C:calendar/></resourcetype>\
		<C:supported-calendar-component-set><C:comp name="VTODO"/></C:supported-calendar-component-set><displayname>Work</displayname></prop></set></mkcol>
		""")
	}
	/// 中身も消す。テスト用サーバーは、リストを消しても中身を覚えている。
	func removeWorkList() async throws {
		for path in try await paths(in: work) { _ = try await send("DELETE", path) }
		_ = try await send("DELETE", work)
	}
	func workTexts() async throws -> [String] {
		var texts: [String] = []
		for path in try await paths(in: work) { texts.append(try await send("GET", path).1) }
		return texts
	}

	/// 毎日の繰り返しで、期日は 3 日前。
	func addOverdueDaily(_ title: String) async throws {
		let day = Date(timeIntervalSinceNow: -3 * 86400).formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
		let lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//caldav//ui test//EN", "BEGIN:VTODO", "UID:\(title)", "DTSTAMP:20261225T000000Z", "SUMMARY:\(title)",
			"DTSTART;VALUE=DATE:\(day)", "DUE;VALUE=DATE:\(day)", "RRULE:FREQ=DAILY", "END:VTODO", "END:VCALENDAR", ""]
		_ = try await send("PUT", list + title + ".ics", headers: ["Content-Type": "text/calendar; charset=utf-8"], body: lines.joined(separator: "\r\n"))
	}

	private func utc(in seconds: TimeInterval) -> String {
		Date(timeIntervalSinceNow: seconds).formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)T\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)Z", timeZone: .gmt, calendar: Calendar(identifier: .gregorian)))
	}
	private let alarm = ["BEGIN:VALARM", "ACTION:DISPLAY", "DESCRIPTION:Reminder", "TRIGGER:PT0S", "END:VALARM"]

	/// 期日と同じ時刻に鳴る。
	func addTask(_ title: String, dueIn seconds: TimeInterval) async throws {
		let due = utc(in: seconds)
		let lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//caldav//ui test//EN", "BEGIN:VTODO", "UID:\(title)", "DTSTAMP:20261225T000000Z", "SUMMARY:\(title)", "DTSTART:\(due)", "DUE:\(due)"] + alarm + ["END:VTODO", "END:VCALENDAR", ""]
		_ = try await send("PUT", list + title + ".ics", headers: ["Content-Type": "text/calendar; charset=utf-8"], body: lines.joined(separator: "\r\n"))
	}

	/// 東京駅に着くと鳴る。形は純正と同じ。
	func addTaskAtStation(_ title: String) async throws {
		let lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//caldav//ui test//EN", "BEGIN:VTODO", "UID:\(title)", "DTSTAMP:20261225T000000Z", "SUMMARY:\(title)",
			"BEGIN:VALARM", "ACTION:DISPLAY", "DESCRIPTION:Reminder", "TRIGGER;VALUE=DATE-TIME:19760401T005545Z", "UID:place", "X-APPLE-PROXIMITY:ARRIVE",
			"X-APPLE-STRUCTURED-LOCATION;VALUE=URI;X-APPLE-RADIUS=150;X-APPLE-REFERENCEFRAME=1;X-TITLE=Tokyo Station:geo:35.681072,139.767427", "END:VALARM", "END:VTODO", "END:VCALENDAR", ""]
		_ = try await send("PUT", list + title + ".ics", headers: ["Content-Type": "text/calendar; charset=utf-8"], body: lines.joined(separator: "\r\n"))
	}

	/// 始まりの時刻に鳴る。
	func addEvent(_ title: String, startsIn seconds: TimeInterval) async throws {
		let lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//caldav//ui test//EN", "BEGIN:VEVENT", "UID:\(title)", "DTSTAMP:20261225T000000Z", "SUMMARY:\(title)", "DTSTART:\(utc(in: seconds))", "DURATION:PT1H"] + alarm + ["END:VEVENT", "END:VCALENDAR", ""]
		_ = try await send("PUT", calendar + title + ".ics", headers: ["Content-Type": "text/calendar; charset=utf-8"], body: lines.joined(separator: "\r\n"))
	}

	/// 今日の予定をすべて入れ替える。時刻は「0900」の形。
	func setEvents(_ events: [(title: String, start: String, end: String)], repeating rule: String = "FREQ=DAILY;COUNT=2") async throws {
		for path in try await paths(in: calendar) { _ = try await send("DELETE", path) }
		let day = Date.now.formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
		for event in events {
			let lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//caldav//ui test//EN", "BEGIN:VEVENT", "UID:\(event.title)", "DTSTAMP:20261225T000000Z", "SUMMARY:\(event.title)",
				"DTSTART:\(day)T\(event.start)00", "DTEND:\(day)T\(event.end)00", "RRULE:\(rule)", "END:VEVENT", "END:VCALENDAR", ""]
			_ = try await send("PUT", calendar + event.title + ".ics", headers: ["Content-Type": "text/calendar; charset=utf-8"], body: lines.joined(separator: "\r\n"))
		}
	}

	/// 予定の全文。
	func events() async throws -> [String] {
		var found: [String] = []
		for path in try await paths(in: calendar) { found.append(try await send("GET", path).1) }
		return found
	}

	func rename(_ title: String, to new: String) async throws {
		for path in try await paths() + paths(in: calendar) {
			let text = try await send("GET", path).1
			guard text.contains("SUMMARY:\(title)\r\n") else { continue }
			_ = try await send("PUT", path, headers: ["Content-Type": "text/calendar; charset=utf-8"], body: text.replacingOccurrences(of: "SUMMARY:\(title)\r\n", with: "SUMMARY:\(new)\r\n"))
		}
	}
}
