import CalDAVSync
import SwiftUI

/// 1 つのリマインダーの詳細。✓ を押すまで保存しない。仕様は docs/modeling/18。
struct TaskDetailView: View {
	private enum Picker { case date, time }

	private let original: TaskDetails
	private let originalList: TaskList
	private let lists: [TaskList]
	private let save: (TaskDetails, TaskList) -> Void
	@State private var list: TaskList
	@State private var details: TaskDetails
	/// 開いている選択欄。同時に開くのは 1 つだけ。
	@State private var picker: Picker?
	@State private var asksToDiscard = false
	@State private var picksPlace = false
	@Environment(\.dismiss) private var dismiss

	/// `lists` は、移す先に選べるリスト。
	init(row: TaskRow, list: TaskList, lists: [TaskList], save: @escaping (TaskDetails, TaskList) -> Void) {
		(original, originalList, self.lists, self.save) = (row.details, list, lists, save)
		_details = State(initialValue: row.details)
		_list = State(initialValue: list)
	}

	private var hasChanges: Bool { details != original || list.href != originalList.href }
	/// 期日を決めた時間帯。日付と時刻は、この時間帯で見せる。
	private var timeZone: TimeZone { details.due?.timeZone ?? .current }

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
					NavigationLink {
						TaskListPicker(lists: lists, selected: $list)
					} label: {
						LabeledContent { Text(list.name) } label: { IconRow("リスト", "list.bullet.circle.fill", color: list.tint).imageScale(.large) }
					}
				}
				.listSectionSpacing(8)
				Section {
					SwiftUI.Picker(selection: $details.priority) {
						ForEach(Priority.allCases, id: \.self) { Text($0.name) }
					} label: { IconRow("優先順位", "exclamationmark") }
				}
				PlaceFields(alert: $details.place, picksPlace: $picksPlace)
			}
			.navigationDestination(isPresented: $picksPlace) { PlacePicker(alert: $details.place) }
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
						if hasChanges { save(details, list) }
						dismiss()
					}
					.disabled(details.hasBlankTitle)
				}
			}
		}
		.keepsEdits(hasChanges)
	}

	@ViewBuilder private var schedule: some View {
		Section {
			header("日付", "calendar", details.due?.ownDayText(now: .now), .date, isOn: hasDate)
			if picker == .date, details.due != nil {
				DatePicker("日付", selection: day, displayedComponents: .date).datePickerStyle(.graphical).environment(\.timeZone, timeZone)
			}
			header("時刻", "clock", details.due?.ownTimeText(), .time, isOn: hasTime)
			if picker == .time, let due = details.due, due.hasTime {
				TimeWheel(date: day, timeZone: timeZone)
				NavigationLink {
					TimeZonePicker(selected: timeZone, date: due.date) { details.setTimeZone($0) }
				} label: {
					LabeledContent { Text(TimeZoneChoice(timeZone, at: due.date).city) } label: { IconRow("時間帯", "globe") }
				}
			}
		} header: { Text("日付と時刻") } footer: {
			if !details.canEditSchedule { Text("回ごとに内容を変えた繰り返しなので、日付と時刻はここでは変えられません。") }
		}
		.listSectionSpacing(details.due == nil ? 20 : 8)
		if details.due != nil {
			Section {
				RepeatFields(rule: $details.rule, original: original.rule, start: details.due?.date ?? .now, timeZone: timeZone,
					presets: RepeatRule.Preset.allCases, isReminder: true)
			}
		}
	}

	/// 値があるときは、タップで選択欄を開閉する。ボタンを Toggle の名札に入れると、VoiceOver が切り替えの名前を読めない。
	private func header(_ title: LocalizedStringKey, _ image: String, _ value: String?, _ kind: Picker, isOn: Binding<Bool>) -> some View {
		HStack {
			Button { picker = picker == kind ? nil : kind } label: {
				IconRow(title, image, value: value).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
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
