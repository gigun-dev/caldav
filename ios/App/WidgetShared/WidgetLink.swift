import Foundation

/// アプリとウィジェットの受け渡し。
nonisolated enum WidgetLink {
	static let file = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.dev.gigun.caldav-client")?.appending(path: "widget.json")

	/// 押したときに開くリスト。自分のウィジェットからは登録なしで届くので、ほかのアプリからも呼べる URL スキームは登録しない。
	static func url(list: String) -> URL? {
		var parts = URLComponents()
		(parts.scheme, parts.host, parts.queryItems) = ("caldav-client", "list", [URLQueryItem(name: "href", value: list)])
		return parts.url
	}

	static func list(in url: URL) -> String? {
		guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == "caldav-client", parts.host == "list" else { return nil }
		return parts.queryItems?.first { $0.name == "href" }?.value
	}
}
