import CalDAVSync
import Foundation

/// アプリとウィジェットの受け渡し。
nonisolated enum WidgetLink {
	static let file = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.dev.gigun.caldav-client")?.appending(path: "widget.json")

	/// 押したときに開くもの。自分のウィジェットからは登録なしで届くので、ほかのアプリからも呼べる URL スキームは登録しない。
	static func url(list: String) -> URL? { url("list", ["href": list]) }
	static func url(event: EventOccurrence) -> URL? { url("event", ["href": event.href, "start": "\(event.start.timeIntervalSinceReferenceDate)"]) }
	static let today = url("today", [:])
	/// リマインダーのリストの一覧。
	static let lists = url("lists", [:])

	private static func url(_ host: String, _ values: [String: String]) -> URL? {
		var parts = URLComponents()
		(parts.scheme, parts.host, parts.queryItems) = ("caldav-client", host, values.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) })
		return parts.url
	}

	static func target(in url: URL) -> AlertTarget? {
		guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == "caldav-client" else { return nil }
		func value(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
		switch parts.host {
		case "list": return value("href").map(AlertTarget.init(list:))
		case "event":
			guard let href = value("href"), let start = value("start").flatMap(Double.init) else { return nil }
			return AlertTarget(event: href, start: Date(timeIntervalSinceReferenceDate: start))
		case "lists": return .allLists
		case "today": return AlertTarget(day: .now)
		default: return nil
		}
	}
}
