import CalDAVSync
import SwiftUI

/// 「第 1」と「金曜日」を並べて選ぶホイール。SwiftUI の Picker を 2 つ並べると、選択の帯が分かれる。
struct OrdinalWheel: UIViewRepresentable {
	@Binding var ordinal: RepeatPattern.Ordinal

	func makeUIView(context: Context) -> UIPickerView {
		let picker = UIPickerView()
		(picker.dataSource, picker.delegate) = (context.coordinator, context.coordinator)
		return picker
	}

	func updateUIView(_ picker: UIPickerView, context: Context) {
		context.coordinator.ordinal = $ordinal
		for (column, row) in [Self.positions.firstIndex(of: ordinal.position), Self.kinds.firstIndex(of: ordinal.kind)].enumerated() {
			if let row, picker.selectedRow(inComponent: column) != row { picker.selectRow(row, inComponent: column, animated: false) }
		}
	}

	func makeCoordinator() -> Coordinator { Coordinator(ordinal: $ordinal) }

	fileprivate static let positions = RepeatPattern.Ordinal.positions, kinds = RepeatPattern.DayKind.allCases

	final class Coordinator: NSObject, UIPickerViewDataSource, UIPickerViewDelegate, UIPickerViewAccessibilityDelegate {
		var ordinal: Binding<RepeatPattern.Ordinal>
		init(ordinal: Binding<RepeatPattern.Ordinal>) { self.ordinal = ordinal }

		func numberOfComponents(in _: UIPickerView) -> Int { 2 }
		func pickerView(_: UIPickerView, numberOfRowsInComponent column: Int) -> Int { column == 0 ? OrdinalWheel.positions.count : OrdinalWheel.kinds.count }
		func pickerView(_: UIPickerView, widthForComponent column: Int) -> CGFloat { column == 0 ? 80 : 110 }
		func pickerView(_: UIPickerView, titleForRow row: Int, forComponent column: Int) -> String? { column == 0 ? RepeatPattern.Ordinal.name(OrdinalWheel.positions[row]) : OrdinalWheel.kinds[row].name }
		func pickerView(_: UIPickerView, accessibilityLabelForComponent column: Int) -> String? { column == 0 ? "序数" : "曜日" }
		func pickerView(_: UIPickerView, didSelectRow row: Int, inComponent column: Int) {
			if column == 0 { ordinal.wrappedValue.position = OrdinalWheel.positions[row] } else { ordinal.wrappedValue.kind = OrdinalWheel.kinds[row] }
		}
	}
}
