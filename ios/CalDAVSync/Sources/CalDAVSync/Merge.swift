/// 競合を比べる単位。規則は docs/modeling/17「競合」、例は test/fixtures/client-sync/merge.json。
public enum FieldGroup: String, CaseIterable, Sendable {
	case title, notes, location, schedule, place, snooze, url, completion, priority, order

	var names: Set<String> {
		switch self {
		case .title: ["SUMMARY"]
		case .notes: ["DESCRIPTION"]
		// 地図の位置は場所の名前と対になる。片方だけ替えると、別の場所を指す。
		case .location: ["LOCATION", "X-APPLE-STRUCTURED-LOCATION", "GEO"]
		// 日時は組で扱う。片方の DTSTART ともう片方の DUE を混ぜると、開始が期日より後になりうる。
		// 時刻の通知(VALARM)も、期日と同じ時刻に付くのでこの組に含める。プロパティではないので、ここには書けない。
		case .schedule: ["DTSTART", "DTEND", "DUE", "DURATION", "RRULE", "RDATE", "EXDATE", "X-APPLE-ALTERNATIVE-DUE-DATE-FOR-CALENDAR"]
		// 場所の通知だけの組。
		case .place: []
		// 通知の確認と、後で知らせる通知。日時と場所の通知を合わせた後に扱う。
		case .snooze: []
		case .url: ["URL"]
		case .completion: ["STATUS", "COMPLETED", "PERCENT-COMPLETE"]
		case .priority: ["PRIORITY"]
		case .order: ["X-APPLE-SORT-ORDER"]
		}
	}

	/// 利用者が書いた中身か。負けた値を残すかどうかと、削除より優先するかどうかを決める。
	var isContent: Bool {
		switch self {
		case .title, .notes, .location, .schedule, .place, .url: true
		case .snooze, .completion, .priority, .order: false
		}
	}
}

/// 採らなかった方の内容。利用者が後から選び直せるように残す。
public enum Alternative: Equatable, Sendable, Codable {
	case field(group: String, lines: [String])
	/// もう片方では削除されていた。
	case deletion
	/// 項目ごとに合わせられなかった(1 つの資源に複数の部品)。
	case document(String)
}

struct MergeResult {
	/// nil は削除。
	var text: String?
	var alternatives: [Alternative] = []
}

/// `base` は両方が知っていた内容。`local` と `remote` の nil は削除。
func merge(base: String, local: String?, remote: String?) -> MergeResult {
	guard let local, let remote else {
		guard let kept = local ?? remote else { return MergeResult(text: nil) }
		return contentChanged(from: base, to: kept)
			? MergeResult(text: kept, alternatives: [.deletion])
			: MergeResult(text: nil)
	}
	if sameBytes(local, base) { return MergeResult(text: remote) }
	if sameBytes(remote, base) || sameBytes(local, remote) { return MergeResult(text: local) }

	let b = TaskDocument(base), l = TaskDocument(local), r = TaskDocument(remote)
	guard b.count == 1, l.count == 1, r.count == 1 else {
		return MergeResult(text: local, alternatives: [.document(remote)])
	}

	// サーバーの文書を土台にする。クライアントが知らない項目は、これでサーバーの今の値が残る。
	var result = r
	var alternatives: [Alternative] = [], changed = false
	for group in FieldGroup.allCases {
		let (bv, lv, rv) = (b.compared(group), l.compared(group), r.compared(group))
		guard !sameBytes(lv, bv), !sameBytes(lv, rv) else { continue }
		if group == .snooze {
			// もう片方が日時を変えていたら、前の日時の通知を後にした約束は捨てる。戻すと、変える前の通知が鳴る。
			guard sameBytes(result.compared(.schedule), l.compared(.schedule)) else { continue }
			let places = sameBytes(result.compared(.place), l.compared(.place)) ? l : result
			result.setAlarms(places.alarms(.place) + l.alarms(.schedule))
			changed = true
			continue
		}
		let lines = l.taskLines(group.names)
		result.replace(group.names, with: lines)
		result.addTimeZones(from: l, usedBy: lines)
		result.setAlarms(l.alarms(group), of: group)
		changed = true
		if group.isContent, !sameBytes(rv, bv) {
			alternatives.append(.field(group: group.rawValue, lines: r.values(group)))
		}
	}
	// 差が更新日時だけなら、送り直さずにサーバーの文書をそのまま使う。
	guard changed else { return MergeResult(text: remote) }
	result.removeOrphanSnoozes()
	let stamps: Set<String> = ["DTSTAMP", "LAST-MODIFIED"]
	for name in stamps { result.replace([name], with: l.taskLines([name])) }
	// 日時を変えた版の番号(RFC 5545 §3.8.7.4)。戻ると、古い版とみなされる。
	if let mine = l.sequence, mine > r.sequence ?? -1 { result.replace(["SEQUENCE"], with: l.taskLines(["SEQUENCE"])) }
	return MergeResult(text: result.text, alternatives: alternatives)
}

private func contentChanged(from base: String, to other: String) -> Bool {
	let b = TaskDocument(base), o = TaskDocument(other)
	guard b.count == 1, o.count == 1 else { return !sameBytes(base, other) }
	return FieldGroup.allCases.contains { $0.isContent && !sameBytes(b.compared($0), o.compared($0)) }
}

extension TaskDocument {
	/// 採らなかった方として残す形。通知は 1 つを 1 要素にまとめる。
	fileprivate func values(_ group: FieldGroup) -> [String] {
		sorted(properties(group.names)) + sorted(alarms(group).map { $0.map(\.logical).joined(separator: "\n") })
	}

	/// 通知を確認しただけ(`ACKNOWLEDGED`)か、後で知らせることにしただけでは、日時を変えたことにしない。
	fileprivate func compared(_ group: FieldGroup) -> [String] {
		if group == .snooze { return sorted(alarms.map { $0.map(\.logical).joined(separator: "\n") }) }
		// 番号のない通知を後にすると、番号も付く。
		return sorted(properties(group.names)) + sorted(alarms(group).filter { $0.snoozedID == nil }.map { $0.filter { !["ACKNOWLEDGED", "UID", "X-WR-ALARMUID"].contains($0.name) }.map(\.logical).joined(separator: "\n") })
	}

	fileprivate func alarms(_ group: FieldGroup) -> [[Line]] {
		switch group {
		case .schedule: alarms.filter { !$0.isPlaceAlarm }
		case .place: alarms.filter(\.isPlaceAlarm)
		default: []
		}
	}

	fileprivate mutating func setAlarms(_ new: [[Line]], of group: FieldGroup) {
		guard group == .schedule || group == .place else { return }
		setAlarms(alarms(group == .place ? .schedule : .place) + new)
	}

	private func sorted(_ values: [String]) -> [String] { values.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) } }

	/// `values` で残した内容に戻す。
	mutating func restore(_ group: FieldGroup, _ values: [String], zonesFrom other: TaskDocument?) {
		let lines = values.filter { !$0.contains("\n") }.map { Line($0) }
		replace(group.names, with: lines)
		let alarms = values.filter { $0.contains("\n") }.map { $0.components(separatedBy: "\n").map { Line($0) } }
		// 前の版は、場所の通知も日時の組に残していた。あれば、通知をすべて入れ替える。
		if group == .schedule, alarms.contains(where: \.isPlaceAlarm) { setAlarms(alarms) } else { setAlarms(alarms, of: group) }
		if let other { addTimeZones(from: other, usedBy: lines) }
		// 残した後にサーバーの内容が変わり、時間帯の定義がなくなっていることがある。
		for line in lines {
			guard let due = Due(line, device: .gmt), line.timeZoneID == due.timeZone.identifier else { continue }
			addTimeZone(due.timeZone, around: due.date)
		}
	}
}
