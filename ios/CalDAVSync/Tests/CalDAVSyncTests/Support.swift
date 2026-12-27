import Foundation
import Synchronization
@testable import CalDAVSync

let list = "/dav/calendars/u/tasks/"
let home = "/dav/calendars/u/"
let now = Date(timeIntervalSinceReferenceDate: 819_765_685)

let tokyo = TimeZone(identifier: "Asia/Tokyo")!
func date(_ text: String, _ zone: TimeZone = tokyo) -> Date { Calendar.gregorian(zone).date(iCalendar: text)! }

func vevent(_ lines: String...) -> String {
	(["BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:VEVENT", "UID:e"] + lines + ["END:VEVENT", "END:VCALENDAR"]).map { $0 + "\r\n" }.joined()
}

func ics(_ uid: String, _ lines: String...) -> String { ics(uid, lines) }
func ics(_ uid: String, _ lines: [String]) -> String {
	(["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//caldav//client-sync//EN", "BEGIN:VTODO", "UID:\(uid)",
		"DTSTAMP:20261224T000000Z"] + lines + ["END:VTODO", "END:VCALENDAR"]).map { $0 + "\r\n" }.joined()
}

struct Exchange: Decodable, Sendable {
	struct Request: Decodable, Sendable { var method: String, path: String, headers: [String: String]?, body: String? }
	struct Response: Decodable, Sendable { var status: Int, etag: String?, location: String?, body: String }
	var note: String, request: Request, response: Response
}

struct MergeCase: Decodable, Sendable, CustomTestStringConvertible {
	var name: String, base: [String], local: [String]?, remote: [String]?, result: [String]?, conflicts: [String]
	var testDescription: String { name }
}

import Testing

/// サーバーのテストと同じファイルを読む。写しを持つと、片方だけが古くなる。
enum Fixtures {
	static let directory = URL(filePath: #filePath).appending(path: "../../../../../test/fixtures/client-sync").standardizedFileURL
	static func exchanges() throws -> [String: [Exchange]] {
		try JSONDecoder().decode([String: [Exchange]].self, from: Data(contentsOf: directory.appending(path: "exchanges.json")))
	}
	static func mergeCases() throws -> [MergeCase] {
		try JSONDecoder().decode([MergeCase].self, from: Data(contentsOf: directory.appending(path: "merge.json")))
	}
}

/// 記録した応答を順に返し、要求が記録と同じであることも確かめる。
final class ReplayTransport: Transport {
	private let remaining: Mutex<[Exchange]>
	init(_ exchanges: [Exchange]) { remaining = Mutex(exchanges) }
	var isDone: Bool { remaining.withLock(\.isEmpty) }

	func send(_ request: DAVRequest) async throws -> DAVResponse {
		let next = try #require(remaining.withLock { $0.isEmpty ? nil : $0.removeFirst() }, "余分な要求: \(request.method) \(request.path)")
		#expect(request.method == next.request.method, "\(next.note)")
		#expect(request.path == next.request.path, "\(next.note)")
		#expect(request.headers == next.request.headers ?? [:], "\(next.note)")
		#expect(request.body == next.request.body, "\(next.note)")
		var headers: [String: String] = [:]
		headers["etag"] = next.response.etag
		headers["location"] = next.response.location
		return DAVResponse(status: next.response.status, headers: headers, body: Data(next.response.body.utf8))
	}
}

/// 失敗を起こせる小さなサーバー。応答の形は記録と照合してある(ServerModelTests)。
final class FakeServer: Sendable {
	enum Fault: Sendable { case none, status(Int, retryAfter: String? = nil), requestLost, responseLost }
	struct State {
		var items: [String: (text: String, etag: String)] = [:]
		var log: [(revision: Int, href: String)] = []
		var revision = 0
		var minimumToken = 0
		var requests: [DAVRequest] = []
		/// 項目の中のプロパティだけが 500 になる項目。
		var unreadable: Set<String> = []
		var lists = [list: "Tasks"]
	}
	let state = Mutex(State())
	private let fault: Mutex<@Sendable (DAVRequest) -> Fault> = Mutex { _ in .none }

	func onRequest(_ body: @escaping @Sendable (DAVRequest) -> Fault) { fault.withLock { $0 = body } }
	func text(_ href: String) -> String? { state.withLock { $0.items[href]?.text } }
	func etag(_ href: String) -> String? { state.withLock { $0.items[href]?.etag } }
	func put(_ href: String, _ text: String) { state.withLock { Self.store(&$0, href, text) } }
	func remove(_ href: String) { state.withLock { Self.store(&$0, href, nil) } }
	func expireTokens() { state.withLock { $0.minimumToken = $0.revision + 1; $0.revision += 1 } }
	func requests(_ method: String) -> [DAVRequest] { state.withLock { $0.requests.filter { $0.method == method } } }

	private static func store(_ state: inout State, _ href: String, _ text: String?) {
		state.revision += 1
		state.items[href] = text.map { ($0, "\"r\(state.revision)\"") }
		state.log.append((state.revision, href))
	}

	func handle(_ request: DAVRequest) throws -> DAVResponse {
		let fault = fault.withLock { $0 }(request)
		switch fault {
		case .requestLost: throw URLError(.networkConnectionLost)
		case .status(let code, let after):
			state.withLock { $0.requests.append(request) }
			return DAVResponse(status: code, headers: after.map { ["retry-after": $0] } ?? [:])
		case .none, .responseLost:
			let response = state.withLock { state in
				state.requests.append(request)
				return Self.respond(&state, request)
			}
			if case .responseLost = fault { throw URLError(.timedOut) }
			return response
		}
	}

	private static func respond(_ state: inout State, _ request: DAVRequest) -> DAVResponse {
		let existing = state.items[request.path]
		let body = request.body ?? ""
		func matches() -> Bool {
			if request.headers["if-none-match"] == "*" { return existing == nil }
			if let etag = request.headers["if-match"] { return existing?.etag == etag }
			return true
		}
		switch request.method {
		case "PUT":
			guard state.lists.keys.contains(where: request.path.hasPrefix) else { return DAVResponse(status: 404) }
			guard matches() else { return DAVResponse(status: 412) }
			guard body.hasPrefix("BEGIN:VCALENDAR") else { return DAVResponse(status: 403) }
			let uid = TaskDocument(body).uid
			if state.items.contains(where: { $0.key != request.path && TaskDocument($0.value.text).uid == uid }) { return DAVResponse(status: 409) }
			store(&state, request.path, body)
			return DAVResponse(status: existing == nil ? 201 : 204, headers: ["etag": state.items[request.path]!.etag])
		case "DELETE":
			guard existing != nil else { return DAVResponse(status: 404) }
			guard matches() else { return DAVResponse(status: 412) }
			store(&state, request.path, nil)
			return DAVResponse(status: 204)
		case "PROPFIND":
			let items = state.lists.sorted { $0.key < $1.key }.map { href, name in
				"<d:response><d:href>\(href)</d:href><d:propstat><d:prop><d:resourcetype><d:collection/><c:calendar/></d:resourcetype><d:displayname>\(name)</d:displayname><d:sync-token>t:\(state.revision)</d:sync-token></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
			}
			return multistatus("<d:response><d:href>\(home)</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>" + items.joined())
		case "REPORT" where state.lists[request.path] == nil: return DAVResponse(status: 404)
		case "REPORT" where body.contains("sync-collection"):
			let token = body.firstMatch(of: /sync-token>([^<]*)</).map { String($0.1) } ?? ""
			var hrefs = Set(state.items.keys.filter { $0.hasPrefix(request.path) })
			if !token.isEmpty {
				guard let since = Int(token.replacing("t:", with: "")), since >= state.minimumToken else {
					return DAVResponse(status: 403, body: Data(#"<d:error xmlns:d="DAV:"><d:valid-sync-token/></d:error>"#.utf8))
				}
				hrefs = Set(state.log.filter { $0.revision > since && $0.href.hasPrefix(request.path) }.map(\.href))
			}
			return multistatus(hrefs.sorted().map { item(state, $0, data: false) }.joined() + "<d:sync-token>t:\(state.revision)</d:sync-token>")
		case "REPORT":
			return multistatus(body.matches(of: /<d:href>([^<]+)</).map { item(state, String($0.1), data: true) }.joined())
		default: return DAVResponse(status: 405)
		}
	}

	private static func multistatus(_ inner: String) -> DAVResponse {
		DAVResponse(status: 207, body: Data(#"<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">\#(inner)</d:multistatus>"#.utf8))
	}

	private static func item(_ state: State, _ href: String, data: Bool) -> String {
		guard let found = state.items[href] else {
			return "<d:response><d:href>\(href)</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>"
		}
		if state.unreadable.contains(href) {
			return "<d:response><d:href>\(href)</d:href><d:propstat><d:prop><d:getetag/></d:prop><d:status>HTTP/1.1 500 Internal Server Error</d:status></d:propstat></d:response>"
		}
		let text = found.text.replacing("&", with: "&amp;").replacing("<", with: "&lt;")
		return "<d:response><d:href>\(href)</d:href><d:propstat><d:prop><d:getetag>\(found.etag)</d:getetag>"
			+ (data ? "<c:calendar-data>\(text)</c:calendar-data>" : "")
			+ "</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
	}
}

struct FakeTransport: Transport {
	let server: FakeServer
	func send(_ request: DAVRequest) async throws -> DAVResponse { try server.handle(request) }
}

/// 保存先をファイルに置いた端末。`relaunch` でアプリの終了と起動を真似る。
final class Device {
	let path = FileManager.default.temporaryDirectory.appending(path: "caldavsync-\(UUID().uuidString).sqlite").path
	private(set) var store: TaskStore
	private(set) var engine: SyncEngine
	private let transport: any Transport

	init(_ transport: any Transport) async throws {
		self.transport = transport
		store = try TaskStore(path: path)
		engine = SyncEngine(store: store, transport: transport, list: list)
		try await store.addList(list)
	}

	convenience init(_ server: FakeServer) async throws { try await self.init(FakeTransport(server: server)) }

	deinit { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }

	func relaunch() throws {
		store = try TaskStore(path: path)
		engine = SyncEngine(store: store, transport: transport, list: list)
	}

	func titles() async throws -> [String] {
		try await store.items(in: list).map { TaskDocument($0.current ?? "").title }.sorted()
	}
	func set(_ href: String, _ text: String) async throws { try await store.edit(href) { $0 = TaskDocument(text) } }
}
