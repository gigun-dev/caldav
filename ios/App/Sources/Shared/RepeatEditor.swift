import CalDAVSync
import SwiftUI

/// 繰り返しの「カスタム」。純正と同じ項目と並びにする(docs/modeling/18 の 3 節)。
/// 純正と同じく「やめる」はない。選んだものはすぐ詳細画面に写り、捨てるときは詳細画面の ✕ で捨てる。
struct RepeatEditor: View {
	@Binding var rule: RepeatRule?
	let start: RepeatPattern.Start
	@State private var pattern: RepeatPattern
	@State private var interval: String
	@State private var selection: TextSelection?
	@FocusState private var isTypingInterval: Bool
	@Environment(\.dismiss) private var dismiss

	init(rule: Binding<RepeatRule?>, start: RepeatPattern.Start) {
		(_rule, self.start) = (rule, start)
		// 表せない規則は「毎日」から選び直す。何か選ぶまでは、元の規則に触らない。
		let pattern = rule.wrappedValue.flatMap(RepeatPattern.init) ?? RepeatPattern()
		_pattern = State(initialValue: pattern)
		_interval = State(initialValue: "\(pattern.interval)")
	}

	private var isPossible: Bool { pattern.rule(from: start, end: .never) != nil }

	private var summary: String {
		guard let text = rule?.text, text != "カスタム" else { return "" }
		return text + (["毎日", "毎週", "毎月", "毎年"].contains(text) ? "ある予定です。" : "にある予定です。")
	}

	var body: some View {
		NavigationStack {
			Form {
				Section {
					Picker("繰り返しの単位", selection: $pattern.unit) { ForEach(RepeatPattern.Unit.allCases, id: \.self) { Text($0.name) } }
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
				} footer: {
					Text(isPossible ? summary : "複数の月の平日・週末・日を数年ごとに繰り返すことはできません。月を 1 つにするか、間隔を 1 にしてください。")
				}
				details
			}
			.navigationTitle("カスタム")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了", systemImage: "checkmark") { dismiss() }.disabled(!isPossible) } }
		}
		.interactiveDismissDisabled(!isPossible)
		.onChange(of: pattern) { if let new = pattern.rule(from: start, end: rule?.end ?? .never) { rule = new } }
		.onChange(of: interval) {
			// 計算できる間隔は 1000(毎年は 100)まで。純正も 3 桁まで。
			// 貼り付けた全角の数字も受け取る。
			let digits = String(interval.compactMap(\.wholeNumberValue).map(String.init).joined().prefix(3))
			if digits != interval { interval = digits }
			pattern.interval = clamped(Int(digits) ?? 1)
		}
		.onChange(of: pattern.unit) { pattern.interval = clamped(pattern.interval); showInterval() }
		// 打ち直せるよう、選んでおく。打ち終えたら、実際に使う値を見せる。
		.onChange(of: isTypingInterval) { if isTypingInterval { selection = .init(range: interval.startIndex ..< interval.endIndex) } else { showInterval() } }
	}

	private func clamped(_ value: Int) -> Int { min(max(value, 1), pattern.unit == .yearly ? 100 : 999) }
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
				check("日付で指定", pattern.ordinal == nil) { pattern.ordinal = nil }
				check("週と曜日...", pattern.ordinal != nil) { if pattern.ordinal == nil { pattern.ordinal = firstWeekday } }
				if pattern.ordinal != nil { wheels } else {
					grid(1 ... 31, columns: 7, selected: pattern.monthDays(from: start)) { "\($0)" } name: { "\($0)日" } toggle: { pattern.toggle(monthDay: $0, from: start) }
				}
			}
		case .yearly:
			Section {
				grid(1 ... 12, columns: 4, selected: pattern.months(from: start)) { "\($0)月" } name: { "\($0)月" } toggle: { pattern.toggle(month: $0, from: start) }
			}
			Section {
				Toggle("曜日", isOn: Binding { pattern.ordinal != nil } set: { pattern.ordinal = $0 ? firstWeekday : nil })
				if pattern.ordinal != nil { wheels }
			}
		}
	}

	private var firstWeekday: RepeatPattern.Ordinal { .init(1, .init(rawValue: start.weekday) ?? .sunday) }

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
		OrdinalWheel(ordinal: Binding { pattern.ordinal ?? firstWeekday } set: { pattern.ordinal = $0 }).frame(maxWidth: .infinity)
	}

	private func grid(
		_ values: ClosedRange<Int>, columns: Int, selected: Set<Int>, _ text: @escaping (Int) -> String, name: @escaping (Int) -> String, toggle: @escaping (Int) -> Void
	) -> some View {
		LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: columns), spacing: 0) {
			ForEach(values, id: \.self) { value in
				let isOn = selected.contains(value)
				Button { toggle(value) } label: {
					Text(text(value)).foregroundStyle(isOn ? Color.white : .primary).frame(maxWidth: .infinity, minHeight: 44)
						.background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear)).border(Color(.separator).opacity(0.3), width: 0.5).contentShape(.rect)
				}
				.buttonStyle(.plain)
				.accessibilityLabel(name(value))
				.accessibilityAddTraits(isOn ? .isSelected : [])
			}
		}
		.listRowInsets(EdgeInsets())
	}
}

private extension RepeatPattern.Unit {
	var name: LocalizedStringKey { switch self { case .daily: "毎日"; case .weekly: "毎週"; case .monthly: "毎月"; case .yearly: "毎年" } }
}
