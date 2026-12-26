import CalDAVSync
import SwiftUI

/// 繰り返しと、その終わり。
struct RepeatFields: View {
	@Binding var rule: RepeatRule?
	/// 開いたときの規則。選択肢にない規則も、選び直して戻せるようにする。
	let original: RepeatRule?
	let start: Date
	let presets: [RepeatRule.Preset]
	let showsIcons: Bool

	private enum Repeat: Hashable { case never, preset(RepeatRule.Preset), custom }
	private enum EndKind { case never, on, count }

	private func choice(_ rule: RepeatRule?) -> Repeat {
		guard let rule else { return .never }
		return rule.preset.flatMap { presets.contains($0) ? .preset($0) : nil } ?? .custom
	}

	var body: some View {
		Picker(selection: repeats) {
			Text("しない").tag(Repeat.never)
			Divider()
			ForEach(presets, id: \.self) { Text(RepeatRule($0).menuName).tag(Repeat.preset($0)) }
			if choice(original) == .custom { Divider(); Text("カスタム").tag(Repeat.custom) }
		} label: { label("繰り返し", "repeat") }
		if let rule {
			if choice(rule) == .custom, rule.text != "カスタム" { Text(rule.text).foregroundStyle(.secondary) }
			Picker(selection: endKind) {
				Text("しない").tag(EndKind.never)
				Text("指定日").tag(EndKind.on)
				if case .count(let count) = rule.end { Text("\(count)回").tag(EndKind.count) }
			} label: { label("繰り返しの終了", "stop.circle") }
			if case .on = rule.end { DatePicker("終了日", selection: endDay, in: start..., displayedComponents: .date) }
		}
	}

	@ViewBuilder private func label(_ title: LocalizedStringKey, _ image: String) -> some View {
		if showsIcons { IconRow(title, image) } else { Text(title) }
	}

	private var repeats: Binding<Repeat> {
		Binding { choice(rule) } set: { new in
			switch new {
			case .never: rule = nil
			case .preset(let preset): rule = RepeatRule(preset, end: rule?.end ?? .never)
			case .custom:
				var custom = original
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
			case .on: rule?.end = .through(start)
			case .count: break
			}
		}
	}

	private var endDay: Binding<Date> {
		Binding { if case .on(let date) = rule?.end { date } else { .now } } set: { rule?.end = .through($0) }
	}
}

private extension RepeatRule {
	/// 選択肢の名前は、一覧の文と 1 つだけ違う。
	var menuName: String { preset == .biweekly ? "隔週" : text }
}
