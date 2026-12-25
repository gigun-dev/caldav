import Foundation

public enum SyncOutcome: Equatable, Sendable {
	/// 端末とサーバーが揃った。送れない項目や競合は、項目ごとに `TaskStore` から読む。
	case finished
	/// 送れなかったか受け取れなかった。変更は端末に残っている。`after` はサーバーが指定した秒数。
	case retry(after: TimeInterval?)
	case needsCredentials
	/// サーバーにリストがない。端末の内容は消していない。
	case listMissing
}

/// 1 つのリストを揃える。流れと応答ごとの扱いは docs/modeling/17。
public actor SyncEngine {
	private let store: TaskStore
	private let client: CalDAVClient
	private let list: String
	private var running: Task<SyncOutcome, any Error>?
	private var again = false

	public init(store: TaskStore, transport: any Transport, list: String) {
		self.store = store
		client = CalDAVClient(transport: transport)
		self.list = list
	}

	/// 同時に 1 つだけ動かす。動いている間に呼ばれたら、終わったあとにもう一度だけ回す。
	/// 今の回に合流するだけだと、送信の段階を過ぎてからの編集が次のきっかけまで送られない。
	public func sync() async throws -> SyncOutcome {
		if let running {
			again = true
			return try await running.value
		}
		let task = Task { try await self.runUntilSettled() }
		running = task
		return try await task.value
	}

	private func runUntilSettled() async throws -> SyncOutcome {
		defer { running = nil }
		while true {
			again = false
			let outcome = try await runOnce()
			guard again, outcome == .finished else { return outcome }
		}
	}

	/// 応答ごとの判断で、この回を終えるもの。
	private struct Stop: Error { let outcome: SyncOutcome }

	private func runOnce() async throws -> SyncOutcome {
		do {
			var failures = try await sendAll()
			try await receive()
			// 受け取った内容と合わせた結果は、まだ送っていない。失敗した項目はすぐには送り直さない。
			if try await !store.pendingHrefs(in: list).allSatisfy(failures.hrefs.contains) {
				failures.merge(try await sendAll(except: failures.hrefs))
			}
			return failures.hrefs.isEmpty ? .finished : .retry(after: failures.after)
		} catch let stop as Stop {
			return stop.outcome
		} catch is SyncProtocolError {
			// 一部の項目だけサーバーが読めなかったときにも起きる。何も進めていないので、あとでやり直せる。
			return .retry(after: nil)
		}
	}

	private struct Failures {
		var hrefs: Set<String> = []
		var after: TimeInterval?
		mutating func merge(_ other: Failures) {
			hrefs.formUnion(other.hrefs)
			after = [after, other.after].compactMap(\.self).max()
		}
	}

	// MARK: 送る

	private func sendAll(except skipped: Set<String> = []) async throws -> Failures {
		var failures = Failures()
		for href in try await store.pendingHrefs(in: list) where !skipped.contains(href) {
			do {
				if let after = try await sendItem(href) { failures.merge(Failures(hrefs: [href], after: after.seconds)) }
			} catch is SyncProtocolError {
				// この項目の取り直しだけが読めなかった。他の項目は送れるので止めない。
				failures.merge(Failures(hrefs: [href]))
			}
		}
		return failures
	}

	private struct RetryLater { let seconds: TimeInterval? }

	/// 送れたか、送らないと決まれば nil。
	private func sendItem(_ href: String) async throws -> RetryLater? {
		// 412 が続くのは、他の端末が書き続けているとき。いつまでも回さず、次の同期に任せる。
		for _ in 0 ..< 3 {
			guard let outgoing = try await store.beginSending(href) else { return nil }
			let response = try await exchange { try await client.send(outgoing, to: href) }
			switch response.status {
			case 200, 201, 204:
				if outgoing.text == nil {
					try await store.finishSending(href, etag: nil)
				} else if let etag = strongETag(response) {
					try await store.finishSending(href, etag: etag)
				} else {
					// ETag がないのは、サーバーが内容を変えて保存した印(RFC 4791 §5.3.4)。保存された内容を基準にする。
					try await store.finishSending(href, storedAs: try await fetch(href))
				}
				return nil
			case 404 where outgoing.text == nil:
				try await store.finishSending(href, etag: nil)
				return nil
			case 404: throw Stop(outcome: .listMissing)
			case 412:
				try await store.reconcile(href, with: try await fetch(href))
			case let status where isTemporary(status): return RetryLater(seconds: response.retryAfter)
			default:
				try await store.rejectSending(href, status: response.status)
				return nil
			}
		}
		return RetryLater(seconds: nil)
	}

	/// サーバーの今の内容。nil は「ない」。分からないときは throw する(混同すると項目を消してしまう)。
	///
	/// GET は使わない。途中の圧縮が ETag ヘッダーを弱い形(W/)に変えることがあり、If-Match に使えなくなる。
	/// 本文の中で返る multiget の ETag なら変わらない。
	private func fetch(_ href: String) async throws -> ServerCopy? {
		guard case .changed(_, let copy)? = try await fetchBodies([href]).first else { return nil }
		return copy
	}

	// MARK: 受け取る

	private func receive() async throws {
		let saved = try await store.syncToken(of: list)
		do {
			try await receive(since: saved)
		} catch is InvalidToken where saved != nil {
			try await receive(since: nil)
		}
	}

	private struct InvalidToken: Error {}

	private func receive(since saved: String?) async throws {
		var token = saved ?? "", etags: [String: String?] = [:]
		// サーバーは変更を分けて返すことがある(RFC 6578 §3.6)。最後まで集めてから 1 度に保存する。
		while true {
			let requested = token
			let status = try multistatus(try await exchange { try await client.syncCollection(list, token: requested) })
			guard let next = status.syncToken, !next.isEmpty else { throw SyncProtocolError.incompleteResponse }
			var truncated = false
			for response in status.responses {
				// リスト自身を末尾の「/」なしで返すサーバーもある。
				if response.href == list || response.href + "/" == list { truncated = truncated || response.status == 507; continue }
				if response.status == 404 { etags[response.href] = .some(nil); continue }
				// 入れ子のコレクションはタスクではない。末尾の「/」で見分ける(RFC 4918 §5.2)。
				if response.href.hasSuffix("/") { continue }
				// 読めなかった項目を飛ばして token を進めると、その変更は二度と届かない。
				// 全件の取り直しでは、一覧にない項目とみなして端末から消してしまう。
				guard let etag = response.properties.etag else { throw SyncProtocolError.incompleteResponse }
				etags[response.href] = etag
			}
			// 続きがあると言いながら token が進まないなら、同じ応答を取り続けることになる。
			if truncated, next == token { throw SyncProtocolError.incompleteResponse }
			token = next
			if !truncated { break }
		}

		let known = try await store.confirmedETags(in: list)
		var changes: [RemoteChange] = etags.compactMap { $0.value == nil ? .removed(href: $0.key) : nil }
		// 自分が送った変更も返ってくる。ETag が同じなら内容も同じなので取らない。
		let wanted = etags.compactMap { href, etag in etag != nil && known[href] != etag ? href : nil }.sorted()
		for start in stride(from: 0, to: wanted.count, by: 50) {
			changes += try await fetchBodies(Array(wanted[start ..< min(start + 50, wanted.count)]))
		}
		let present: Set<String>? = saved == nil ? Set(etags.compactMap { $0.value == nil ? nil : $0.key }) : nil
		try await store.apply(changes, token: token, present: present, to: list)
	}

	private func fetchBodies(_ hrefs: [String]) async throws -> [RemoteChange] {
		let status = try multistatus(try await exchange { try await client.multiget(list, hrefs: hrefs) })
		let byHref = Dictionary(status.responses.map { ($0.href, $0) }, uniquingKeysWith: { $1 })
		return try hrefs.map { href in
			// 一部が欠けたまま token を進めると、その項目は次の変更まで届かない。全体をやり直す。
			guard let response = byHref[href] else { throw SyncProtocolError.incompleteResponse }
			if response.status == 404 { return .removed(href: href) }
			guard let etag = response.properties.etag, let text = response.properties.calendarData else { throw SyncProtocolError.incompleteResponse }
			return .changed(href: href, ServerCopy(text: text, etag: etag))
		}
	}

	private func multistatus(_ response: DAVResponse) throws -> Multistatus {
		switch response.status {
		case 207: return try Multistatus(response.body)
		case 403 where String(decoding: response.body, as: UTF8.self).contains("valid-sync-token"): throw InvalidToken()
		case 404: throw Stop(outcome: .listMissing)
		default: throw Stop(outcome: .retry(after: response.retryAfter))
		}
	}

	// MARK: 共通

	/// 応答が得られなければこの回をやめる。送信中の記録は残るので、次の回に結果を確かめる。
	private func exchange(_ body: () async throws -> DAVResponse) async throws -> DAVResponse {
		let response: DAVResponse
		do { response = try await body() } catch is MissingCredentials { throw Stop(outcome: .needsCredentials) } catch { throw Stop(outcome: .retry(after: nil)) }
		if response.status == 401 { throw Stop(outcome: .needsCredentials) }
		return response
	}

	private func isTemporary(_ status: Int) -> Bool { status == 408 || status == 429 || status >= 500 }

	/// 弱い ETag は内容の一致を保証しないので、If-Match に使えない(RFC 9110 §13.1.1)。
	private func strongETag(_ response: DAVResponse) -> String? {
		response.headers["etag"].flatMap { $0.isEmpty || $0.hasPrefix("W/") ? nil : $0 }
	}
}
