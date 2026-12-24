import Foundation

/// 207 の本体。名前空間の接頭辞はサーバーごとに違うので、URI と名前の組で読む。
struct Multistatus: Sendable {
	struct Response: Sendable {
		var href = ""
		/// 項目そのものの状態。削除なら 404。propstat の状態とは別。
		var status: Int?
		var etag: String?
		var calendarData: String?
	}

	var responses: [Response] = []
	var syncToken: String?

	init(_ data: Data) throws {
		let reader = Reader()
		let parser = XMLParser(data: data)
		parser.shouldProcessNamespaces = true
		parser.shouldResolveExternalEntities = false
		parser.delegate = reader
		guard parser.parse(), reader.sawRoot else { throw SyncProtocolError.unreadableResponse }
		self = reader.result
	}

	private init() {}

	private final class Reader: NSObject, XMLParserDelegate {
		var result = Multistatus()
		var sawRoot = false
		private var path: [String] = []
		private var text = ""
		private var response = Response()
		private var etag: String?, calendarData: String?, propStatus: Int?

		func parser(_: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName _: String?, attributes _: [String: String]) {
			let key = (namespaceURI == "DAV:" ? "D:" : namespaceURI == "urn:ietf:params:xml:ns:caldav" ? "C:" : "?:") + name
			if path.isEmpty { sawRoot = key == "D:multistatus" }
			path.append(key)
			text = ""
			switch key {
			case "D:response": response = Response()
			case "D:propstat": (etag, calendarData, propStatus) = (nil, nil, nil)
			default: break
			}
		}

		func parser(_: XMLParser, foundCharacters string: String) { text += string }
		func parser(_: XMLParser, foundCDATA data: Data) { text += String(decoding: data, as: UTF8.self) }

		func parser(_: XMLParser, didEndElement _: String, namespaceURI _: String?, qualifiedName _: String?) {
			let key = path.removeLast(), parent = path.last
			let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
			switch (parent, key) {
			case ("D:response", "D:href"): response.href = Self.path(trimmed)
			case ("D:response", "D:status"): response.status = Self.code(trimmed)
			case ("D:propstat", "D:status"): propStatus = Self.code(trimmed)
			case ("D:prop", "D:getetag"): etag = trimmed
			case ("D:prop", "C:calendar-data"): calendarData = text
			case (_, "D:propstat") where propStatus == 200:
				response.etag = etag ?? response.etag
				response.calendarData = calendarData ?? response.calendarData
			case (_, "D:response"): result.responses.append(response)
			case ("D:multistatus", "D:sync-token"): result.syncToken = trimmed
			default: break
			}
			text = ""
		}

		/// href は絶対 URL でも絶対パスでもよい(RFC 4918 §8.3)。保存先の鍵にするのでパスに揃える。
		private static func path(_ href: String) -> String {
			guard let parts = URLComponents(string: href), parts.host != nil else { return href }
			return parts.percentEncodedPath
		}

		private static func code(_ line: String) -> Int? {
			line.split(separator: " ").dropFirst().first.flatMap { Int($0) }
		}
	}
}

enum SyncProtocolError: Error { case unreadableResponse, incompleteResponse }
