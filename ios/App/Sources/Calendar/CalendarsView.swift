import CalDAVSync
import SwiftUI

/// 画面に出すカレンダーを選ぶ。
struct CalendarsView: View {
	let calendars: [TaskList]
	let hidden: Set<String>
	let setHidden: (Set<String>) -> Void
	let setNotifications: () -> Void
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
			.toolbar {
				ToolbarItem(placement: .cancellationAction) { Button("通知", systemImage: "bell", action: setNotifications) }
				ToolbarItem(placement: .confirmationAction) { Button("完了", systemImage: "checkmark") { dismiss() } }
			}
		}
	}
}
