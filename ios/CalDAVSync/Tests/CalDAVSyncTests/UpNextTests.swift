import Foundation
import Testing
@testable import CalDAVSync

/// 期待する値は、純正(iOS 27.3)に同じ予定を入れて見えたもの。今は 12 月 27 日の 9 時 25 分。
@Suite struct UpNextTests {
	private static let calendar = Calendar.gregorian(tokyo)

	/// 「題名 日.時:分-日.時:分 @場所」。日は 27 日を 0 とする。時刻がなければ終日。
	private static func event(_ text: String) -> EventOccurrence {
		let parts = text.split(separator: " ").map(String.init), times = parts[1].split(separator: "~").map(String.init)
		func date(_ text: String) -> Date {
			let day = text.split(separator: "."), time = day.count > 1 ? day[1].split(separator: ":").compactMap { Int($0) } : [0, 0]
			return calendar.date(from: DateComponents(year: 2026, month: 12, day: 27 + Int(day[0])!, hour: time[0], minute: time[1]))!
		}
		return EventOccurrence(id: parts[0], key: .distantPast, href: parts[0], list: "l", title: parts[0], location: parts.count > 2 ? parts[2] : "",
			start: date(times[0]), end: date(times[1]), isAllDay: !times[0].contains("."), isRecurring: false)
	}

	private static func upNext(_ events: [String], at time: (Int, Int) = (9, 25), hidesAllDay: Bool = false) -> UpNext {
		UpNext(events.map(event), now: calendar.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: time.0, minute: time.1))!, hidesAllDay: hidesAllDay, device: tokyo)
	}

	private static func text(_ rows: [UpNext.Row]) -> [String] {
		rows.map { row in
			switch row {
			case .allDay(let event): "終日 \(event.title)"
			case .allDays(let events): "\(events.count)件の終日"
			case .otherAllDays(let events): "他\(events.count)件の終日"
			case .event(let event, _, let showsLocation): event.title + (showsLocation ? "@" : "")
			case .others(let events): "他\(events.count)件"
			case .heading(let date): "\(calendar.component(.day, from: date))日"
			case .nothing: "なし"
			}
		}
	}

	private struct Scene: CustomTestStringConvertible {
		let testDescription: String, events: [String], small: [String], left: [String], right: [String], large: [Range<Int>], tall: [Range<Int>]
	}

	private static let scenes: [Scene] = [
		Scene(testDescription: "多い日", events: ["記念日 0~1", "牛乳 0~1", "朝会 0.9:30~0.10:00 A", "定例 0.10:00~0.11:00 本社", "設計 0.10:30~0.12:00", "昼食 0.12:00~0.13:00 駅前", "準備 0.14:00~0.14:45", "歯医者 0.16:30~0.17:30", "夕食会 0.19:00~0.21:00 銀座", "明日1 1.9:00~1.10:00", "明日2 1.11:00~1.13:00 大阪", "明日3 1.14:00~1.14:30"],
			small: ["2件の終日", "朝会", "他6件"], left: ["終日 牛乳", "終日 記念日", "朝会"], right: ["定例", "設計", "昼食", "他3件"], large: [9 ..< 15, 15 ..< 21], tall: [9 ..< 21, 9 ..< 17]),
		Scene(testDescription: "先の日だけ", events: ["牛乳 0~1", "終わった 0.8:00~0.8:30", "三日後 3.10:00~3.11:00 大阪", "三日後の終日 3~4", "四日後 4.10:00~4.11:00"],
			small: ["終日 牛乳"], left: ["終日 牛乳"], right: ["30日", "終日 三日後の終日", "三日後", "31日", "他1件"], large: [9 ..< 13, 9 ..< 16], tall: [9 ..< 17, 9 ..< 21]),
		Scene(testDescription: "始まって15分を過ぎた予定", events: ["牛乳 0~1", "進行中 0.9:00~0.10:00 会議室", "午後 0.15:00~0.16:00", "明日の終日 1~2", "明日の朝 1.9:00~1.10:00", "明後日 2.10:00~2.11:00"],
			small: ["終日 牛乳", "午後"], left: ["終日 牛乳", "午後"], right: ["28日", "終日 明日の終日", "明日の朝", "29日", "他1件"], large: [9 ..< 16, 9 ..< 13], tall: [9 ..< 17, 9 ..< 17]),
		Scene(testDescription: "日をまたぐ予定", events: ["旅行 -1.14:00~1.7:00 京都", "終日A 0~1", "終日B -1~2", "牛乳 0~1", "深夜 0.23:00~1.1:00", "短い 0.10:00~0.10:10", "明日A 1~2"],
			small: ["3件の終日", "旅行", "他2件"], left: ["終日 終日B", "終日 牛乳", "終日 終日A"], right: ["旅行@", "短い", "深夜"], large: [9 ..< 16, 16 ..< 23], tall: [8 ..< 16, 16 ..< 24]),
		Scene(testDescription: "明日の早朝と夜", events: ["牛乳 0~1", "夜 0.20:00~0.21:00 京都", "早朝 1.6:00~1.7:00", "明日の夜 1.22:00~1.23:00"],
			small: ["終日 牛乳", "夜@"], left: ["終日 牛乳", "夜@"], right: ["28日", "早朝", "明日の夜"], large: [9 ..< 15, 15 ..< 21], tall: [9 ..< 21, 6 ..< 18]),
		Scene(testDescription: "今日は空", events: ["明日の夜 1.20:00~1.21:00"], small: [], left: [], right: ["28日", "明日の夜"], large: [9 ..< 13, 20 ..< 24], tall: [9 ..< 17, 16 ..< 24]),
		Scene(testDescription: "終日が4件", events: ["A 0~1", "B 0~1", "C 0~1", "D 0~1", "昼 0.12:00~0.13:00", "午後 0.15:00~0.16:00", "明日 1.15:00~1.16:00"],
			small: ["4件の終日", "昼", "他1件"], left: ["終日 A", "終日 B", "他2件の終日"], right: ["昼", "午後", "28日", "明日"], large: [9 ..< 16, 15 ..< 19], tall: [9 ..< 17, 15 ..< 23]),
		Scene(testDescription: "始まってすぐ", events: ["昨日から -1.14:00~0.12:00", "12分前 0.9:13~0.12:13 会議室", "15分前 0.9:10~0.10:10", "9分前 0.9:16~0.10:16", "終日 0~1", "元日 5~6"],
			small: ["終日 終日", "昨日から", "他2件"], left: ["終日 終日", "昨日から"], right: ["12分前@", "9分前", "1日", "終日 元日"], large: [9 ..< 13, 9 ..< 16], tall: [9 ..< 17, 9 ..< 21]),
		Scene(testDescription: "予定が3件と明日の終日が3件", events: ["一 0.12:00~0.13:00 駅前", "二 0.14:00~0.15:00 会議室", "三 0.16:00~0.17:00", "A 1~2", "B 1~2", "C 1~2", "朝 1.9:00~1.10:00"],
			small: ["一", "二"], left: ["一@"], right: ["二@", "三", "28日", "3件の終日"], large: [9 ..< 13, 13 ..< 17], tall: [9 ..< 17, 9 ..< 17]),
		Scene(testDescription: "明日に入りきらない", events: ["A 0~1", "B 0~1", "昼 0.12:00~0.13:00 駅前", "明日A 1~2", "朝 1.9:00~1.10:00", "明日の昼 1.12:00~1.13:00", "晩 1.19:00~1.20:00"],
			small: ["2件の終日", "昼@"], left: ["終日 A", "終日 B", "昼"], right: ["28日", "終日 明日A", "朝", "明日の昼", "他1件"], large: [9 ..< 13, 9 ..< 16], tall: [9 ..< 17, 9 ..< 20]),
		Scene(testDescription: "終日の1件が入らない日は、出さない", events: ["旅行 -1.14:00~1", "丸一日 1.0:00~2", "明日の昼 1.12:00~1.13:00", "明後日の終日 2~3", "明後日の昼 2.12:00~2.13:00"],
			small: ["旅行"], left: ["旅行"], right: ["28日", "丸一日", "明日の昼"], large: [9 ..< 16, 16 ..< 23], tall: [8 ..< 16, 16 ..< 24]),
	]

	@Test(arguments: scenes) private func `純正と同じものを出す`(scene: Scene) {
		let upNext = Self.upNext(scene.events), medium = upNext.rows(left: 78, right: 125)
		#expect(Self.text(upNext.rows(left: 78, right: nil).left) == scene.small)
		#expect(Self.text(medium.left) == scene.left)
		#expect(Self.text(medium.right) == scene.right)
		let large = upNext.columns(hours: 4 ... 7), tall = upNext.columns(hours: 8 ... 12)
		#expect([large.left.hours, large.right.hours] == scene.large)
		#expect([tall.left.hours, tall.right.hours] == scene.tall)
	}

	private struct ListScene: CustomTestStringConvertible {
		let testDescription: String, events: [String], large: [String], tall: [String]
	}

	private static let holiday = "元日 5~6"
	private static let halfHours = ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m"].enumerated().map { i, name in
		"\(name) 0.\(11 + i / 2):\(i % 2 * 30)~0.\(11 + (i + 1) / 2):\((i + 1) % 2 * 30)"
	}
	private static let listScenes: [ListScene] = [
		ListScene(testDescription: "明日の終日が2件", events: ["創立 0~1", "朝会 0.9:30~0.10:00", "定例 0.10:00~0.11:00", "設計 0.10:30~0.12:00", "昼食 0.12:00~0.13:00", "歯医者 0.16:30~0.17:30", "A 1~2", "B 1~2", "明日1 1.9:00~1.10:00", "明日2 1.11:00~1.13:00", "五日後 5.10:00~5.11:00", "旅行 5.23:20~7.8:40", holiday],
			large: ["27日", "終日 創立", "設計", "昼食", "歯医者", "28日", "2件の終日", "明日1", "他1件"],
			tall: ["27日", "終日 創立", "設計", "昼食", "歯医者", "28日", "終日 A", "終日 B", "明日1", "明日2", "1日", "終日 元日", "五日後", "旅行"]),
		ListScene(testDescription: "今日は空で、7日先まで", events: ["明日 1.9:00~1.10:00", "三日後 3.10:00~3.11:00", "七日後 7.10:00~7.11:00", "八日後 8.10:00~8.11:00"],
			large: ["27日", "なし", "28日", "明日", "30日", "三日後", "3日", "七日後"], tall: ["27日", "なし", "28日", "明日", "30日", "三日後", "3日", "七日後"]),
		ListScene(testDescription: "今日だけで埋まる", events: halfHours + ["明日 1.9:00~1.10:00"],
			large: ["27日", "a", "b", "c", "d", "e", "f", "他7件"], tall: ["27日", "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k"]),
		ListScene(testDescription: "終日が3件以上なら、空いていても畳む", events: ["A 0~1", "B 0~1", "C 0~1", "昼 0.12:00~0.13:00", "D 1~2", "E 1~2", "F 1~2", "G 1~2", holiday],
			large: ["27日", "3件の終日", "昼", "28日", "4件の終日", "1日", "終日 元日"], tall: ["27日", "3件の終日", "昼", "28日", "4件の終日", "1日", "終日 元日"]),
		ListScene(testDescription: "2件の終日は、日ごとに畳むか決める", events: ["A 0~1", "B 0~1", "a 0.12:00~0.13:00", "b 0.13:00~0.14:00", "C 1~2", "D 1~2", "c 1.12:00~1.13:00", "d 1.13:00~1.14:00", "E 2~3", "F 2~3", "e 2.12:00~2.13:00", "f 2.13:00~2.14:00"],
			large: ["27日", "終日 A", "終日 B", "a", "b", "28日", "2件の終日", "c", "d"],
			tall: ["27日", "終日 A", "終日 B", "a", "b", "28日", "終日 C", "終日 D", "c", "d", "29日", "2件の終日", "e", "f"]),
		ListScene(testDescription: "畳めば入る日", events: ["A 0~1", "B 0~1", "C 1~2", "D 1~2", "g 1.12:00~1.13:00", "h 1.13:00~1.14:00", "i 1.14:00~1.15:00", "j 1.15:00~1.16:00"] + halfHours.prefix(6),
			large: ["27日", "2件の終日", "a", "b", "c", "d", "e", "f"], tall: ["27日", "終日 A", "終日 B", "a", "b", "c", "d", "e", "f", "28日", "2件の終日", "g", "h", "他2件"]),
		ListScene(testDescription: "次の日は件数だけ", events: ["A 0~1", "B 0~1", "明日 1.12:00~1.13:00", "明後日 2.12:00~2.13:00"] + halfHours.prefix(4),
			large: ["27日", "終日 A", "終日 B", "a", "b", "c", "d", "28日", "他1件"], tall: ["27日", "終日 A", "終日 B", "a", "b", "c", "d", "28日", "明日", "29日", "明後日"]),
		ListScene(testDescription: "次の日は終日だけ", events: ["A 0~1", "B 0~1", "C 1~2", "明日 1.12:00~1.13:00", "明後日 2.12:00~2.13:00"] + halfHours.prefix(4),
			large: ["27日", "終日 A", "終日 B", "a", "b", "c", "d", "28日", "終日 C"], tall: ["27日", "終日 A", "終日 B", "a", "b", "c", "d", "28日", "終日 C", "明日", "29日", "明後日"]),
	]

	/// 高さは、402 pt 幅の iPhone の大と縦長の特大。
	@Test(arguments: listScenes) private func `「リスト」も純正と同じものを出す`(scene: ListScene) {
		let upNext = Self.upNext(scene.events, at: (10, 26))
		#expect(Self.text(upNext.list(height: 332.6)) == scene.large)
		#expect(Self.text(upNext.list(height: 533.3)) == scene.tall)
	}

	@Test func `入らない予定は件数で出し、範囲をまたぐ予定は切って両方の列に出す`() {
		let columns = Self.upNext(["旅行 -1.14:00~1.7:00", "深夜 0.23:00~1.1:00"]).columns(hours: 4 ... 7)
		#expect(columns.left.others.isEmpty && columns.right.others.map(\.title) == ["深夜"])
		for column in [columns.left, columns.right] {
			let blocks = column.blocks(shortest: 20)
			#expect(blocks.map(\.id) == ["旅行"] && blocks[0].start == column.hours.lowerBound * 60 && blocks[0].end == column.hours.upperBound * 60)
		}
	}

	@Test func `夜遅くは、日の終わりに合わせて前の時間から出す`() {
		#expect(Self.upNext([], at: (22, 30)).columns(hours: 4 ... 7).left.hours == 20 ..< 24)
	}

	@Test func `終日の予定を隠す`() {
		let upNext = Self.upNext(["A 0~1", "B 1~2"], hidesAllDay: true), rows = upNext.rows(left: 78, right: 125)
		#expect(rows.left.isEmpty && rows.right.isEmpty && upNext.today.allDay.isEmpty)
	}

	@Test func `見せるものが変わる時刻を順に返す`() {
		let events = ["会議 0.10:00~0.11:00", "旅行 -1.14:00~1.7:00", "終日 0~1"].map(Self.event), now = Self.upNext([]).now
		let found = UpNext.changes(events, from: now, until: now.addingTimeInterval(86400), device: tokyo).map { Self.calendar.dateComponents([.day, .hour, .minute], from: $0) }
		#expect(found.map { [$0.day, $0.hour, $0.minute] } == [[27, 10, 15], [27, 11, 0], [28, 0, 0], [28, 7, 0]])
	}
}
