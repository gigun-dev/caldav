import Foundation

public enum AccountSetupError: Error, Equatable {
	/// サーバーの欄が URL として読めないか、https でない。
	case invalidServer
	case invalidUserName
	case wrongCredentials
	/// 別のサーバーへ案内された。パスワードを送ってよい相手か、利用者に確かめてもらう。
	case redirectedElsewhere(String)
	case notCalDAV
	/// つながらないか、サーバーが一時的に応えられない。
	case unavailable
}

public struct DiscoveredAccount: Equatable, Sendable {
	/// リストの置き場所。以後の同期はここから始める。
	public let home: String
	public let lists: [TaskList]
}

/// 利用者が入れたサーバーと名前。パスワードは含めない。
public struct ServerAddress: Equatable, Sendable, Codable {
	public let origin: URL
	/// 探索を始めるパス。利用者が指定していなければ RFC 6764 の決まった場所。
	let start: String
	public let userName: String

	public init(server: String, userName: String) throws(AccountSetupError) {
		let trimmed = server.trimmingCharacters(in: .whitespacesAndNewlines)
		guard let parts = URLComponents(string: trimmed.contains("://") ? trimmed : "https://" + trimmed),
			let scheme = parts.scheme?.lowercased(), let host = parts.host, !host.isEmpty,
			// URL の中の名前とパスワードは受け取らない。保存する URL に秘密が混ざる。
			parts.user == nil, parts.password == nil
		else { throw .invalidServer }
		var origin = URLComponents()
		(origin.scheme, origin.host, origin.port) = (scheme, host.lowercased(), parts.port)
		guard let url = origin.url, URLSessionTransport.isAllowed(url) else { throw .invalidServer }
		// Basic は「名前:パスワード」を送るので、名前に「:」があると区切りを取り違える(RFC 7617 §2)。
		guard !userName.isEmpty, !userName.contains(":") else { throw .invalidUserName }
		self.origin = url
		self.userName = userName
		start = ["", "/"].contains(parts.percentEncodedPath) ? Self.wellKnown : parts.percentEncodedPath
	}

	static let wellKnown = "/.well-known/caldav"

	public func transport(password: @escaping @Sendable () async throws -> String) -> URLSessionTransport {
		let userName = userName
		return URLSessionTransport(allowed: origin) {
			"Basic " + Data("\(userName):\(try await password())".utf8).base64EncodedString()
		}
	}
}

/// サーバーの中を順にたどり、リストの置き場所を見つける(RFC 6764 §6)。
/// DNS の SRV は引かない。サーバーの名前を利用者に入れてもらうので、要らない。
public struct AccountDiscovery: Sendable {
	private let client: CalDAVClient
	private let address: ServerAddress

	public init(address: ServerAddress, transport: any Transport) {
		client = CalDAVClient(transport: transport)
		self.address = address
	}

	public func run() async throws(AccountSetupError) -> DiscoveredAccount {
		let principal = try await findPrincipal()
		guard let home = try await read(principal, depth: "0", "<c:calendar-home-set/>")?.status.responses.first?.properties.home else { throw .notCalDAV }
		guard let (home, status) = try await listing(home) else { throw .notCalDAV }
		return DiscoveredAccount(home: home, lists: status.taskLists)
	}

	/// `path` は転送をたどり終えた場所。同期は転送に従わないので、こちらを覚える。
	private typealias Found = (path: String, status: Multistatus)

	private func findPrincipal() async throws(AccountSetupError) -> String {
		// 利用者が入れたパスが違っていても、決まった場所から見つかることがある。
		for start in [address.start, ServerAddress.wellKnown, "/"] {
			if let found = try await read(start, depth: "0", "<d:current-user-principal/>")?.status.responses.first?.properties.principal { return found }
		}
		throw .notCalDAV
	}

	private func listing(_ home: String) async throws(AccountSetupError) -> Found? {
		try await follow(home) { try await client.lists(in: $0) }
	}

	private func read(_ path: String, depth: String, _ properties: String) async throws(AccountSetupError) -> Found? {
		try await follow(path) { try await client.propfind($0, depth: depth, properties) }
	}

	/// nil は「ここには CalDAV がない」。通信の層は転送に従わないので、相手を確かめながらここで進める。
	private func follow(_ start: String, _ send: (String) async throws -> DAVResponse) async throws(AccountSetupError) -> Found? {
		var path = start
		for _ in 0 ..< 5 {
			let response: DAVResponse
			do { response = try await send(path) } catch { throw .unavailable }
			switch response.status {
			case 207:
				guard let status = try? Multistatus(response.body) else { return nil }
				return (path, status)
			case 401: throw .wrongCredentials
			case 301, 302, 303, 307, 308:
				guard let location = response.headers["location"], let base = URL(string: path, relativeTo: address.origin),
					let next = URL(string: location, relativeTo: base)?.absoluteURL else { return nil }
				guard next.isSameServer(as: address.origin) else {
					throw .redirectedElsewhere(next.host() ?? location)
				}
				path = next.path(percentEncoded: true)
			case 408, 429, 500...: throw .unavailable
			default: return nil
			}
		}
		return nil
	}
}

private extension URL {
	/// 大文字と小文字、既定のポートを書くかどうかの違いは、同じサーバーとみなす。
	func isSameServer(as other: URL) -> Bool {
		func key(_ url: URL) -> [String?] {
			let scheme = url.scheme?.lowercased()
			let port = url.port ?? (scheme == "https" ? 443 : 80)
			return [scheme, url.host()?.lowercased(), String(port)]
		}
		return key(self) == key(other)
	}
}

extension Multistatus.Response {
	/// 末尾の「/」はサーバーによって付いたり付かなかったりするので、付ける形に揃える。
	var collectionHref: String { href.hasSuffix("/") ? href : href + "/" }
}

extension Multistatus {
	/// タスクか予定を置けるもの。
	var taskLists: [TaskList] {
		responses.compactMap { response in
			let p = response.properties
			// この項目がなければ、どの種類も置ける(RFC 4791 §5.2.3)。
			guard !response.isKindUnknown, p.isCalendar else { return nil }
			let tasks = p.components?.contains("VTODO") ?? true, events = p.components?.contains("VEVENT") ?? true
			guard tasks || events else { return nil }
			let href = response.collectionHref
			let fallback = href.split(separator: "/").last.map(String.init) ?? href
			let name = p.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? fallback.removingPercentEncoding ?? fallback
			// 権限を返さないサーバーでは、書けるとみなす。書けなければ保存のときに拒否され、内容は端末に残る。
			let writable = p.privileges.map { !$0.isDisjoint(with: ["D:write", "D:write-content", "D:bind", "D:all"]) } ?? true
			return TaskList(href: href, name: name, color: p.color, order: p.order, isWritable: writable, holdsTasks: tasks, holdsEvents: events)
		}
	}
}
