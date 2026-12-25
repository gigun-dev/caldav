import Foundation

/// 手動の並び順。純正と同じリストを共有しても互いの並びを崩さないよう、同じ規則にする(docs/modeling/16 の 4 節)。
enum ManualOrder {
	struct Entry {
		/// `X-APPLE-SORT-ORDER`。
		var explicit: Int?
		/// 作成日時を 2001-01-01 UTC からの秒数にしたもの。
		var implied: Int?
		var value: Int? { explicit ?? implied }
	}

	/// 望む順に並べた項目を受け取り、新しく値を付ける項目だけを位置と値で返す。
	static func renumber(_ entries: [Entry]) -> [Int: Int] {
		let head = untouchedStart(entries)
		// 触らない項目がなければ、後から値なしで足される項目が必ず下に来るように、作成日時の最大で抑える。
		let limit = head < entries.count ? entries[head].implied! - 1 : (entries.compactMap(\.implied).max() ?? .max - 2) + 1
		var values: [Int] = []
		for i in 0 ..< head {
			let previous = values.last
			let next = i + 1 < head ? entries[i + 1].value ?? .max : limit + 1
			if let value = entries[i].value, value > previous ?? .min, value < next {
				values.append(value)
			} else {
				values.append((previous ?? 0) + 1)
			}
		}
		if let last = values.last, last > limit { values = Array(1 ... head) }
		return Dictionary(uniqueKeysWithValues: values.enumerated().filter { entries[$0.offset].value != $0.element }.map { ($0.offset, $0.element) })
	}

	/// 末尾から見て、明示の値がなく、みなしの値が昇順に並んでいる部分の始まり。
	private static func untouchedStart(_ entries: [Entry]) -> Int {
		var start = entries.count, next = Int.max
		while start > 0, entries[start - 1].explicit == nil, let value = entries[start - 1].implied, value < next {
			next = value
			start -= 1
		}
		return start
	}
}

extension TaskDocument {
	var sortEntry: ManualOrder.Entry {
		ManualOrder.Entry(explicit: sortOrder, implied: created.map { Int($0.timeIntervalSinceReferenceDate) })
	}

	/// 値が同じ、または値も作成日時もない項目は、純正では並びが定まらない。UID で比べて、いつも同じ順にする。
	var sortKey: (Int, String) { (sortEntry.value ?? .max, uid) }

	var created: Date? {
		guard let digits = value("CREATED"), digits.count == 16, digits.hasSuffix("Z") else { return nil }
		let numbers = digits.dropLast().split(separator: "T").joined()
		guard numbers.count == 14, let packed = Int(numbers) else { return nil }
		func field(_ divisor: Int, _ modulus: Int) -> Int { packed / divisor % modulus }
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = .gmt
		return calendar.date(from: DateComponents(
			year: packed / 10_000_000_000, month: field(100_000_000, 100), day: field(1_000_000, 100),
			hour: field(10000, 100), minute: field(100, 100), second: field(1, 100)
		))
	}
}
