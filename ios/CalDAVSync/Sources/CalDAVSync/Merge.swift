/// 競合を比べる単位。規則は docs/modeling/17「競合」、例は test/fixtures/client-sync/merge.json。
public enum FieldGroup: String, CaseIterable, Sendable {
	case title, notes, schedule, url, completion, priority, order

	var names: Set<String> {
		switch self {
		case .title: ["SUMMARY"]
		case .notes: ["DESCRIPTION"]
		// 日時は組で扱う。片方の DTSTART ともう片方の DUE を混ぜると、開始が期日より後になりうる。
		case .schedule: ["DTSTART", "DUE", "DURATION", "RRULE", "RDATE", "EXDATE", "X-APPLE-ALTERNATIVE-DUE-DATE-FOR-CALENDAR"]
		case .url: ["URL"]
		case .completion: ["STATUS", "COMPLETED", "PERCENT-COMPLETE"]
		case .priority: ["PRIORITY"]
		case .order: ["X-APPLE-SORT-ORDER"]
		}
	}

	/// 利用者が書いた中身か。負けた値を残すかどうかと、削除より優先するかどうかを決める。
	var isContent: Bool {
		switch self {
		case .title, .notes, .schedule, .url: true
		case .completion, .priority, .order: false
		}
	}
}

/// 採らなかった方の内容。利用者が後から選び直せるように残す。
public enum Alternative: Equatable, Sendable, Codable {
	case field(group: String, lines: [String])
	/// もう片方では削除されていた。
	case deletion
	/// 項目ごとに合わせられなかった(1 つの資源に複数の VTODO)。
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
	guard b.taskCount == 1, l.taskCount == 1, r.taskCount == 1 else {
		return MergeResult(text: local, alternatives: [.document(remote)])
	}

	// サーバーの文書を土台にする。クライアントが知らない項目は、これでサーバーの今の値が残る。
	var result = r
	var alternatives: [Alternative] = [], changed = false
	for group in FieldGroup.allCases {
		let (bv, lv, rv) = (b.sorted(group), l.sorted(group), r.sorted(group))
		guard !sameBytes(lv, bv), !sameBytes(lv, rv) else { continue }
		let lines = l.taskLines(group.names)
		result.replace(group.names, with: lines)
		result.addTimeZones(from: l, usedBy: lines)
		changed = true
		if group.isContent, !sameBytes(rv, bv) {
			alternatives.append(.field(group: group.rawValue, lines: rv))
		}
	}
	// 差が更新日時だけなら、送り直さずにサーバーの文書をそのまま使う。
	guard changed else { return MergeResult(text: remote) }
	let stamps: Set<String> = ["DTSTAMP", "LAST-MODIFIED"]
	for name in stamps { result.replace([name], with: l.taskLines([name])) }
	return MergeResult(text: result.text, alternatives: alternatives)
}

private func contentChanged(from base: String, to other: String) -> Bool {
	let b = TaskDocument(base), o = TaskDocument(other)
	guard b.taskCount == 1, o.taskCount == 1 else { return !sameBytes(base, other) }
	return FieldGroup.allCases.contains { $0.isContent && !sameBytes(b.sorted($0), o.sorted($0)) }
}

private extension TaskDocument {
	func sorted(_ group: FieldGroup) -> [String] {
		properties(group.names).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
	}
}
