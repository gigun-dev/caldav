import Foundation

public struct DAVRequest: Equatable, Sendable {
	public var method: String
	/// サーバーの起点からの絶対パス。パーセント符号化済み。
	public var path: String
	/// 名前は小文字。
	public var headers: [String: String] = [:]
	public var body: String?
}

public struct DAVResponse: Sendable {
	public var status: Int
	/// 名前は小文字。
	public var headers: [String: String]
	public var body: Data

	public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
		self.status = status
		self.headers = headers
		self.body = body
	}
}

extension DAVResponse {
	/// 秒数の形だけを読む。日時の形は端末の時計のずれに左右されるので、指定なしとして扱う。
	var retryAfter: TimeInterval? { headers["retry-after"].flatMap(TimeInterval.init) }
}

/// パスワードが端末にない。Keychain はバックアップの復元先へ移らないので、機種変更の後に起こる。
/// やり直しても直らないので、通信の失敗とは分け、入れ直しを求める。
public struct MissingCredentials: Error { public init() {} }

/// 通信の差し替え口。応答が得られなかったときだけ throw する(4xx や 5xx は応答として返す)。
/// 認証はここより外側の都合なので、同期の本体は認証方式を知らない。
public protocol Transport: Sendable {
	func send(_ request: DAVRequest) async throws -> DAVResponse
}

public struct URLSessionTransport: Transport {
	private let origin: URL
	private let session: URLSession
	private let authorization: @Sendable () async throws -> String

	/// `authorization` は Authorization ヘッダーの値。要求のたびに呼ぶので、Keychain から読むこと。
	/// `origin` は https に限る。Basic はパスワードをほぼそのまま送るため。例外は、外へ出ない自分自身(開発とテスト用)。
	public init?(origin: URL, authorization: @escaping @Sendable () async throws -> String) {
		guard Self.isAllowed(origin) else { return nil }
		self.init(allowed: origin, authorization: authorization)
	}

	static func isAllowed(_ origin: URL) -> Bool {
		let isLoopback = ["127.0.0.1", "localhost"].contains(origin.host())
		return origin.scheme?.lowercased() == "https" || (origin.scheme?.lowercased() == "http" && isLoopback)
	}

	/// `isAllowed` を確かめた相手だけに使う。
	init(allowed origin: URL, authorization: @escaping @Sendable () async throws -> String) {
		self.origin = origin
		self.authorization = authorization
		let configuration = URLSessionConfiguration.ephemeral
		// 端末の保存先が正なので、HTTP のキャッシュは使わない。古い ETag を読むと競合の判定を誤る。
		configuration.urlCache = nil
		configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
		configuration.timeoutIntervalForRequest = 30
		session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
	}

	public func send(_ request: DAVRequest) async throws -> DAVResponse {
		guard let url = URL(string: request.path, relativeTo: origin), url.host() == origin.host(), url.port == origin.port else { throw URLError(.badURL) }
		var message = URLRequest(url: url)
		message.httpMethod = request.method
		for (name, value) in request.headers { message.setValue(value, forHTTPHeaderField: name) }
		message.setValue(try await authorization(), forHTTPHeaderField: "Authorization")
		message.httpBody = request.body.map { Data($0.utf8) }
		let (data, response) = try await session.data(for: message)
		guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
		var headers: [String: String] = [:]
		for (name, value) in response.allHeaderFields {
			if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
		}
		return DAVResponse(status: response.statusCode, headers: headers, body: data)
	}
}

/// 転送には従わない。URLSession は 301 や 302 で PUT を GET に変えることがあり、保存したつもりで何も起きない。
/// 転送先の別のホストへパスワードを送るのも防ぐ。3xx はそのまま応答として返る。
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
	// async 版の宣言は、NonisolatedNonsendingByDefault と合わせると Swift 6.4.4 のコンパイラが落ちる。
	func urlSession(
		_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest,
		completionHandler: @escaping @Sendable (URLRequest?) -> Void
	) {
		completionHandler(nil)
	}
}
