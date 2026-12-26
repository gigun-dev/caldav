import SwiftUI

/// SwiftUI の DatePicker は分の刻みを選べない。
struct TimeWheel: UIViewRepresentable {
	@Binding var date: Date
	var timeZone = TimeZone.current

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
		if picker.timeZone != timeZone { picker.timeZone = timeZone }
		context.coordinator.date = $date
		if picker.date != date { picker.date = date }
	}

	func makeCoordinator() -> Coordinator { Coordinator(date: $date) }

	final class Coordinator {
		var date: Binding<Date>
		init(date: Binding<Date>) { self.date = date }
	}
}
