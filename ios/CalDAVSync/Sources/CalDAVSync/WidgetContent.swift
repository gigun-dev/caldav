import Foundation

/// ウィジェットに見せる内容。アプリが共有のフォルダに書き、ウィジェットは読むだけにする(docs/modeling/22)。
/// 保存先そのものを共有しないのは、2 つのプログラムが同じ SQLite を開くと、iOS が鍵を持ったまま止めたアプリを終わらせるため。
public struct WidgetContent: Codable, Equatable, Sendable {
	public struct List: Codable, Equatable, Sendable, Identifiable {
		public var id: String { href }
		public let href: String, name: String, color: String?, isWritable: Bool
		/// 残りの件数。`rows` には始めの分しか入れない。
		public let count: Int
		/// 1 つもないのか、全部済ませたのかで、文を変える。
		public let hasClosed: Bool
		public let rows: [Row]

		public init(href: String, name: String, color: String?, isWritable: Bool, count: Int, hasClosed: Bool, rows: [Row]) {
			(self.href, self.name, self.color, self.isWritable, self.count, self.hasClosed, self.rows) = (href, name, color, isWritable, count, hasClosed, rows)
		}
	}

	public struct Row: Codable, Equatable, Sendable, Identifiable {
		public var id: String { href }
		public let href: String, title: String
		/// 出したときの期日。押されたときに、同じ回がまだ残っているかを確かめる。
		public let occurrence: String?

		public init(href: String, title: String, occurrence: String?) { (self.href, self.title, self.occurrence) = (href, title, occurrence) }
	}

	/// 期日のあるリマインダー。
	public struct Deadline: Codable, Equatable, Sendable {
		public let list: String, title: String
		/// 日付だけなら、その日の 0 時。
		public let date: Date, hasTime: Bool

		public init(list: String, title: String, date: Date, hasTime: Bool) { (self.list, self.title, self.date, self.hasTime) = (list, title, date, hasTime) }
	}

	/// カレンダーのウィジェットに見せる予定。
	public struct Schedule: Codable, Equatable, Sendable {
		public struct Calendar: Codable, Equatable, Sendable, Identifiable {
			public var id: String { href }
			public let href: String, name: String, color: String?
			/// アプリで隠しているカレンダー。
			public let isHidden: Bool
		}

		public let calendars: [Calendar]
		let events: [EventOccurrence]
		let timeZone: String
		/// ここから先の予定は書いていない。
		public let end: Date

		/// 追加画面で見せる例。
		public static func sample(at now: Date, device: TimeZone = .current) -> [EventOccurrence] {
			let hour = Foundation.Calendar.gregorian(device).dateInterval(of: .hour, for: now)?.end ?? now
			return [("デザインの打ち合わせ", 0, 1), ("昼食", 2, 1), ("歯医者", 24, 1)].map { title, start, length in
				let start = hour.addingTimeInterval(Double(start) * 3600)
				return EventOccurrence(id: title, key: start, href: title, list: "", title: title, location: "", start: start, end: start.addingTimeInterval(Double(length) * 3600), isAllDay: false, isRecurring: false)
			}
		}

		/// `calendars` の予定。終日の予定は、書いた後に時間帯が変わっても同じ日付に出す。
		public func events(in calendars: Set<String>, device: TimeZone = .current) -> [EventOccurrence] {
			let shown = events.filter { calendars.contains($0.list) }
			return shown.map { event in
				guard event.isAllDay else { return event }
				return EventOccurrence(id: event.id, key: event.key, href: event.href, list: event.list, title: event.title, location: event.location,
					start: day(event.start, in: device), end: day(event.end, in: device), isAllDay: true, isRecurring: event.isRecurring)
			}
		}

		/// 書いたときの日付を、今の時間帯の同じ日付にする。
		fileprivate func day(_ date: Date, in device: TimeZone) -> Date {
			guard let written = TimeZone(identifier: timeZone), written != device else { return date }
			return Foundation.Calendar.gregorian(device).date(from: Foundation.Calendar.gregorian(written).dateComponents([.year, .month, .day], from: date)) ?? date
		}
	}

	/// いちばん大きいウィジェットに入る行の数。
	public static let maxRows = 12

	public var lists: [List]
	/// 前の版のアプリが書いたものにはない。
	public var schedule: Schedule?
	/// `schedule` と同じ日までの分。期限の過ぎたものは、いつのものでも入れる。
	var deadlines: [Deadline]?

	public init(lists: [List], schedule: Schedule? = nil) { (self.lists, self.schedule) = (lists, schedule) }

	/// 日付だけの期日は、書いた後に時間帯が変わっても同じ日付にする。書いていなければ nil。
	public func deadlines(device: TimeZone = .current) -> (all: [Deadline], end: Date)? {
		guard let schedule, let deadlines else { return nil }
		return (deadlines.map { $0.hasTime ? $0 : Deadline(list: $0.list, title: $0.title, date: schedule.day($0.date, in: device), hasTime: false) }, schedule.end)
	}

	/// アカウントがないときは nil。
	public init?(contentsOf file: URL) {
		guard let data = try? Data(contentsOf: file), let content = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
		self = content
	}
}

extension TaskDocument {
	/// どの回かを表す値。端末の時間帯で変わる日時に直さず、書かれているまま比べる。
	var occurrence: String? { (taskLines(["DUE"]).first ?? taskLines(["DTSTART"]).first)?.value }
}
