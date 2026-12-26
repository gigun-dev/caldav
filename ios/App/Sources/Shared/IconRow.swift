import SwiftUI

/// 入力欄の名札。ボタンの中の Label は Form の列に揃わないので、アイコンの列を自分で揃える。
struct IconRow: View {
	let title: LocalizedStringKey
	let image: String
	let value: String?
	let color: Color

	init(_ title: LocalizedStringKey, _ image: String, value: String? = nil, color: Color = .secondary) {
		(self.title, self.image, self.value, self.color) = (title, image, value, color)
	}

	var body: some View {
		HStack(spacing: 16) {
			Image(systemName: image).foregroundStyle(color).frame(width: 28).accessibilityHidden(true)
			VStack(alignment: .leading) {
				Text(title)
				if let value { Text(value).font(.caption).foregroundStyle(.tint) }
			}
		}
	}
}
