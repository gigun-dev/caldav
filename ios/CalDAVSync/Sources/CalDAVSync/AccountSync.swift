import Foundation

/// 1 つのアカウントのすべてのリストを揃える。
public actor AccountSync {
	private let store: TaskStore
	private let transport: any Transport
	private let home: String
	private var engines: [String: SyncEngine] = [:]

	public init(store: TaskStore, transport: any Transport, home: String) {
		self.store = store
		self.transport = transport
		self.home = home
	}

	public func sync() async throws -> SyncOutcome {
		let response: DAVResponse
		do { response = try await CalDAVClient(transport: transport).lists(in: home) } catch is MissingCredentials { return .needsCredentials } catch { return .retry(after: nil) }
		if response.status == 401 { return .needsCredentials }
		// 一覧を読めないときに空とみなすと、すべてのリストを端末から消してしまう。
		guard response.status == 207, let status = try? Multistatus(response.body), !status.responses.isEmpty else {
			return .retry(after: response.retryAfter)
		}
		try await store.replaceLists(status.taskLists, unknown: Set(status.responses.filter(\.isKindUnknown).map(\.collectionHref)))

		let tokens = Dictionary(status.responses.map { ($0.collectionHref, $0.properties.syncToken) }, uniquingKeysWith: { $1 })
		var failed = false, after: TimeInterval?
		var settled: [String] = []
		for list in try await store.lists() where !list.isMissing {
			// 送る変更がなく、サーバーの token も手元と同じなら、このリストには何も起きていない。
			if let token = tokens[list.href] ?? nil, try await store.syncToken(of: list.href) == token,
				try await store.pendingHrefs(in: list.href).isEmpty { settled.append(list.href); continue }
			switch try await engine(for: list.href).sync() {
			case .finished: settled.append(list.href)
			// 一覧を得た後に消えた。次の一覧で片付く。
			case .listMissing: failed = true
			case .needsCredentials: return .needsCredentials
			case .retry(let seconds):
				failed = true
				after = [after, seconds].compactMap(\.self).max()
			}
		}
		// 後のリストへ移した項目の元は、移した先を送った今になって消せる。失敗したリストは、間を空けるためここでは送らない。
		for list in settled where try await !store.pendingHrefs(in: list).isEmpty {
			switch try await engine(for: list).sync() {
			case .finished: break
			case .listMissing: failed = true
			case .needsCredentials: return .needsCredentials
			case .retry(let seconds):
				failed = true
				after = [after, seconds].compactMap(\.self).max()
			}
		}
		return failed ? .retry(after: after) : .finished
	}

	private func engine(for list: String) -> SyncEngine {
		if let engine = engines[list] { return engine }
		let engine = SyncEngine(store: store, transport: transport, list: list)
		engines[list] = engine
		return engine
	}
}

/// 失敗が続くほど間を空ける。
struct RetrySchedule {
	private var failures = 0

	mutating func reset() { failures = 0 }

	/// `jitter` は 0 から 1。障害から戻った直後に、すべての端末が同時に送り直すのを避ける。
	mutating func next(jitter: Double) -> TimeInterval {
		let ceiling = min(5 * pow(2, Double(failures)), 900)
		failures = min(failures + 1, 10)
		return ceiling * (0.5 + jitter / 2)
	}
}

/// 同期のきっかけを受け取り、失敗したら時間を置いてやり直す。画面はこれだけを呼ぶ。
public actor SyncScheduler {
	public enum Status: Equatable, Sendable {
		case idle, syncing, waiting
		/// パスワードを入れ直すまで動かない。
		case needsCredentials
	}

	public private(set) var status = Status.idle

	private let sync: @Sendable () async throws -> SyncOutcome
	private let store: TaskStore
	private let now: @Sendable () -> Date
	private let sleep: @Sendable (TimeInterval) async throws -> Void
	private let jitter: @Sendable () -> Double
	private var schedule = RetrySchedule()
	private var loop: Task<Void, any Error>?
	private var requested = false
	private var stopped = false
	private var waiting: Task<Void, any Error>?
	/// サーバーが指定した時刻。これより前には、編集があっても送らない。
	private var notBefore: Date?

	public init(account: AccountSync, store: TaskStore) {
		self.init(store: store, now: { Date() }, sleep: { try await Task.sleep(for: .seconds($0)) }, jitter: { .random(in: 0 ... 1) }) {
			try await account.sync()
		}
	}

	init(
		store: TaskStore, now: @escaping @Sendable () -> Date, sleep: @escaping @Sendable (TimeInterval) async throws -> Void,
		jitter: @escaping @Sendable () -> Double, sync: @escaping @Sendable () async throws -> SyncOutcome
	) {
		(self.store, self.now, self.sleep, self.jitter, self.sync) = (store, now, sleep, jitter, sync)
	}

	/// 編集の確定、画面に戻ったとき、引っ張って更新したときに呼ぶ。待っている途中なら、待つのをやめて試す。
	/// 戻るのは、揃ったか、次のやり直しを待ち始めたとき。待ち時間が明けるまで画面の更新表示を回し続けない。
	public func request() async throws {
		if stopped || status == .needsCredentials { return }
		if let notBefore, notBefore > now() { return }
		requested = true
		waiting?.cancel()
		try await attempt()
	}

	/// パスワードを入れ直した。
	public func credentialsChanged() async throws {
		if status == .needsCredentials { status = .idle }
		schedule.reset()
		try await request()
	}

	/// アカウントを消すときに呼ぶ。もう一度動かすには作り直す。
	/// 動いている同期が終わるまで戻らない。戻った後は、保存先とパスワードを消してよい。
	public func stop() async {
		stopped = true
		status = .idle
		waiting?.cancel()
		waiting = nil
		let running = loop
		running?.cancel()
		_ = await running?.result
	}

	private func attempt() async throws {
		if let loop { return try await loop.value }
		let task = Task { try await self.run() }
		loop = task
		try await task.value
	}

	private func run() async throws {
		defer { loop = nil }
		repeat {
			if stopped { return status = .idle }
			requested = false
			status = .syncing
			let outcome: SyncOutcome
			do { outcome = try await sync() } catch {
				// 保存先のエラー。やり直しても直らないので、呼び出し側に知らせる。
				status = .idle
				throw error
			}
			// 途中で止めると、中断が通信の失敗に見える。やり直しを予約しない。
			if stopped { return status = .idle }
			switch outcome {
			case .finished, .listMissing:
				schedule.reset()
				notBefore = nil
				status = .idle
				try await store.recordOutcome(failed: false, now: now())
			case .needsCredentials:
				status = .needsCredentials
				try await store.recordOutcome(failed: true, now: now())
				return
			case .retry(let after):
				try await store.recordOutcome(failed: true, now: now())
				return wait(after)
			}
		} while requested
	}

	private func wait(_ after: TimeInterval?) {
		status = .waiting
		// サーバーの指定が長すぎるときは 1 時間で切る。誤った値で、同期が何日も止まるのを防ぐ。
		let hint = after.map { min(max($0, 0), 3600) }
		notBefore = hint.map { now().addingTimeInterval($0) }
		let seconds = max(schedule.next(jitter: jitter()), hint ?? 0)
		waiting?.cancel()
		waiting = Task {
			try await sleep(seconds)
			try Task.checkCancellation()
			notBefore = nil
			waiting = nil
			try await attempt()
		}
	}
}
