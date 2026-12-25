import CalDAVSync
import SwiftUI

/// 画面に出すカレンダーを選ぶ。
struct CalendarsView: View {
	let calendars: [TaskList]
	let hidden: Set<String>
	let setHidden: (Set<String>) -> Void
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		NavigationStack {
			List(calendars) { calendar in
				let isShown = !hidden.contains(calendar.href)
				Button { setHidden(isShown ? hidden.union([calendar.href]) : hidden.subtracting([calendar.href])) } label: {
					Label { Text(calendar.name).foregroundStyle(.primary) } icon: {
						Image(systemName: isShown ? "checkmark.circle.fill" : "circle").foregroundStyle(calendar.tint)
					}
				}
				.accessibilityAddTraits(isShown ? .isSelected : [])
			}
			.overlay { if calendars.isEmpty { Text("カレンダーなし").foregroundStyle(.secondary) } }
			.navigationTitle("カレンダー")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了", systemImage: "checkmark") { dismiss() } } }
		}
	}
}

/// 計算できない繰り返しを知らせる。黙って最初の回だけを出すと、残りの回がないように見える。
struct IncompleteEventsView: View {
	let events: [Agenda.Incomplete]
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		NavigationStack {
			List {
				Section { ForEach(events) { Text($0.title.isEmpty ? "名称未設定" : $0.title) } } footer: {
					Text("この繰り返し方にはまだ対応していないので、最初の回と、個別に変えた回だけを表示しています。")
				}
			}
			.navigationTitle("繰り返しを表示できない予定")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了", systemImage: "checkmark") { dismiss() } } }
		}
	}
}
