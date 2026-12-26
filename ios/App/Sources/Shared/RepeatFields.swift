import CalDAVSync
import SwiftUI

/// 繰り返しと、その終わり。
struct RepeatFields: View {
	@Binding var rule: RepeatRule?
	/// 開いたときの規則。選択肢にない規則も、選び直して戻せるようにする。
	let original: RepeatRule?
	let start: Date
	/// 期日の時間帯。終了日は、この時間帯の日付で選ぶ。
	var timeZone = TimeZone.current
	let presets: [RepeatRule.Preset]
	/// リマインダーの詳細か。アイコンを付け、カスタムの規則も編集できる。予定では、元の規則を選び直せるだけ。
	let isReminder: Bool
	/// 「毎日」などと同じ形でも、カスタムを選んだら、その下に編集の行を出す。
	@State private var isCustomChosen = false
	@State private var isEditing = false

	private enum Repeat: Hashable { case never, preset(RepeatRule.Preset), custom }
	private enum EndKind { case never, on, count }

	private var current: Repeat { rule != nil && isCustomChosen ? .custom : choice(rule) }

	private func choice(_ rule: RepeatRule?) -> Repeat {
		guard let rule else { return .never }
		return rule.preset.flatMap { presets.contains($0) ? .preset($0) : nil } ?? .custom
	}

	var body: some View {
		Picker(selection: repeats) {
			Text("しない").tag(Repeat.never)
			Divider()
			ForEach(presets, id: \.self) { Text(RepeatRule($0).menuName).tag(Repeat.preset($0)) }
			if isReminder || choice(original) == .custom { Divider(); Text("カスタム").tag(Repeat.custom) }
		} label: { label("繰り返し", "repeat") }
		if let rule {
			if current == .custom {
				if isReminder {
					Button {
						// 編集の途中で「毎週」などと同じ形になっても、この行と、開いているシートを残す。
						isCustomChosen = true
						isEditing = true
					} label: {
						HStack {
							Text(rule.text)
							Spacer()
							Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
						}
						.foregroundStyle(.secondary).contentShape(.rect)
					}
					.buttonStyle(.plain)
					.accessibilityHint("カスタムの繰り返しを編集")
					.sheet(isPresented: $isEditing) { RepeatEditor(rule: $rule, start: .init(start, timeZone: timeZone)) }
				} else if rule.text != "カスタム" { Text(rule.text).foregroundStyle(.secondary) }
			}
			Picker(selection: endKind) {
				Text("しない").tag(EndKind.never)
				Text("指定日").tag(EndKind.on)
				if case .count(let count) = rule.end { Text("\(count)回").tag(EndKind.count) }
			} label: { label("繰り返しの終了", "stop.circle") }
			if case .on = rule.end { DatePicker("終了日", selection: endDay, in: start..., displayedComponents: .date).environment(\.timeZone, timeZone) }
		}
	}

	@ViewBuilder private func label(_ title: LocalizedStringKey, _ image: String) -> some View {
		if isReminder { IconRow(title, image) } else { Text(title) }
	}

	private var repeats: Binding<Repeat> {
		Binding { current } set: { new in
			isCustomChosen = new == .custom
			switch new {
			case .never: rule = nil
			case .preset(let preset): rule = RepeatRule(preset, end: rule?.end ?? .never)
			case .custom:
				// 元の規則がカスタムならそれへ戻し、そうでなければ今の選択から始める。
				var custom = choice(original) == .custom ? original : rule ?? RepeatRule(.daily)
				if let end = rule?.end { custom?.end = end }
				rule = custom
			}
		}
	}

	private var endKind: Binding<EndKind> {
		Binding {
			switch rule?.end { case .on: .on; case .count: .count; default: .never }
		} set: { kind in
			switch kind {
			case .never: rule?.end = .never
			case .on: rule?.end = .through(start, device: timeZone)
			case .count: break
			}
		}
	}

	private var endDay: Binding<Date> {
		Binding { if case .on(let date) = rule?.end { date } else { .now } } set: { rule?.end = .through($0, device: timeZone) }
	}
}

private extension RepeatRule {
	/// 選択肢の名前は、一覧の文と 1 つだけ違う。
	var menuName: String { preset == .biweekly ? "隔週" : text }
}
