import CalDAVSync
import SwiftUI

/// 期日の時間帯を選ぶ。純正と同じく、探すまでは今の時間帯だけを出す。
struct TimeZonePicker: View {
	let selected: TimeZone
	let date: Date
	let choose: (TimeZone) -> Void
	@State private var choices: [TimeZoneChoice] = []
	@State private var query = ""
	@State private var isSearching = true
	@Environment(\.dismiss) private var dismiss

	private var found: [TimeZoneChoice] {
		let query = query.trimmingCharacters(in: .whitespaces)
		if !query.isEmpty { return choices.filter { $0.matches(query) } }
		return (selected.identifier == TimeZone.current.identifier ? [selected] : [selected, .current]).map { TimeZoneChoice($0, at: date) }
	}

	var body: some View {
		List(found) { choice in
			Button {
				choose(choice.zone)
				dismiss()
			} label: {
				VStack(alignment: .leading, spacing: 2) {
					Text(choice.city)
					Text(choice.detail).font(.subheadline).foregroundStyle(.secondary)
				}
				.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
			}
			.buttonStyle(.plain)
			.accessibilityAddTraits(choice.zone == selected ? .isSelected : [])
		}
		.listStyle(.plain)
		.searchable(text: $query, isPresented: $isSearching, prompt: "都市")
		.overlay { if found.isEmpty, !choices.isEmpty { ContentUnavailableView.search(text: query) } }
		.navigationTitle("時間帯")
		.navigationBarTitleDisplayMode(.inline)
		.task { choices = TimeZoneChoice.all(at: date) }
	}
}

/// 移す先のリストを選ぶ。
struct TaskListPicker: View {
	let lists: [TaskList]
	@Binding var selected: TaskList
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		List(lists) { list in
			Button {
				selected = list
				dismiss()
			} label: {
				HStack {
					TaskListLabel(list: list)
					Spacer()
					if list.href == selected.href { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint).accessibilityHidden(true) }
				}
				.contentShape(.rect)
			}
			.buttonStyle(.plain)
			.accessibilityAddTraits(list.href == selected.href ? .isSelected : [])
		}
		.navigationTitle("リスト")
		.navigationBarTitleDisplayMode(.inline)
	}
}
