import Foundation

/// 207 の本体。名前空間の接頭辞はサーバーごとに違うので、URI と名前の組で読む。
struct Multistatus: Sendable {
	struct Response: Sendable {
		var href = ""
		/// 項目そのものの状態。削除なら 404。propstat の状態とは別。
		var status: Int?
		/// 状態が 200 の propstat にあったものだけ。読めなかったプロパティは nil のまま。
		var properties = Properties()
		/// 種類を確かめるプロパティを、サーバーが一時的に返せなかった。
		fileprivate var failedToReadKind = false

		/// リストかどうかを判断できない。「リストではない」と混同すると、端末のリストを消してしまう。
		var isKindUnknown: Bool {
			if status == 404 { return false }
			return !properties.hasResourceType || failedToReadKind
		}
	}

	struct Properties: Sendable {
		var etag: String?
		var calendarData: String?
		var principal: String?
		var home: String?
		var hasResourceType = false
		var isCalendar = false
		var displayName: String?
		var components: Set<String>?
		var privileges: Set<String>?
		var syncToken: String?
		var color: String?
		var order: Int?

		/// 1 つの資源のプロパティは、状態ごとに別の propstat に分かれて返る。
		fileprivate mutating func merge(_ other: Properties) {
			etag = other.etag ?? etag
			calendarData = other.calendarData ?? calendarData
			principal = other.principal ?? principal
			home = other.home ?? home
			hasResourceType = hasResourceType || other.hasResourceType
			isCalendar = isCalendar || other.isCalendar
			displayName = other.displayName ?? displayName
			components = other.components ?? components
			privileges = other.privileges ?? privileges
			syncToken = other.syncToken ?? syncToken
			color = other.color ?? color
			order = other.order ?? order
		}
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
		private var found = Properties(), propStatus: Int?

		func parser(_: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName _: String?, attributes: [String: String]) {
			let prefix = switch namespaceURI {
			case "DAV:": "D:"
			case "urn:ietf:params:xml:ns:caldav": "C:"
			case "http://apple.com/ns/ical/": "A:"
			default: "?:"
			}
			let key = prefix + name
			if path.isEmpty { sawRoot = key == "D:multistatus" }
			let parent = path.last
			path.append(key)
			text = ""
			switch key {
			case "D:response": response = Response()
			case "D:propstat": (found, propStatus) = (Properties(), nil)
			case "D:resourcetype": found.hasResourceType = true
			case "C:calendar" where parent == "D:resourcetype": found.isCalendar = true
			case "C:supported-calendar-component-set": found.components = []
			case "C:comp" where parent == "C:supported-calendar-component-set":
				if let name = attributes["name"] { found.components?.insert(name.uppercased()) }
			case "D:current-user-privilege-set": found.privileges = []
			case _ where parent == "D:privilege": found.privileges?.insert(key)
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
			case ("D:prop", "D:getetag"): found.etag = trimmed
			case ("D:prop", "C:calendar-data"): found.calendarData = text
			case ("D:current-user-principal", "D:href"): found.principal = Self.path(trimmed)
			// 置き場所が複数あるサーバーもある。最初の 1 つを使う。
			case ("C:calendar-home-set", "D:href"): found.home = found.home ?? Self.path(trimmed)
			case ("D:prop", "D:displayname"): found.displayName = trimmed
			case ("D:prop", "D:sync-token"): found.syncToken = trimmed
			case ("D:prop", "A:calendar-color"): found.color = trimmed
			case ("D:prop", "A:calendar-order"): found.order = Int(trimmed)
			case (_, "D:propstat") where propStatus == 200: response.properties.merge(found)
			// 404 は「このプロパティはない」という正しい答えなので、失敗に数えない。
			case (_, "D:propstat") where propStatus != 404 && (found.hasResourceType || found.components != nil): response.failedToReadKind = true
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
