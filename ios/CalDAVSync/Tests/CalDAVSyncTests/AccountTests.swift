import Foundation
import Synchronization
import Testing
@testable import CalDAVSync

private struct StubTransport: Transport {
	let respond: @Sendable (DAVRequest) throws -> DAVResponse
	func send(_ request: DAVRequest) async throws -> DAVResponse { try respond(request) }
}

private func multistatus(_ inner: String) -> DAVResponse {
	DAVResponse(status: 207, body: Data(#"<D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">\#(inner)</D:multistatus>"#.utf8))
}

private func resource(_ href: String, _ properties: String) -> String {
	"<D:response><D:href>\(href)</D:href><D:propstat><D:prop>\(properties)</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
}

@Suite struct ServerAddressTests {
	@Test(arguments: [
		("caldav.example.com", "https://caldav.example.com", "/.well-known/caldav"),
		(" https://example.com:8443/ ", "https://example.com:8443", "/.well-known/caldav"),
		("https://example.com/dav/", "https://example.com", "/dav/"),
		("http://127.0.0.1:18900", "http://127.0.0.1:18900", "/.well-known/caldav"),
	])
	func `サーバーの欄を読む`(_ input: String, _ origin: String, _ start: String) throws {
		let address = try ServerAddress(server: input, userName: "u")
		#expect(address.origin.absoluteString == origin)
		#expect(address.start == start)
	}

	@Test(arguments: ["", "http://example.com", "https://u:p@example.com", "ftp://example.com", "https://"])
	func `暗号化しない相手や、秘密を含む URL は受け取らない`(_ input: String) {
		#expect(throws: AccountSetupError.invalidServer) { try ServerAddress(server: input, userName: "u") }
	}

	@Test func `Basic の区切りと取り違える名前は受け取らない`() {
		#expect(throws: AccountSetupError.invalidUserName) { try ServerAddress(server: "example.com", userName: "a:b") }
	}
}

@Suite struct AccountDiscoveryTests {
	private let address = try! ServerAddress(server: "caldav.test", userName: "u")

	@Test func `記録した応答をたどり、タスクのリストとカレンダーを見つける`() async throws {
		let replay = ReplayTransport(try #require(try Fixtures.exchanges()["アカウントの追加"]))
		let account = try await AccountDiscovery(address: address, transport: replay).run()
		#expect(replay.isDone)
		#expect(account.home == home)
		#expect(account.lists.filter(\.holdsTasks).map(\.href) == [list])
		#expect(account.lists.filter(\.holdsEvents).map(\.href) == [home + "calendar/"])
		#expect(account.lists.first?.isWritable == true)
	}

	@Test func `別のサーバーへの転送には従わず、相手の名前を知らせる`() async {
		let requests = Mutex(0)
		let transport = StubTransport { _ in
			requests.withLock { $0 += 1 }
			return DAVResponse(status: 301, headers: ["location": "https://evil.example/dav/"])
		}
		await #expect(throws: AccountSetupError.redirectedElsewhere("evil.example")) { try await AccountDiscovery(address: address, transport: transport).run() }
		#expect(requests.withLock { $0 } == 1)
	}

	@Test(arguments: ["https://caldav.test:443/dav/", "https://CALDAV.test/dav/", "/dav/"])
	func `同じサーバーへの転送は、書き方が違っても従う`(_ location: String) async throws {
		let transport = StubTransport { request in
			switch request.path {
			case "/dav/": multistatus(resource("/dav/", "<D:current-user-principal><D:href>/p/</D:href></D:current-user-principal>"))
			case "/p/": multistatus(resource("/p/", "<C:calendar-home-set><D:href>/h/</D:href></C:calendar-home-set>"))
			case "/h/": multistatus(resource("/h/", "<D:resourcetype><D:collection/></D:resourcetype>"))
			default: DAVResponse(status: 301, headers: ["location": location])
			}
		}
		#expect(try await AccountDiscovery(address: address, transport: transport).run().home == "/h/")
	}

	@Test(arguments: [(401, AccountSetupError.wrongCredentials), (503, .unavailable), (404, .notCalDAV), (200, .notCalDAV)])
	func `失敗の理由を分けて知らせる`(_ status: Int, _ expected: AccountSetupError) async {
		await #expect(throws: expected) { try await AccountDiscovery(address: address, transport: StubTransport { _ in DAVResponse(status: status) }).run() }
	}

	@Test func `置き場所が転送されたら、転送先を覚える`() async throws {
		let transport = StubTransport { request in
			switch request.path {
			case "/p/": multistatus(resource("/p/", "<C:calendar-home-set><D:href>/home</D:href></C:calendar-home-set>"))
			case "/home": DAVResponse(status: 301, headers: ["location": "/home/"])
			case "/home/": multistatus(resource("/home/", "<D:resourcetype><D:collection/></D:resourcetype>"))
			default: multistatus(resource("/", "<D:current-user-principal><D:href>/p/</D:href></D:current-user-principal>"))
			}
		}
		// 同期は転送に従わないので、元の場所を覚えると毎回失敗する。
		#expect(try await AccountDiscovery(address: address, transport: transport).run().home == "/home/")
	}

	@Test func `転送が輪になっていても終わる`() async {
		let transport = StubTransport { DAVResponse(status: 302, headers: ["location": $0.path]) }
		await #expect(throws: AccountSetupError.notCalDAV) { try await AccountDiscovery(address: address, transport: transport).run() }
	}

	@Test func `種類の指定がないリストは両方に使え、予定だけのリストは区別し、権限がなければ読み取り専用にする`() throws {
		let calendar = "<D:resourcetype><D:collection/><C:calendar/></D:resourcetype>"
		let body = multistatus(
			resource("/h/", "<D:resourcetype><D:collection/></D:resourcetype>")
				+ resource("https://caldav.test/h/any", calendar)
				+ resource("/h/events/", calendar + #"<C:supported-calendar-component-set><C:comp name="VEVENT"/></C:supported-calendar-component-set>"#)
				+ resource("/h/shared/", calendar + "<D:displayname>共有</D:displayname><D:current-user-privilege-set><D:privilege><D:read/></D:privilege></D:current-user-privilege-set>")
		).body
		let lists = try Multistatus(body).taskLists
		#expect(lists.map(\.href) == ["/h/any/", "/h/events/", "/h/shared/"])
		#expect(lists.map(\.holdsTasks) == [true, false, true])
		#expect(lists.map(\.holdsEvents) == [true, true, true])
		#expect(lists.map(\.name) == ["any", "events", "共有"])
		#expect(lists.map(\.isWritable) == [true, true, false])
	}
}

@Suite struct AccountSyncTests {
	private let work = home + "work/"

	private func make() throws -> (FakeServer, TaskStore, AccountSync) {
		let server = FakeServer(), store = try TaskStore(path: ":memory:")
		return (server, store, AccountSync(store: store, transport: FakeTransport(server: server), home: home))
	}

	@Test func `すべてのリストを揃え、変化のないリストには問い合わせない`() async throws {
		let (server, store, sync) = try make()
		server.state.withLock { $0.lists[work] = "仕事" }
		server.put(work + "a.ics", ics("a", "SUMMARY:A"))
		#expect(try await sync.sync() == .finished)
		#expect(try await store.lists().map(\.name) == ["Tasks", "仕事"])
		#expect(try await store.items(in: work).count == 1)
		let before = server.requests("REPORT").count
		#expect(try await sync.sync() == .finished)
		#expect(server.requests("REPORT").count == before)
	}

	@Test func `消えたリストは端末からも消すが、送っていない変更があれば残す`() async throws {
		let (server, store, sync) = try make()
		server.state.withLock { $0.lists[work] = "仕事" }
		#expect(try await sync.sync() == .finished)
		server.state.withLock { $0.lists = [:] }
		try await store.create(title: "未送信", in: work, now: now)
		#expect(try await sync.sync() == .finished)
		#expect(try await store.lists().map(\.href) == [work])
		#expect(try await store.lists().map(\.isMissing) == [true])
		#expect(try await store.items(in: work).count == 1)
		// 戻ってきたら、また送る。
		server.state.withLock { $0.lists[work] = "仕事" }
		#expect(try await sync.sync() == .finished)
		#expect(try await store.lists().map(\.isMissing) == [false])
		#expect(server.state.withLock { $0.items.count } == 1)
	}

	@Test(arguments: [500, 404, 200])
	func `一覧を読めないとき、リストが空になったとはみなさない`(_ status: Int) async throws {
		let (server, store, sync) = try make()
		#expect(try await sync.sync() == .finished)
		server.onRequest { $0.method == "PROPFIND" ? .status(status) : .none }
		#expect(try await sync.sync() == .retry(after: nil))
		#expect(try await store.lists().count == 1)
	}

	@Test(arguments: [(207, ""), (503, resource("/dav/calendars/u/", "<D:resourcetype><D:collection/></D:resourcetype>"))])
	func `形は正しくても、空の応答や失敗の応答では消さない`(_ status: Int, _ body: String) async throws {
		let (_, store, sync) = try make()
		#expect(try await sync.sync() == .finished)
		let broken = AccountSync(store: store, transport: StubTransport { _ in DAVResponse(status: status, body: multistatus(body).body) }, home: home)
		#expect(try await broken.sync() == .retry(after: nil))
		#expect(try await store.lists().count == 1)
	}

	@Test(arguments: [
		"<D:status>HTTP/1.1 503 Service Unavailable</D:status>",
		"<D:propstat><D:prop><D:resourcetype/></D:prop><D:status>HTTP/1.1 500 Error</D:status></D:propstat>",
		"<D:propstat><D:prop><D:resourcetype><D:collection/><C:calendar/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat><D:propstat><D:prop><C:supported-calendar-component-set/></D:prop><D:status>HTTP/1.1 500 Error</D:status></D:propstat>",
	])
	func `一覧の中で 1 つだけ読めないリストを、消えたとも変わったともみなさない`(_ inner: String) async throws {
		let (server, store, sync) = try make()
		server.put(list + "a.ics", ics("a", "SUMMARY:A"))
		#expect(try await sync.sync() == .finished)
		let before = try await store.lists()
		let transport = StubTransport { request in
			guard request.method == "PROPFIND" else { return DAVResponse(status: 503) }
			return multistatus(resource(home, "<D:resourcetype><D:collection/></D:resourcetype>") + "<D:response><D:href>\(list)</D:href>\(inner)</D:response>")
		}
		_ = try await AccountSync(store: store, transport: transport, home: home).sync()
		#expect(try await store.lists() == before)
		#expect(try await store.items(in: list).count == 1)
	}

	@Test func `1 つのリストの失敗で、他のリストを止めない`() async throws {
		let (server, store, sync) = try make()
		server.state.withLock { $0.lists[work] = "仕事" }
		#expect(try await sync.sync() == .finished)
		try await store.create(title: "A", in: list, now: now)
		try await store.create(title: "B", in: work, now: now)
		server.onRequest { [list = list] in $0.method == "PUT" && $0.path.hasPrefix(list) ? .status(503, retryAfter: "7") : .none }
		#expect(try await sync.sync() == .retry(after: 7))
		#expect(server.state.withLock { $0.items.count } == 1)
	}
}

/// 時計と待ち時間を手で進める。
private final class Clock: Sendable {
	private struct State { var now = Date(timeIntervalSince1970: 0); var sleeps: [TimeInterval] = []; var sleeper: CheckedContinuation<Void, Never>? }
	private let state = Mutex(State())
	var now: Date { state.withLock(\.now) }
	var sleeps: [TimeInterval] { state.withLock(\.sleeps) }
	func advance(_ seconds: TimeInterval) { state.withLock { $0.now += seconds } }
	func sleep(_ seconds: TimeInterval) async throws {
		await withTaskCancellationHandler {
			await withCheckedContinuation { continuation in
				state.withLock { $0.sleeps.append(seconds); $0.sleeper = continuation }
				if Task.isCancelled { wake() }
			}
		} onCancel: { wake() }
		try Task.checkCancellation()
	}
	func wake() { state.withLock { let s = $0.sleeper; $0.sleeper = nil; return s }?.resume() }
	func waitForSleep(_ count: Int) async { while state.withLock({ $0.sleeps.count < count || $0.sleeper == nil }) { await Task.yield() } }
}

@Suite(.timeLimit(.minutes(1))) struct SyncSchedulerTests {
	private let clock = Clock()
	private let store = try! TaskStore(path: ":memory:")

	private func scheduler(_ script: [SyncOutcome]) -> SyncScheduler {
		let (clock, script, calls) = (clock, Script(script), self.counter)
		return SyncScheduler(store: store, now: { clock.now }, sleep: { try await clock.sleep($0) }, jitter: { 1 }) {
			calls.add()
			return script.next()
		}
	}

	private final class Script: Sendable {
		private let rest: Mutex<[SyncOutcome]>
		init(_ outcomes: [SyncOutcome]) { rest = Mutex(outcomes) }
		func next() -> SyncOutcome { rest.withLock { $0.isEmpty ? .finished : $0.removeFirst() } }
	}
	private final class Counter: Sendable {
		private let n = Mutex(0)
		func add() { n.withLock { $0 += 1 } }
		var value: Int { n.withLock { $0 } }
	}
	private let counter = Counter()

	@Test func `失敗が続くほど間を空け、揃ったら元に戻す`() async throws {
		let s = scheduler([.retry(after: nil), .retry(after: nil), .retry(after: nil), .finished, .retry(after: nil)])
		try await s.request()
		for n in 1 ... 3 { await clock.waitForSleep(n); clock.wake() }
		while await s.status != .idle { await Task.yield() }
		try await s.request()
		await clock.waitForSleep(4)
		#expect(clock.sleeps == [5, 10, 20, 5])
		await s.stop()
	}

	@Test func `間隔には上限がある`() {
		var schedule = RetrySchedule()
		let waits = (0 ..< 20).map { _ in schedule.next(jitter: 1) }
		#expect(waits.last == 900)
		#expect(waits == waits.sorted())
		#expect(schedule.next(jitter: 0) == 450)
	}

	@Test func `待っている間に編集があれば、待たずに試す`() async throws {
		let s = scheduler([.retry(after: nil), .finished])
		try await s.request()
		await clock.waitForSleep(1)
		#expect(await s.status == .waiting)
		try await s.request()
		#expect(counter.value == 2)
		#expect(await s.status == .idle)
		// 前の待ちは残っていない。残っていれば、ここで 3 回目が動く。
		clock.wake()
		for _ in 0 ..< 1000 { await Task.yield() }
		#expect(counter.value == 2)
	}

	@Test func `サーバーが時刻を指定したら、編集があってもそれより前には送らない`() async throws {
		let s = scheduler([.retry(after: 60), .finished])
		try await s.request()
		await clock.waitForSleep(1)
		#expect(clock.sleeps == [60])
		try await s.request()
		#expect(counter.value == 1)
		clock.advance(61)
		try await s.request()
		#expect(counter.value == 2)
	}

	@Test func `パスワードが違えば止まり、入れ直すと動く`() async throws {
		let s = scheduler([.needsCredentials, .finished])
		try await s.request()
		try await s.request()
		#expect(counter.value == 1)
		#expect(await s.status == .needsCredentials)
		try await s.credentialsChanged()
		#expect(await s.status == .idle)
	}

	@Test func `端末にパスワードがなければ、やり直さずに入れ直しを求める`() async throws {
		struct NoPassword: Transport {
			func send(_: DAVRequest) async throws -> DAVResponse { throw MissingCredentials() }
		}
		let store = try TaskStore(path: ":memory:")
		#expect(try await AccountSync(store: store, transport: NoPassword(), home: "/h/").sync() == .needsCredentials)
		try await store.addList("/h/l/")
		#expect(try await SyncEngine(store: store, transport: NoPassword(), list: "/h/l/").sync() == .needsCredentials)
	}

	@Test func `止め終えたときには、動いていた同期も終わっている`() async throws {
		let (clock, started, ended) = (clock, Counter(), Counter())
		let s = SyncScheduler(store: store, now: { clock.now }, sleep: { try await clock.sleep($0) }, jitter: { 1 }) {
			started.add()
			while !Task.isCancelled { await Task.yield() }
			for _ in 0 ..< 1000 { await Task.yield() }
			ended.add()
			return .finished
		}
		let running = Task { try await s.request() }
		while started.value == 0 { await Task.yield() }
		await s.stop()
		#expect(ended.value == 1)
		_ = await running.result
	}

	@Test func `同期の途中で止めたら、やり直しを予約しない`() async throws {
		let (clock, started) = (clock, Counter())
		let s = SyncScheduler(store: store, now: { clock.now }, sleep: { try await clock.sleep($0) }, jitter: { 1 }) {
			started.add()
			if started.value > 1 { return .finished }
			// 通信は、中断されると失敗を返す。
			while !Task.isCancelled { await Task.yield() }
			return .retry(after: nil)
		}
		let running = Task { try await s.request() }
		while started.value == 0 { await Task.yield() }
		await s.stop()
		_ = await running.result
		#expect(await s.status == .idle)
		try await s.request()
		#expect(started.value == 1)
	}

	@Test func `1 日を超えて送れないときだけ知らせる`() async throws {
		let s = scheduler([.retry(after: nil), .retry(after: nil), .finished])
		try await s.request()
		clock.advance(86000)
		#expect(try await !store.isOverdue(now: clock.now))
		try await s.request() // 続けて失敗しても、最初の時刻から数える。
		clock.advance(500)
		#expect(try await store.isOverdue(now: clock.now))
		try await s.request()
		#expect(try await !store.isOverdue(now: clock.now))
	}
}
