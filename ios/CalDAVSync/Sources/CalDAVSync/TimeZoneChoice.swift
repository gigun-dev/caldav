import Foundation

/// 時間帯を選ぶ画面の 1 行。
///
/// 純正は国の名前を都市に添えて出すが、時間帯から国を知る公開の API がない。代わりに、時間帯の呼び名(「米国東部時間」など)で探せる。
public struct TimeZoneChoice: Identifiable, Sendable {
	public var id: String { zone.identifier }
	public let zone: TimeZone
	public let city: String
	/// 「イギリス時間」「日本時間」のような、場所の名前での呼び名。時間帯が 1 つの国では、国の名前になる。
	private let place: String
	/// 「米国東部時間（GMT-5）」。ずれは、その期日の時のもの。
	public let detail: String

	public static func all(at date: Date, locale: Locale = .current) -> [TimeZoneChoice] {
		let formatter = cityFormatter(locale)
		return TimeZone.knownTimeZoneIdentifiers.compactMap(TimeZone.init(identifier:)).map { TimeZoneChoice($0, date, locale, formatter) }
			.sorted { $0.city.localizedStandardCompare($1.city) == .orderedAscending }
	}

	public init(_ zone: TimeZone, at date: Date, locale: Locale = .current) { self.init(zone, date, locale, Self.cityFormatter(locale)) }

	private init(_ zone: TimeZone, _ date: Date, _ locale: Locale, _ formatter: DateFormatter) {
		self.zone = zone
		formatter.timeZone = zone
		// 都市で決まらない時間帯(GMT や固定のずれ)は「不明な都市」になる。
		formatter.dateFormat = "VVVV"
		place = formatter.string(from: date)
		formatter.dateFormat = "VVV"
		city = zone.identifier.contains("/") && !zone.isUTC ? formatter.string(from: date) : zone.identifier
		let offset = zone.offsetText(at: date)
		detail = zone.localizedName(for: .generic, locale: locale).map { $0 == offset ? offset : "\($0)（\(offset)）" } ?? offset
	}

	private static func cityFormatter(_ locale: Locale) -> DateFormatter {
		let formatter = DateFormatter()
		formatter.locale = locale
		return formatter
	}

	public func matches(_ query: String) -> Bool {
		[city, place, detail, zone.identifier.replacing("_", with: " ")].contains { $0.localizedStandardContains(query) }
	}
}

extension TimeZone {
	/// `GMT-5`、`GMT+5:30`。
	func offsetText(at date: Date) -> String {
		let offset = secondsFromGMT(for: date), minutes = abs(offset) / 60
		return "GMT" + (minutes == 0 ? "" : (offset < 0 ? "-" : "+") + "\(minutes / 60)" + (minutes % 60 == 0 ? "" : ":" + padded(minutes % 60, 2)))
	}
}
