import CalDAVSync
import SwiftUI

extension EventOccurrence {
	var displayTitle: String { title.isEmpty ? "名称未設定" : title }
}

extension Color {
	/// 薄い色の上でも読める濃さにする。
	func readable(_ amount: Double) -> Color { mix(with: .primary, by: amount) }
}
