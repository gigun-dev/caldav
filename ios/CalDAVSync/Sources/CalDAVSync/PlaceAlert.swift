import Foundation

/// 場所に着いたとき・離れたときに知らせる印。仕様は docs/modeling/18。
public enum PlaceAlert: Hashable, Sendable {
	case arrive(Place), leave(Place)
	/// 車とつながったとき・切れたとき。
	case enterCar, leaveCar

	public var place: Place? {
		switch self {
		case .arrive(let place), .leave(let place): place
		case .enterCar, .leaveCar: nil
		}
	}

	public var isLeaving: Bool { if case .leave = self { true } else { false } }

	public var label: String {
		switch self {
		case .arrive: "到着時"
		case .leave: "出発時"
		case .enterCar: "乗車時"
		case .leaveCar: "降車時"
		}
	}

	public var text: String { place.map { "\(label): \($0.title)" } ?? label }

	/// 通知に出す文。純正の iOS 27.3 と同じ。一覧の札の「到着時」とは違う。
	var notice: String {
		switch self {
		case .arrive(let place): "到着: \(place.title)"
		case .leave(let place): "出発: \(place.title)"
		case .enterCar: "車に乗りました"
		case .leaveCar: "車から降りました"
		}
	}

	public static func alert(at place: Place, leaving: Bool) -> PlaceAlert { leaving ? .leave(place) : .arrive(place) }
}

public struct Place: Hashable, Sendable, Codable {
	/// 純正の円の下限。これより小さいと、位置の誤差で鳴らないことがある。
	public static let smallestRadius = 100.0
	/// 純正の円の上限。
	public static let largestRadius = 240_000.0

	public let title: String
	/// 行ごとに改行で分けた住所。
	public let address: String
	public let latitude: Double, longitude: Double
	/// メートル。
	public var radius: Double

	public init(title: String, address: String = "", latitude: Double, longitude: Double, radius: Double = smallestRadius) {
		(self.title, self.address, self.latitude, self.longitude, self.radius) = (title, address, latitude, longitude, radius)
	}

	/// 位置が読めなければ nil。
	fileprivate init?(_ line: TaskDocument.Line) {
		func text(_ name: String) -> String {
			// iOS は改行を「\\n」と書く(docs/modeling/06)。
			(line.parameter(name) ?? "").trimmingCharacters(in: ["\""]).replacing(#/\\{1,2}[nN]/#, with: "\n")
		}
		let value = line.value.lowercased()
		guard value.hasPrefix("geo:") else { return nil }
		// 高さ(3 つ目)や、「;」の後の付け足しがあってもよい(RFC 5870)。
		let numbers = value.dropFirst(4).prefix { $0 != ";" }.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
		guard numbers.count >= 2, let latitude = numbers[0], let longitude = numbers[1], abs(latitude) <= 90, abs(longitude) <= 180 else { return nil }
		let radius = line.parameter("X-APPLE-RADIUS").flatMap { Double($0.trimmingCharacters(in: ["\""])) } ?? 0
		self.init(title: text("X-TITLE"), address: text("X-ADDRESS"), latitude: latitude, longitude: longitude, radius: radius > 0 && radius.isFinite ? radius : Self.smallestRadius)
	}

	fileprivate var line: TaskDocument.Line {
		func parameter(_ name: String, _ text: String) -> String {
			// 引用符は値に書けない。末尾の「\」は、閉じる引用符と合わさって行を壊す。
			let text = String(text.unicodeScalars.filter { $0.properties.generalCategory != .control || $0 == "\n" || $0 == "\r" })
			let safe = text.replacing("\"", with: "").replacing("\\", with: "＼").replacing(#/\r\n|\r|\n/#, with: "\\\\n")
			return ";\(name)=" + (safe.contains { ":;,".contains($0) } ? "\"\(safe)\"" : safe)
		}
		func degrees(_ value: Double) -> String { String(format: "%.6f", value) }
		return .init("X-APPLE-STRUCTURED-LOCATION;VALUE=URI" + (address.isEmpty ? "" : parameter("X-ADDRESS", address))
			+ ";X-APPLE-RADIUS=\(radius.formatted(.number.grouping(.never).locale(.init(identifier: "en_US_POSIX")).precision(.fractionLength(0...6))));X-APPLE-REFERENCEFRAME=1" + parameter("X-TITLE", title) + ":geo:\(degrees(latitude)),\(degrees(longitude))")
	}
}

extension [TaskDocument.Line] {
	/// 場所で鳴る通知か。TRIGGER の日時は飾りなので、時刻の通知として扱わない。
	var isPlaceAlarm: Bool { contains { $0.name == "X-APPLE-PROXIMITY" || $0.name == "PROXIMITY" } }

	fileprivate var placeAlert: PlaceAlert? {
		guard ["DISPLAY", "AUDIO"].contains(first(where: { $0.name == "ACTION" })?.value.uppercased()) else { return nil }
		let place = first { $0.name == "X-APPLE-STRUCTURED-LOCATION" }.flatMap(Place.init)
		return switch first(where: { $0.name == "X-APPLE-PROXIMITY" })?.value.uppercased() {
		case "ARRIVE": place.map(PlaceAlert.arrive)
		case "DEPART": place.map(PlaceAlert.leave)
		case "CONNECT": .enterCar
		case "DISCONNECT": .leaveCar
		default: nil
		}
	}

	/// 残した競合を画面に出すために読む。
	static func placeAlert(in alarm: String) -> PlaceAlert? { alarm.components(separatedBy: "\n").map { TaskDocument.Line($0) }.placeAlert }
}

extension TaskDocument {
	var placeAlerts: [(alert: PlaceAlert, key: String)] { alarms.compactMap { alarm in alarm.placeAlert.map { ($0, alarm.alarmKey) } } }
	/// 画面で変えられるのは 1 つだけ。
	var placeAlert: PlaceAlert? { placeAlerts.first?.alert }

	/// 純正と同じく、変えたら新しい通知にする。同じ番号のままだと、他の端末が変更に気づかないことがある。
	mutating func setPlaceAlert(_ alert: PlaceAlert?) {
		// 同じ通知は重なっていることがあるので、まとめて替える。別の場所のものは残す。
		let old = placeAlert, before = self
		var new = alarms.filter { $0.placeAlert == nil || $0.placeAlert != old }
		if let alert {
			let id = UUID().uuidString
			let event = switch alert {
			case .arrive: "ARRIVE"
			case .leave: "DEPART"
			case .enterCar: "CONNECT"
			case .leaveCar: "DISCONNECT"
			}
			// TRIGGER は必ず要る(RFC 5545 §3.6.6)。純正が書く、過ぎた日時を入れる。
			let head = ["BEGIN:VALARM", "ACTION:DISPLAY", "DESCRIPTION:Reminder", "TRIGGER;VALUE=DATE-TIME:19760401T005545Z", "UID:\(id)", "X-APPLE-PROXIMITY:\(event)"]
			// 先頭に置く。後ろに足すと、残した別の場所のほうが画面に出る。
			new.insert(head.map { Line($0) } + (alert.place.map { [$0.line] } ?? []) + ["X-WR-ALARMUID:\(id)", "END:VALARM"].map { Line($0) }, at: 0)
		}
		setAlarms(new)
		removeOrphanSnoozes(from: [before])
	}
}
