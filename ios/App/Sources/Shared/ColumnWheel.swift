import SwiftUI

/// 列を並べて選ぶホイール。SwiftUI の Picker を 2 つ並べると、選択の帯が分かれる。
struct ColumnWheel: UIViewRepresentable {
	struct Column: Equatable {
		var name: String
		var rows: [String]
		var width: CGFloat
	}

	let columns: [Column]
	/// 列ごとの、選んでいる行。
	@Binding var selection: [Int]

	func makeUIView(context: Context) -> UIPickerView {
		let picker = UIPickerView()
		(picker.dataSource, picker.delegate) = (context.coordinator, context.coordinator)
		return picker
	}

	func updateUIView(_ picker: UIPickerView, context: Context) {
		let old = context.coordinator.wheel
		context.coordinator.wheel = self
		if old.columns != columns { picker.reloadAllComponents() }
		for (column, row) in selection.enumerated() where picker.selectedRow(inComponent: column) != row { picker.selectRow(row, inComponent: column, animated: false) }
	}

	func makeCoordinator() -> Coordinator { Coordinator(wheel: self) }

	final class Coordinator: NSObject, UIPickerViewDataSource, UIPickerViewDelegate, UIPickerViewAccessibilityDelegate {
		var wheel: ColumnWheel
		init(wheel: ColumnWheel) { self.wheel = wheel }

		func numberOfComponents(in _: UIPickerView) -> Int { wheel.columns.count }
		func pickerView(_: UIPickerView, numberOfRowsInComponent column: Int) -> Int { wheel.columns[column].rows.count }
		func pickerView(_: UIPickerView, widthForComponent column: Int) -> CGFloat { wheel.columns[column].width }
		func pickerView(_: UIPickerView, titleForRow row: Int, forComponent column: Int) -> String? { wheel.columns[column].rows[row] }
		func pickerView(_: UIPickerView, accessibilityLabelForComponent column: Int) -> String? { wheel.columns[column].name }
		func pickerView(_: UIPickerView, didSelectRow row: Int, inComponent column: Int) { wheel.selection[column] = row }
	}
}
