import Foundation

/// 同期に使う CalDAV の要求。応答の意味づけ(再送するか、競合か)は `SyncEngine` が決める。
struct CalDAVClient: Sendable {
	let transport: any Transport

	func send(_ outgoing: Outgoing, to href: String) async throws -> DAVResponse {
		let calendar = "text/calendar; charset=utf-8"
		return switch outgoing {
		case .create(let text):
			try await transport.send(DAVRequest(method: "PUT", path: href, headers: ["content-type": calendar, "if-none-match": "*"], body: text))
		case .update(let text, let etag):
			try await transport.send(DAVRequest(method: "PUT", path: href, headers: ["content-type": calendar, "if-match": etag], body: text))
		case .delete(let etag):
			try await transport.send(DAVRequest(method: "DELETE", path: href, headers: ["if-match": etag]))
		}
	}

	func syncCollection(_ list: String, token: String) async throws -> DAVResponse {
		try await report(list, """
		<d:sync-collection xmlns:d="DAV:"><d:sync-token>\(Self.escape(token))</d:sync-token>\
		<d:sync-level>1</d:sync-level><d:prop><d:getetag/></d:prop></d:sync-collection>
		""")
	}

	func multiget(_ list: String, hrefs: [String]) async throws -> DAVResponse {
		let items = hrefs.map { "<d:href>\(Self.escape($0))</d:href>" }.joined()
		return try await report(list, """
		<c:calendar-multiget xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">\
		<d:prop><d:getetag/><c:calendar-data/></d:prop>\(items)</c:calendar-multiget>
		""")
	}

	func propfind(_ path: String, depth: String, _ properties: String) async throws -> DAVResponse {
		try await transport.send(DAVRequest(
			method: "PROPFIND", path: path,
			headers: ["content-type": "application/xml; charset=utf-8", "depth": depth],
			body: #"<?xml version="1.0" encoding="UTF-8"?><d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:a="http://apple.com/ns/ical/"><d:prop>"#
				+ properties + "</d:prop></d:propfind>"
		))
	}

	func lists(in home: String) async throws -> DAVResponse {
		try await propfind(home, depth: "1", """
		<d:resourcetype/><d:displayname/><c:supported-calendar-component-set/><d:current-user-privilege-set/>\
		<d:sync-token/><a:calendar-color/><a:calendar-order/>
		""")
	}

	private func report(_ list: String, _ xml: String) async throws -> DAVResponse {
		// sync-collection は Depth 0 に限る(RFC 6578 §3.2)。範囲は sync-level で決まる。
		try await transport.send(DAVRequest(
			method: "REPORT", path: list,
			headers: ["content-type": "application/xml; charset=utf-8", "depth": "0"],
			body: #"<?xml version="1.0" encoding="UTF-8"?>"# + xml
		))
	}

	private static func escape(_ text: String) -> String {
		text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
	}
}
