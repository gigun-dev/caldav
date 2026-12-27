import SwiftUI
import WidgetKit

struct NewReminderControl: ControlWidget {
	var body: some ControlWidgetConfiguration {
		StaticControlConfiguration(kind: "newReminder") {
			ControlWidgetButton(action: CreateReminder()) { Label("新規リマインダー", systemImage: "list.bullet") }
		}
		.displayName("新規リマインダー")
		.description("リマインダーを素早く作成するためのコントロール。")
	}
}
