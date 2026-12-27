import SwiftUI
import WidgetKit

@main
struct Widgets: WidgetBundle {
	var body: some Widget {
		UpNextWidget()
		DateWidget()
		MonthWidget()
		EventListWidget()
		ListWidget()
		NextEventWidget()
		DueTodayWidget()
		NewReminderControl()
	}
}
