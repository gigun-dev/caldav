import CalDAVSync
import SwiftUI

/// 1 つのリマインダーの詳細。✓ を押すまで保存しない。仕様は docs/modeling/18。
struct TaskDetailView: View {
	private let original: TaskDetails
	private let originalList: TaskList
	private let lists: [TaskList]
	private let save: (TaskDetails, TaskList) -> Void
	@State private var list: TaskList
	@State private var details: TaskDetails
	@State private var picker: ScheduleFields.Picker?
	@State private var picksPlace = false

	/// `lists` は、移す先に選べるリスト。
	init(row: TaskRow, list: TaskList, lists: [TaskList], save: @escaping (TaskDetails, TaskList) -> Void) {
		(original, originalList, self.lists, self.save) = (row.details, list, lists, save)
		_details = State(initialValue: row.details)
		_list = State(initialValue: list)
	}

	private var hasChanges: Bool { details != original || list.href != originalList.href }

	var body: some View {
		NavigationStack {
			Form {
				Section {
					TextField("タイトル", text: $details.title, axis: .vertical).font(.title)
					TextField("メモ", text: $details.notes, axis: .vertical)
				}
				.listRowSeparator(.hidden)
				ScheduleFields(details: $details, picker: $picker, original: original.rule)
				Section("整理") {
					NavigationLink {
						TaskListPicker(lists: lists, selected: $list)
					} label: {
						LabeledContent { Text(list.name) } label: { IconRow("リスト", "list.bullet.circle.fill", color: list.tint).imageScale(.large) }
					}
				}
				.listSectionSpacing(8)
				Section {
					Picker(selection: $details.priority) {
						ForEach(Priority.allCases, id: \.self) { Text($0.name) }
					} label: { IconRow("優先順位", "exclamationmark") }
				}
				PlaceFields(alert: $details.place, picksPlace: $picksPlace)
			}
			.navigationDestination(isPresented: $picksPlace) { PlacePicker(alert: $details.place) }
			.contentMargins(.top, 8, for: .scrollContent)
			.animation(.default, value: picker)
			.animation(.default, value: details.due?.hasTime)
			.editBar("詳細", hasChanges: hasChanges, canSave: !details.hasBlankTitle) { if hasChanges { save(details, list) } }
		}
		.keepsEdits(hasChanges)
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
