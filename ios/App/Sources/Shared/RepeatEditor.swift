import CalDAVSync
import SwiftUI

/// 繰り返しの「カスタム」。リマインダーと予定で、純正の画面が違う(docs/modeling/18 の 3 節、20 の 4 節)。
/// リマインダーに「やめる」はなく、選んだものはすぐ詳細画面に写る。予定は ✓ で決め、✕ で捨てる。
struct RepeatEditor: View {
	let start: RepeatPattern.Start
	let isReminder: Bool
	let save: (RepeatRule) -> Void
	@State private var rule: RepeatRule
	@State private var pattern: RepeatPattern
	@State private var interval: String
	@State private var selection: TextSelection?
	/// 予定の「毎」の下に、間隔のホイールを開いているか。
	@State private var picksInterval = false
	@FocusState private var isTypingInterval: Bool
	@Environment(\.dismiss) private var dismiss

	init(rule: RepeatRule, start: RepeatPattern.Start, isReminder: Bool, save: @escaping (RepeatRule) -> Void) {
		(self.start, self.isReminder, self.save) = (start, isReminder, save)
		// 表せない規則は「毎日」から選び直す。何か選ぶまでは、元の規則に触らない。
		let pattern = RepeatPattern(rule) ?? RepeatPattern()
		_rule = State(initialValue: rule)
		_pattern = State(initialValue: pattern)
		_interval = State(initialValue: "\(pattern.interval)")
	}

	private var isPossible: Bool { pattern.rule(from: start, end: .never) != nil }

	private var summary: String {
		let text = rule.text
		if text == "カスタム" { return "" }
		if !isReminder { return "繰り返し: " + text }
		return text + (["毎日", "毎週", "毎月", "毎年"].contains(text) ? "ある予定です。" : "にある予定です。")
	}

	var body: some View {
		NavigationStack {
			Form {
				Section {
					Picker(isReminder ? "繰り返しの単位" : "頻度", selection: unit) { ForEach(RepeatPattern.Unit.allCases, id: \.self) { Text($0.name) } }
					if isReminder { intervalField } else { intervalWheel }
				} footer: {
					Text(isPossible ? summary : "複数の月の平日・週末・日を数年ごとに繰り返すことはできません。月を 1 つにするか、間隔を 1 にしてください。")
				}
				details
			}
			.navigationTitle("カスタム")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				if !isReminder { ToolbarItem(placement: .cancellationAction) { Button("キャンセル", systemImage: "xmark") { dismiss() } } }
				ToolbarItem(placement: .confirmationAction) {
					Button("完了", systemImage: "checkmark") {
						if !isReminder { save(rule) }
						dismiss()
					}
					.disabled(!isPossible)
				}
			}
		}
		.interactiveDismissDisabled(isReminder && !isPossible)
		.onChange(of: pattern) {
			guard let new = pattern.rule(from: start, end: rule.end) else { return }
			rule = new
			if isReminder { save(new) }
		}
		.onChange(of: interval) {
			// 計算できる間隔は 1000(毎年は 100)まで。純正も 3 桁まで。
			// 貼り付けた全角の数字も受け取る。
			let digits = String(interval.compactMap(\.wholeNumberValue).map(String.init).joined().prefix(3))
			if digits != interval { interval = digits }
			pattern.interval = clamped(Int(digits) ?? 1)
		}
		// 打ち直せるよう、選んでおく。打ち終えたら、実際に使う値を見せる。
		.onChange(of: isTypingInterval) { if isTypingInterval { selection = .init(range: interval.startIndex ..< interval.endIndex) } else { showInterval() } }
	}

	/// 間隔の上限は単位で違う。後から直すと、その間だけ、ホイールにない値や計算できない規則になる。
	private var unit: Binding<RepeatPattern.Unit> {
		Binding { pattern.unit } set: {
			var new = pattern
			new.unit = $0
			new.interval = Self.clamped(new.interval, for: $0)
			pattern = new
			showInterval()
		}
	}

	private var intervalField: some View {
		HStack {
			Text("繰り返しの間隔").accessibilityHidden(true)
			Spacer()
			// 入力欄は行の幅まで広がるので、打った数字の幅に合わせる。
			Text(interval.isEmpty ? "0" : interval).hidden().padding(.horizontal, 2)
				.overlay {
					TextField("", text: $interval, selection: $selection)
						.keyboardType(.numberPad).multilineTextAlignment(.center).focused($isTypingInterval).accessibilityLabel("繰り返しの間隔")
				}
				.padding(.horizontal, 6).padding(.vertical, 2)
				.background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 5))
		}
		// 数字だけでは小さくて押しにくいので、行のどこを押しても打てる。
		.contentShape(.rect)
		.onTapGesture { isTypingInterval = true }
	}

	@ViewBuilder private var intervalWheel: some View {
		Button { withAnimation { picksInterval.toggle() } } label: {
			LabeledContent { Text("\(pattern.interval)\(pattern.unit.counter)").foregroundStyle(picksInterval ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)) } label: {
				Text("毎").foregroundStyle(Color.primary)
			}
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.accessibilityHint(picksInterval ? "間隔の選択欄を閉じる" : "間隔の選択欄を開く")
		if picksInterval {
			ColumnWheel(
				columns: [
					.init(name: "間隔", rows: (1 ... clamped(.max)).map(String.init), width: 150),
					.init(name: "単位", rows: [pattern.unit.counter], width: 150),
				],
				selection: Binding { [clamped(pattern.interval) - 1, 0] } set: { pattern.interval = $0[0] + 1 }
			)
			.frame(maxWidth: .infinity)
		}
	}

	private func clamped(_ value: Int) -> Int { Self.clamped(value, for: pattern.unit) }
	private static func clamped(_ value: Int, for unit: RepeatPattern.Unit) -> Int { min(max(value, 1), unit == .yearly ? 100 : 999) }
	private func showInterval() { interval = "\(pattern.interval)" }

	@ViewBuilder private var details: some View {
		switch pattern.unit {
		case .daily: EmptyView()
		case .weekly:
			Section {
				ForEach(0 ..< 7, id: \.self) { day in
					check(RepeatPattern.weekdayNames[day], pattern.weekdays(from: start).contains(day)) { pattern.toggle(weekday: day, from: start) }
				}
			}
		case .monthly:
			Section {
				if isReminder {
					check("日付で指定", pattern.ordinal == nil) { pattern.ordinal = nil }
					check("週と曜日...", pattern.ordinal != nil) { if pattern.ordinal == nil { pattern.ordinal = firstOrdinal } }
				} else {
					Picker("指定の方法", selection: hasOrdinal) {
						Text("毎").tag(false)
						Text("週と曜日…").tag(true)
					}
					.pickerStyle(.segmented).listRowSeparator(.hidden)
				}
				if pattern.ordinal != nil { wheels } else {
					grid(1 ... 31, columns: 7, selected: pattern.monthDays(from: start)) { "\($0)" } name: { "\($0)日" } toggle: { pattern.toggle(monthDay: $0, from: start) }
				}
			}
		case .yearly:
			Section {
				grid(1 ... 12, columns: 4, selected: pattern.months(from: start)) { "\($0)月" } name: { "\($0)月" } toggle: { pattern.toggle(month: $0, from: start) }
				if !isReminder { weekdayOfYear }
			}
			if isReminder { Section { weekdayOfYear } }
		}
	}

	@ViewBuilder private var weekdayOfYear: some View {
		Toggle("曜日", isOn: hasOrdinal)
		if pattern.ordinal != nil { wheels }
	}

	private var hasOrdinal: Binding<Bool> { Binding { pattern.ordinal != nil } set: { pattern.ordinal = $0 ? firstOrdinal : nil } }

	/// 純正の最初の値。リマインダーは期日の曜日、予定は「第 1 日」。
	private var firstOrdinal: RepeatPattern.Ordinal { .init(1, isReminder ? .init(rawValue: start.weekday) ?? .sunday : .day) }

	private func check(_ title: String, _ isOn: Bool, _ action: @escaping () -> Void) -> some View {
		Button(action: action) {
			HStack {
				Text(title).foregroundStyle(Color.primary)
				Spacer()
				if isOn { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint).accessibilityHidden(true) }
			}
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.accessibilityAddTraits(isOn ? .isSelected : [])
	}

	private var wheels: some View {
		let positions = RepeatPattern.Ordinal.positions, kinds = RepeatPattern.DayKind.allCases
		return ColumnWheel(
			columns: [.init(name: "序数", rows: positions.map(RepeatPattern.Ordinal.name), width: 80), .init(name: "曜日", rows: kinds.map(\.name), width: 110)],
			selection: Binding {
				let ordinal = pattern.ordinal ?? firstOrdinal
				return [positions.firstIndex(of: ordinal.position) ?? 0, kinds.firstIndex(of: ordinal.kind) ?? 0]
			} set: { pattern.ordinal = .init(positions[$0[0]], kinds[$0[1]]) }
		)
		.frame(maxWidth: .infinity)
	}

	private func grid(
		_ values: ClosedRange<Int>, columns: Int, selected: Set<Int>, _ text: @escaping (Int) -> String, name: @escaping (Int) -> String, toggle: @escaping (Int) -> Void
	) -> some View {
		LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: columns), spacing: 0) {
			ForEach(values, id: \.self) { value in
				let isOn = selected.contains(value)
				Button { toggle(value) } label: {
					Text(text(value)).foregroundStyle(isOn ? Color.white : .primary).frame(maxWidth: .infinity, minHeight: 44)
						.background { if isOn { if isReminder { Rectangle().fill(.tint) } else { Capsule().fill(.tint).frame(maxWidth: columns == 7 ? 40 : 76, maxHeight: 40) } } }
						.border(Color(.separator).opacity(isReminder ? 0.3 : 0), width: 0.5).contentShape(.rect)
				}
				.buttonStyle(.plain)
				.accessibilityLabel(name(value))
				.accessibilityAddTraits(isOn ? .isSelected : [])
			}
		}
		.listRowInsets(isReminder ? EdgeInsets() : EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
	}
}

private extension RepeatPattern.Unit {
	var name: LocalizedStringKey { switch self { case .daily: "毎日"; case .weekly: "毎週"; case .monthly: "毎月"; case .yearly: "毎年" } }
	var counter: String { switch self { case .daily: "日"; case .weekly: "週間"; case .monthly: "か月"; case .yearly: "年" } }
}
