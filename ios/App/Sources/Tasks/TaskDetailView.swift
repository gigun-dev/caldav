import CalDAVSync
import SwiftUI

/// 1 つのリマインダーの詳細。✓ を押すまで保存しない。仕様は docs/modeling/18。
struct TaskDetailView: View {
	private enum Picker { case date, time }

	let listName: String
	let tint: Color
	private let original: TaskDetails
	private let save: (TaskDetails) -> Void
	@State private var details: TaskDetails
	/// 開いている選択欄。同時に開くのは 1 つだけ。
	@State private var picker: Picker?
	@State private var asksToDiscard = false
	@Environment(\.dismiss) private var dismiss

	init(row: TaskRow, list: TaskList, save: @escaping (TaskDetails) -> Void) {
		(original, self.save, listName, tint) = (row.details, save, list.name, list.tint)
		_details = State(initialValue: row.details)
	}

	private var hasChanges: Bool { details != original }

	var body: some View {
		NavigationStack {
			Form {
				Section {
					TextField("タイトル", text: $details.title, axis: .vertical).font(.title)
					TextField("メモ", text: $details.notes, axis: .vertical)
				}
				.listRowSeparator(.hidden)
				schedule.disabled(!details.canEditSchedule).environment(\.calendar, .init(identifier: .gregorian))
				Section("整理") {
					LabeledContent { Text(listName) } label: {
						row("リスト", "list.bullet.circle.fill", color: tint).imageScale(.large)
					}
				}
				.listSectionSpacing(8)
				Section {
					SwiftUI.Picker(selection: $details.priority) {
						ForEach(Priority.allCases, id: \.self) { Text($0.name) }
					} label: { row("優先順位", "exclamationmark") }
				}
			}
			.contentMargins(.top, 8, for: .scrollContent)
			.animation(.default, value: picker)
			.animation(.default, value: details.due?.hasTime)
			.navigationTitle("詳細")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("キャンセル", systemImage: "xmark", role: .cancel) { if hasChanges { asksToDiscard = true } else { dismiss() } }
						.confirmationDialog("この変更を破棄してもよろしいですか?", isPresented: $asksToDiscard, titleVisibility: .visible) {
							Button("変更内容を破棄", role: .destructive) { dismiss() }
						}
				}
				ToolbarItem(placement: .confirmationAction) {
					Button("保存", systemImage: "checkmark") {
						if hasChanges { save(details) }
						dismiss()
					}
					.disabled(details.hasBlankTitle)
				}
			}
		}
		.interactiveDismissDisabled(hasChanges)
	}

	@ViewBuilder private var schedule: some View {
		Section {
			header("日付", "calendar", details.due?.dayText(now: .now), .date, isOn: hasDate)
			if picker == .date, details.due != nil {
				DatePicker("日付", selection: day, displayedComponents: .date).datePickerStyle(.graphical)
			}
			header("時刻", "clock", details.due?.timeText(), .time, isOn: hasTime)
			if picker == .time, details.due?.hasTime == true { TimeWheel(date: day) }
		} header: { Text("日付と時刻") } footer: {
			if !details.canEditSchedule { Text("回ごとに内容を変えた繰り返しなので、日付と時刻はここでは変えられません。") }
		}
		.listSectionSpacing(details.due == nil ? 20 : 8)
		if details.due != nil {
			Section {
				SwiftUI.Picker(selection: repeats) {
					Text("しない").tag(Repeat.never)
					Divider()
					ForEach(RepeatRule.Preset.allCases, id: \.self) { Text(RepeatRule($0).menuName).tag(Repeat.preset($0)) }
					// 自分では作れないが、他のアプリで作った規則は、選び直して戻せるようにする。
					if let rule = original.rule, rule.preset == nil { Divider(); Text("カスタム").tag(Repeat.custom) }
				} label: { row("繰り返し", "repeat") }
				if let rule = details.rule {
					if rule.preset == nil, rule.text != "カスタム" { Text(rule.text).foregroundStyle(.secondary) }
					SwiftUI.Picker(selection: endKind) {
						Text("しない").tag(EndKind.never)
						Text("指定日").tag(EndKind.on)
						if case .count(let count) = rule.end { Text("\(count)回").tag(EndKind.count) }
					} label: { row("繰り返しの終了", "stop.circle") }
					if case .on = rule.end { DatePicker("終了日", selection: endDay, in: (details.due?.date ?? .now)..., displayedComponents: .date) }
				}
			}
		}
	}

	/// ボタンの中の Label は Form の列に揃わないので、アイコンの列を自分で揃える。
	private func row(_ title: LocalizedStringKey, _ image: String, value: String? = nil, color: Color = .secondary) -> some View {
		HStack(spacing: 16) {
			Image(systemName: image).foregroundStyle(color).frame(width: 28).accessibilityHidden(true)
			VStack(alignment: .leading) {
				Text(title)
				if let value { Text(value).font(.caption).foregroundStyle(.tint) }
			}
		}
	}

	/// 値があるときは、タップで選択欄を開閉する。ボタンを Toggle の名札に入れると、VoiceOver が切り替えの名前を読めない。
	private func header(_ title: LocalizedStringKey, _ image: String, _ value: String?, _ kind: Picker, isOn: Binding<Bool>) -> some View {
		HStack {
			Button { picker = picker == kind ? nil : kind } label: {
				row(title, image, value: value).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
			}
			.buttonStyle(.plain)
			.allowsHitTesting(value != nil)
			.accessibilityHidden(value == nil)
			Toggle(title, isOn: isOn).labelsHidden()
		}
	}

	// MARK: 入力欄と値の対応

	private var hasDate: Binding<Bool> {
		Binding { details.due != nil } set: { on in
			details.due = on ? Due(day: .now) : nil
			picker = on ? .date : nil
		}
	}

	private var hasTime: Binding<Bool> {
		Binding { details.due?.hasTime == true } set: { on in
			if on { details.addTime(now: .now) } else { details.removeTime() }
			picker = on ? .time : nil
		}
	}

	private var day: Binding<Date> {
		Binding { details.due?.date ?? .now } set: { details.due?.date = $0 }
	}

	private enum Repeat: Hashable { case never, preset(RepeatRule.Preset), custom }

	private var repeats: Binding<Repeat> {
		Binding { details.rule.map { $0.preset.map(Repeat.preset) ?? .custom } ?? .never } set: { choice in
			switch choice {
			case .never: details.rule = nil
			case .preset(let preset): details.rule = RepeatRule(preset, end: details.rule?.end ?? .never)
			case .custom:
				var rule = original.rule
				if let end = details.rule?.end { rule?.end = end }
				details.rule = rule
			}
		}
	}

	private enum EndKind { case never, on, count }

	private var endKind: Binding<EndKind> {
		Binding {
			switch details.rule?.end { case .on: .on; case .count: .count; default: .never }
		} set: { kind in
			switch kind {
			case .never: details.rule?.end = .never
			case .on: details.rule?.end = .through(details.due?.date ?? .now)
			case .count: break
			}
		}
	}

	private var endDay: Binding<Date> {
		Binding { if case .on(let date) = details.rule?.end { date } else { .now } } set: { details.rule?.end = .through($0) }
	}
}

/// SwiftUI の DatePicker は分の刻みを選べない。
private struct TimeWheel: UIViewRepresentable {
	@Binding var date: Date

	func makeUIView(context: Context) -> UIDatePicker {
		let picker = UIDatePicker()
		picker.datePickerMode = .time
		picker.preferredDatePickerStyle = .wheels
		// 他のアプリで決めた 9:03 のような時刻は、5 分刻みでは表せない。
		picker.minuteInterval = Calendar.current.component(.minute, from: date) % 5 == 0 ? 5 : 1
		picker.addAction(UIAction { action in
			guard let picker = action.sender as? UIDatePicker else { return }
			context.coordinator.date.wrappedValue = picker.date
		}, for: .valueChanged)
		return picker
	}

	func updateUIView(_ picker: UIDatePicker, context: Context) {
		context.coordinator.date = $date
		if picker.date != date { picker.date = date }
	}

	func makeCoordinator() -> Coordinator { Coordinator(date: $date) }

	final class Coordinator {
		var date: Binding<Date>
		init(date: Binding<Date>) { self.date = date }
	}
}

private extension RepeatRule {
	/// 選択肢の名前は、一覧の文と 1 つだけ違う。
	var menuName: String { preset == .biweekly ? "隔週" : text }
}

private extension Priority {
	var name: LocalizedStringKey {
		switch self {
		case .none: "なし"
		case .low: "低"
		case .medium: "中"
		case .high: "高"
		}
	}
}
