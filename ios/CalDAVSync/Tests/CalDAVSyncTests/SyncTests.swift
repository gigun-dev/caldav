import Foundation
import Synchronization
import Testing
@testable import CalDAVSync

private let a = list + "a.ics"
private let original = ics("a", "SUMMARY:牛乳を買う", "STATUS:NEEDS-ACTION")

/// サーバーのアプリから記録した応答を再生し、端末が送る要求まで一致することを確かめる。
@Suite struct RecordedExchangeTests {
	private func device(_ name: String, skip: Int, seed: Bool) async throws -> (Device, ReplayTransport) {
		let all = try #require(try Fixtures.exchanges()[name])
		let replay = ReplayTransport(Array(all.dropFirst(skip)))
		let device = try await Device(replay)
		if seed {
			let etag = try #require(all[0].response.etag)
			let token = all.lazy.compactMap { $0.response.body.firstMatch(of: /<d:sync-token>([^<]+)</) }.first.map { String($0.1) } ?? "t"
			try await device.store.apply([.changed(href: a, ServerCopy(text: original, etag: etag))], token: token, present: nil, to: list)
		}
		return (device, replay)
	}

	@Test func `最初の取得と、続きの取得`() async throws {
		let (device, replay) = try await device("最初の取得と、続きの取得", skip: 1, seed: false)
		#expect(try await device.engine.sync() == .finished)
		#expect(try await device.titles() == ["牛乳を買う"])
		#expect(try await device.engine.sync() == .finished)
		#expect(replay.isDone)
	}

	@Test func `衝突したら合わせて送り直し、自分の変更は取り直さない`() async throws {
		let (device, replay) = try await device("端末とサーバーで別の項目を変えた", skip: 3, seed: true)
		try await device.set(a, ics("a", "SUMMARY:豆乳を買う", "STATUS:NEEDS-ACTION"))
		#expect(try await device.engine.sync() == .finished)
		#expect(replay.isDone)
		#expect(try await device.store.item(a)?.current == ics("a", "SUMMARY:豆乳を買う", "DESCRIPTION:低脂肪", "STATUS:NEEDS-ACTION"))
	}

	@Test func `並び順しか変わっていなければ、新しい ETag で削除を通す`() async throws {
		let all = try #require(try Fixtures.exchanges()["削除"])
		// 応答が届かず送り直す場面は LostResponseTests で確かめる。
		let replay = ReplayTransport(all.enumerated().filter { $0.offset >= 3 && $0.offset != 6 }.map(\.element))
		let device = try await Device(replay)
		let token = try #require(all[1].response.body.firstMatch(of: /<d:sync-token>([^<]+)</)).1
		try await device.store.apply([.changed(href: a, ServerCopy(text: original, etag: all[0].response.etag!))], token: String(token), present: nil, to: list)
		try await device.store.delete(a)
		#expect(try await device.engine.sync() == .finished)
		#expect(replay.isDone)
		#expect(try await device.store.item(a) == nil)
	}

	@Test func `失敗を起こすための偽のサーバーが、本物と同じ状態を返す`() throws {
		// アカウントの追加は、偽のサーバーでは真似ていない。AccountTests が記録をそのまま再生する。
		for (name, exchanges) in try Fixtures.exchanges() where name != "アカウントの追加" {
			let server = FakeServer()
			var etags: [String: String] = [:]
			for exchange in exchanges where exchange.response.status != 401 {
				var request = DAVRequest(method: exchange.request.method, path: exchange.request.path, headers: exchange.request.headers ?? [:], body: exchange.request.body)
				if let etag = request.headers["if-match"] { request.headers["if-match"] = etags[etag] ?? etag }
				// token の書き方だけは違うので、本物の番号を偽物の番号に読み替える。
				request.body = request.body?.replacing(/https:\/\/caldav\.test\/dav\/calendars\/u\/tasks\/ns\/sync\/(\d+)/) { "t:\($0.1)" }
				let response = try server.handle(request)
				#expect(response.status == exchange.response.status, "\(name): \(exchange.note)")
				if let real = exchange.response.etag, let fake = response.headers["etag"] { etags[real] = fake }
				if response.status == 207 {
					let mine = try Multistatus(response.body), theirs = try Multistatus(Data(exchange.response.body.utf8))
					#expect(mine.responses.map(\.href) == theirs.responses.map(\.href), "\(name): \(exchange.note)")
					#expect(mine.responses.map(\.status) == theirs.responses.map(\.status), "\(name): \(exchange.note)")
					#expect(mine.responses.map { $0.properties.calendarData.map { TaskDocument($0).text } } == theirs.responses.map { $0.properties.calendarData.map { TaskDocument($0).text } })
				}
			}
		}
	}
}

@Suite struct FailureTests {
	@Test func `新規の応答が届かないままアプリが終了しても、二重に作らない`() async throws {
		let server = FakeServer(), device = try await Device(server)
		let href = try await device.store.create(title: "A", in: list, now: now)
		server.onRequest { $0.method == "PUT" ? .responseLost : .none }
		#expect(try await device.engine.sync() == .retry(after: nil))
		try device.relaunch()
		server.onRequest { _ in .none }
		#expect(try await device.engine.sync() == .finished)
		#expect(server.state.withLock { $0.items.count } == 1)
		#expect(try await device.store.conflicts(for: href).isEmpty)
	}

	@Test func `応答が届かないうちに編集を重ねても、最後の内容が届く`() async throws {
		let server = FakeServer(), device = try await Device(server)
		let href = try await device.store.create(title: "A", in: list, now: now)
		server.onRequest { $0.method == "PUT" ? .responseLost : .none }
		_ = try await device.engine.sync()
		try await device.store.edit(href) { $0.setTitle("B", now: now) }
		server.onRequest { _ in .none }
		#expect(try await device.engine.sync() == .finished)
		#expect(server.text(href).map { TaskDocument($0).title } == "B")
		#expect(try await device.store.conflicts(for: href).isEmpty)
	}

	@Test func `更新が届いていたのに応答がなく、さらに編集しても、自分どうしの競合にしない`() async throws {
		let server = FakeServer(), device = try await Device(server)
		server.put(a, original)
		_ = try await device.engine.sync()
		try await device.store.edit(a) { $0.setTitle("B", now: now) }
		server.onRequest { $0.method == "PUT" ? .responseLost : .none }
		_ = try await device.engine.sync()
		try await device.store.edit(a) { $0.setTitle("C", now: now) }
		server.onRequest { _ in .none }
		#expect(try await device.engine.sync() == .finished)
		#expect(server.text(a).map { TaskDocument($0).title } == "C")
		#expect(try await device.store.conflicts(for: a).isEmpty)
	}

	@Test(arguments: [408, 429, 500, 503, 507])
	func `一時的な失敗なら残して送り直し、他の項目は止めない`(_ status: Int) async throws {
		let server = FakeServer(), device = try await Device(server)
		let bad = try await device.store.create(title: "bad", in: list, now: now)
		let good = try await device.store.create(title: "good", in: list, now: now)
		server.onRequest { $0.path == bad ? .status(status, retryAfter: "30") : .none }
		#expect(try await device.engine.sync() == .retry(after: 30))
		#expect(server.text(good) != nil)
		server.expireTokens() // 純正は、ここで全件を取り直すと未送信の項目を消す。
		_ = try await device.engine.sync()
		#expect(try await device.titles() == ["bad", "good"])
		server.onRequest { _ in .none }
		#expect(try await device.engine.sync() == .finished)
		#expect(server.text(bad) != nil)
	}

	@Test func `拒否された編集は残し、編集し直すまで送らない`() async throws {
		let server = FakeServer(), device = try await Device(server)
		let href = try await device.store.create(title: "A", in: list, now: now)
		server.onRequest { $0.method == "PUT" ? .status(403) : .none }
		#expect(try await device.engine.sync() == .finished)
		#expect(try await device.engine.sync() == .finished)
		#expect(server.requests("PUT").count == 1)
		#expect(try await device.store.item(href)?.rejection?.status == 403)
		#expect(try await device.titles() == ["A"])
		server.onRequest { _ in .none }
		try await device.store.edit(href) { $0.setTitle("B", now: now) }
		#expect(try await device.engine.sync() == .finished)
		#expect(try await device.store.item(href)?.rejection == nil)
		#expect(server.text(href) != nil)
	}

	@Test func `断られた削除は項目を戻して知らせ、消し直したらまた送る`() async throws {
		let server = FakeServer(), device = try await Device(server)
		server.put(a, original)
		_ = try await device.engine.sync()
		try await device.store.delete(a)
		server.onRequest { $0.method == "DELETE" ? .status(403) : .none }
		_ = try await device.engine.sync()
		_ = try await device.engine.sync()
		#expect(server.requests("DELETE").count == 1)
		#expect(try await device.store.rows(in: list).map(\.refusal) == [Refusal(status: 403, isDeletion: true)])
		#expect(try await device.store.troubles().rejected == [a: Refusal(status: 403, isDeletion: true)])

		// 項目が変わったら、前の知らせは消える。
		server.put(a, original.replacing("SUMMARY:", with: "SUMMARY:新"))
		_ = try await device.engine.sync()
		#expect(try await device.store.rows(in: list).map(\.refusal) == [nil])

		server.onRequest { _ in .none }
		try await device.store.delete(a)
		#expect(try await device.engine.sync() == .finished)
		#expect(server.text(a) == nil)
		#expect(try await device.store.item(a) == nil)
	}

	@Test func `断られた編集を元に戻したら、知らせを消す`() async throws {
		let server = FakeServer(), device = try await Device(server)
		server.put(a, original)
		_ = try await device.engine.sync()
		let before = try #require(try await device.store.item(a)?.current)
		try await device.store.edit(a) { $0.setTitle("B", now: now) }
		server.onRequest { $0.method == "PUT" ? .status(403) : .none }
		_ = try await device.engine.sync()
		#expect(try await device.store.rows(in: list).map(\.refusal) == [Refusal(status: 403, isDeletion: false)])
		try await device.store.restore(a, text: before, in: list)
		#expect(try await device.store.rows(in: list).map(\.refusal) == [nil])
		// 同じ編集をやり直したら、また送る。
		try await device.store.edit(a) { $0.setTitle("B", now: now) }
		_ = try await device.engine.sync()
		#expect(server.requests("PUT").count == 2)
		// 他の端末から、同じ内容がサーバーに届いた。
		server.put(a, try #require(try await device.store.item(a)?.current))
		_ = try await device.engine.sync()
		#expect(try await device.store.rows(in: list).map(\.refusal) == [nil])
	}

	@Test func `送っている間に取り消した削除は、断られても知らせない`() async throws {
		let server = FakeServer(), device = try await Device(server)
		server.put(a, original)
		_ = try await device.engine.sync()
		let text = try await device.store.delete(a)
		_ = try await device.store.beginSending(a)
		try await device.store.restore(a, text: text, in: list)
		try await device.store.rejectSending(a, status: 403)
		#expect(try await device.store.rows(in: list).map(\.refusal) == [nil])
	}

	@Test func `認証が切れたら止めて、変更は残す`() async throws {
		let server = FakeServer(), device = try await Device(server)
		_ = try await device.store.create(title: "A", in: list, now: now)
		server.onRequest { _ in .status(401) }
		#expect(try await device.engine.sync() == .needsCredentials)
		#expect(try await device.titles() == ["A"])
	}

	@Test func `削除の応答が届かなくても、送り直しの 404 で終わる`() async throws {
		let server = FakeServer(), device = try await Device(server)
		server.put(a, original)
		_ = try await device.engine.sync()
		try await device.store.delete(a)
		server.onRequest { $0.method == "DELETE" ? .responseLost : .none }
		_ = try await device.engine.sync()
		server.onRequest { _ in .none }
		#expect(try await device.engine.sync() == .finished)
		#expect(try await device.store.item(a) == nil)
	}

	@Test func `受け取りの途中で失敗したら token を進めず、次に取りこぼさない`() async throws {
		let server = FakeServer(), device = try await Device(server)
		_ = try await device.engine.sync()
		server.put(a, original)
		server.onRequest { $0.body?.contains("calendar-multiget") == true ? .requestLost : .none }
		#expect(try await device.engine.sync() == .retry(after: nil))
		server.onRequest { _ in .none }
		#expect(try await device.engine.sync() == .finished)
		#expect(try await device.titles() == ["牛乳を買う"])
	}

	@Test(arguments: [false, true])
	func `サーバーが読めなかった項目を、消えたとも変わっていないともみなさない`(_ full: Bool) async throws {
		let server = FakeServer(), device = try await Device(server)
		server.put(a, original)
		_ = try await device.engine.sync()
		server.put(a, ics("a", "SUMMARY:新しい題名"))
		if full { server.expireTokens() }
		server.state.withLock { _ = $0.unreadable.insert(a) }
		#expect(try await device.engine.sync() == .retry(after: nil))
		#expect(try await device.titles() == ["牛乳を買う"])
		server.state.withLock { $0.unreadable = [] }
		#expect(try await device.engine.sync() == .finished)
		#expect(try await device.titles() == ["新しい題名"])
	}

	@Test func `衝突した項目を取り直せなくても、他の項目は送る`() async throws {
		let server = FakeServer(), device = try await Device(server)
		server.put(a, original)
		_ = try await device.engine.sync()
		server.put(a, ics("a", "SUMMARY:server"))
		server.state.withLock { _ = $0.unreadable.insert(a) }
		try await device.store.edit(a) { $0.setTitle("device", now: now) }
		// 送る順は URL の順なので、後に来る名前にする。
		let other = list + "z.ics"
		try await device.store.restore(other, text: ics("z", "SUMMARY:other"), in: list)
		#expect(try await device.engine.sync() == .retry(after: nil))
		#expect(server.text(other) != nil)
	}

	@Test func `全件を取り直したとき、消えていた項目は端末からも消える`() async throws {
		let server = FakeServer(), device = try await Device(server)
		server.put(a, original)
		_ = try await device.engine.sync()
		server.remove(a)
		server.expireTokens()
		#expect(try await device.engine.sync() == .finished)
		#expect(try await device.titles().isEmpty)
	}
}

/// 最初の PUT がサーバーに届いた後、応答が端末に届く前に `during` を実行する。
private final class InterruptingTransport: Transport {
	let server: FakeServer
	let during: Mutex<(@Sendable () async throws -> Void)?>
	init(_ server: FakeServer) { self.server = server; during = Mutex(nil) }
	func send(_ request: DAVRequest) async throws -> DAVResponse {
		let response = try server.handle(request)
		if request.method == "PUT", let body = during.withLock({ let b = $0; $0 = nil; return b }) { try await body() }
		return response
	}
}

@Suite struct ConcurrencyTests {
	@Test func `送っている間の編集は消えず、同じ同期の中で届く`() async throws {
		let server = FakeServer(), transport = InterruptingTransport(server), device = try await Device(transport)
		let href = try await device.store.create(title: "A", in: list, now: now)
		let store = device.store
		transport.during.withLock { $0 = { try await store.edit(href) { $0.setTitle("B", now: now) } } }
		#expect(try await device.engine.sync() == .finished)
		#expect(server.text(href).map { TaskDocument($0).title } == "B")
	}

	@Test func `同期中に呼ばれたら、同時には動かさず、終わってからもう一度回す`() async throws {
		let server = FakeServer(), transport = InterruptingTransport(server), device = try await Device(transport)
		_ = try await device.store.create(title: "A", in: list, now: now)
		let (store, engine) = (device.store, device.engine)
		let second = Mutex<Task<SyncOutcome, any Error>?>(nil)
		transport.during.withLock { $0 = {
			_ = try await store.create(title: "B", in: list, now: now)
			second.withLock { $0 = Task { try await engine.sync() } }
		} }
		#expect(try await engine.sync() == .finished)
		#expect(try await second.withLock { $0 }?.value == .finished)
		#expect(server.state.withLock { $0.items.count } == 2)
		#expect(server.requests("PUT").count == 2)
	}
}

/// 本物のサーバーのアプリに HTTP でつなぐ。`bun test/support/in-memory-server.ts` を動かし、その URL を渡したときだけ走る。
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CALDAV_TEST_URL"] != nil))
struct RealServerTests {
	@Test func `URLSession 越しに、作成・衝突・削除が 2 台の間で揃う`() async throws {
		let url = try #require(URL(string: ProcessInfo.processInfo.environment["CALDAV_TEST_URL"] ?? ""))
		let credentials = "Basic " + Data("u:p".utf8).base64EncodedString()
		let transport = try #require(URLSessionTransport(origin: url) { credentials })
		let (one, two) = (try await Device(transport), try await Device(transport))
		#expect(try await one.engine.sync() == .finished)
		let href = try await one.store.create(title: "牛乳 & <卵>", in: list, now: now)
		#expect(try await one.engine.sync() == .finished)
		#expect(try await two.engine.sync() == .finished)
		#expect(try await two.store.item(href)?.current == one.store.item(href)?.current)

		try await one.store.edit(href) { $0.setTitle("豆乳", now: now) }
		try await two.store.edit(href) { $0.setNotes("低脂肪\n2 本", now: now) }
		for device in [one, two, one] { #expect(try await device.engine.sync() == .finished) }
		for device in [one, two] {
			let doc = TaskDocument(try #require(try await device.store.item(href)?.current))
			#expect(doc.title == "豆乳")
			#expect(doc.notes == "低脂肪\n2 本")
		}
		try await two.store.delete(href)
		for device in [two, one] { #expect(try await device.engine.sync() == .finished) }
		#expect(try await one.store.item(href) == nil)

		let wrong = try #require(URLSessionTransport(origin: url) { "Basic " + Data("u:x".utf8).base64EncodedString() })
		// 変数で持つ。式の途中だけの Device は、同期が終わる前に解放され、保存先のファイルが消える。
		let locked = try await Device(wrong)
		#expect(try await locked.engine.sync() == .needsCredentials)
	}

	/// 書いた内容を、本物のサーバーの検査が受け付けること。
	@Test(arguments: ["TZID=Asia/Tokyo:", "VALUE=DATE:"]) @MainActor func `予定の作成・1 回だけの変更・今後の変更・削除をサーバーが受け付ける`(_ form: String) async throws {
		let url = try #require(ProcessInfo.processInfo.environment["CALDAV_TEST_URL"]), address = try ServerAddress(server: url, userName: "u")
		let transport = address.transport { "p" }
		let account = try await AccountDiscovery(address: address, transport: transport).run()
		let store = try TaskStore(path: ":memory:"), sync = AccountSync(store: store, transport: transport, home: account.home)
		let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo")), calendar = Calendar.gregorian(tokyo)
		let model = CalendarModel(store: store, hidden: [], now: now, device: tokyo)
		#expect(try await sync.sync() == .finished)

		var draft = model.newEvent(in: "/dav/calendars/u/calendar/", now: now)
		(draft.details.title, draft.details.rule) = ("繰り返し", RepeatRule(.daily, end: .count(6)))
		draft.details.alerts = [EventAlert(seconds: -600)]
		if form.hasPrefix("VALUE") { draft.details.setAllDay(true, now: now, device: tokyo) }
		let first = try #require(try await model.save(draft, .following, now: now)), href = try #require(first.occurrence?.href)
		func day(_ offset: Int) async throws -> EventDraft {
			let start = try #require(calendar.date(byAdding: .day, value: offset, to: first.details.start.date))
			let text = try #require(try await store.item(href)?.current), event = try #require(CalendarEvent(text, device: tokyo))
			let found = try #require(event.occurrences(in: DateInterval(start: start, duration: 1), href: href, list: first.details.calendar).first)
			return try #require(EventDraft(found, text: text, device: tokyo))
		}
		func accepted() async throws {
			#expect(try await sync.sync() == .finished)
			#expect(try await store.troubles().rejected.isEmpty)
		}
		try await accepted()
		var one = try await day(1)
		one.details.title = "1 回だけ"
		_ = try await model.save(one, .this, now: now)
		try await accepted()
		var rest = try await day(3)
		rest.details.setStart(try #require(calendar.date(byAdding: .day, value: 1, to: rest.details.start.date)))
		let second = try #require(try await model.save(rest, .following, now: now)), split = try #require(second.occurrence?.href)
		try await accepted()
		try await model.delete(second, .this, now: now)
		try await model.delete(try await day(2), .following, now: now)
		try await accepted()
		let left = try #require(try await store.item(href)?.current), other = try #require(try await store.item(split)?.current)
		let span = DateInterval(start: now, duration: 30 * 86400)
		#expect([left, other].map { CalendarEvent($0, device: tokyo)?.occurrences(in: span, href: "", list: "").count } == [2, 2])
		for href in [href, split] { try await store.delete(href) }
		try await accepted()
	}

	@Test func `サーバーの名前だけから、リストを見つけて同期する`() async throws {
		let url = try #require(ProcessInfo.processInfo.environment["CALDAV_TEST_URL"])
		let address = try ServerAddress(server: url, userName: "u")
		let transport = address.transport { "p" }
		let account = try await AccountDiscovery(address: address, transport: transport).run()
		let both = ["/dav/calendars/u/calendar/", list]
		#expect(account.lists.map(\.href) == both)
		#expect(account.lists.map(\.holdsEvents) == [true, false])
		let store = try TaskStore(path: ":memory:")
		let sync = AccountSync(store: store, transport: transport, home: account.home)
		#expect(try await sync.sync() == .finished)
		#expect(try await store.lists().map(\.href) == both)

		await #expect(throws: AccountSetupError.wrongCredentials) {
			try await AccountDiscovery(address: address, transport: address.transport { "x" }).run()
		}
	}

	@Test func `パスワードを平文で送る相手にはつながない`() {
		#expect(URLSessionTransport(origin: URL(string: "http://example.com")!) { "" } == nil)
	}
}

@Suite struct ConflictTests {
	@Test func `両方が題名を変えたら端末の題名を採り、サーバーの題名に選び直せる`() async throws {
		let server = FakeServer(), device = try await Device(server)
		server.put(a, original)
		_ = try await device.engine.sync()
		server.put(a, ics("a", "SUMMARY:server", "STATUS:NEEDS-ACTION"))
		try await device.store.edit(a) { $0.setTitle("device", now: now) }
		#expect(try await device.engine.sync() == .finished)
		#expect(server.text(a).map { TaskDocument($0).title } == "device")
		let conflict = try #require(try await device.store.conflicts(for: a).first)
		try await device.store.resolve(conflict, useAlternative: true)
		#expect(try await device.engine.sync() == .finished)
		#expect(server.text(a).map { TaskDocument($0).title } == "server")
		#expect(try await device.store.conflicts(for: a).isEmpty)
	}

	@Test func `端末で編集し、サーバーで消えていたら、作り直して知らせる`() async throws {
		let server = FakeServer(), device = try await Device(server)
		server.put(a, original)
		_ = try await device.engine.sync()
		server.remove(a)
		try await device.store.edit(a) { $0.setTitle("device", now: now) }
		#expect(try await device.engine.sync() == .finished)
		#expect(server.text(a).map { TaskDocument($0).title } == "device")
		#expect(try await device.store.conflicts(for: a).map(\.alternative) == [.deletion])
	}

	@Test func `削除を取り消したら、同じ URL に作り直す`() async throws {
		let server = FakeServer(), device = try await Device(server)
		server.put(a, original)
		_ = try await device.engine.sync()
		try await device.store.delete(a)
		_ = try await device.engine.sync()
		#expect(server.text(a) == nil)
		try await device.store.restore(a, text: original, in: list)
		#expect(try await device.engine.sync() == .finished)
		#expect(server.text(a) == original)
	}
}

private struct Random: RandomNumberGenerator {
	var state: UInt64
	mutating func next() -> UInt64 {
		state &+= 0x9E37_79B9_7F4A_7C15
		var z = state
		z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
		z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
		return z ^ (z >> 31)
	}
}

/// 場面を手で挙げるだけでは、失敗と編集の重なり方を見落とす。乱数で混ぜ、最後に必ず成り立つことだけを確かめる。
@Suite struct ConvergenceTests {
	@Test(arguments: 1 ... 150)
	func `2 台が失敗と終了を挟んで編集しても、最後に揃い、編集が黙って消えない`(_ seed: Int) async throws {
		let random = Mutex(Random(state: UInt64(seed)))
		@Sendable func pick(_ n: Int) -> Int { random.withLock { Int.random(in: 0 ..< n, using: &$0) } }
		let server = FakeServer()
		let devices = [try await Device(server), try await Device(server)]
		server.onRequest { _ in
			switch pick(10) {
			case 0: .requestLost
			case 1: .responseLost
			case 2: .status(503)
			default: .none
			}
		}
		var written: Set<String> = [], serial = 0
		for _ in 0 ..< 40 {
			let device = devices[pick(2)]
			let items = try await device.store.items(in: list)
			serial += 1
			let text = "w\(serial)"
			switch pick(8) {
			case 0:
				_ = try await device.store.create(title: text, in: list, now: now)
				written.insert(text)
			case 1, 2:
				guard !items.isEmpty else { break }
				let item = items[pick(items.count)]
				let notes = pick(2) == 0
				let old = TaskDocument(item.current!)
				// 利用者が自分で上書きした値は、消えてよい。
				written.remove(notes ? old.notes : old.title)
				try await device.store.edit(item.href) { notes ? $0.setNotes(text, now: now) : $0.setTitle(text, now: now) }
				written.insert(text)
			case 3: try device.relaunch()
			case 4: if pick(3) == 0 { server.expireTokens() }
			default: _ = try await device.engine.sync()
			}
		}
		server.onRequest { _ in .none }
		for _ in 0 ..< 3 { for device in devices { #expect(try await device.engine.sync() == .finished) } }

		let truth = server.state.withLock { $0.items.mapValues(\.text) }
		var visible: Set<String> = []
		for device in devices {
			let items = try await device.store.items(in: list)
			#expect(Dictionary(uniqueKeysWithValues: items.map { ($0.href, $0.current!) }) == truth)
			for item in items {
				let doc = TaskDocument(item.current!)
				visible.formUnion([doc.title, doc.notes])
				for conflict in try await device.store.conflicts(for: item.href) {
					if case .field(_, let lines) = conflict.alternative { visible.formUnion(lines.map { TaskDocument.Line($0).value }) }
				}
			}
		}
		#expect(written.isSubset(of: visible), "消えた編集: \(written.subtracting(visible))")
	}
}
