import SwiftUI

extension Color {
	/// 透明度は使わない。薄い色のリストで、題名と丸が読めなくなる。
	init(listColor: String?) {
		guard let listColor, listColor.hasPrefix("#"), case let digits = listColor.dropFirst().prefix(6), digits.count == 6, let value = Int(digits, radix: 16) else { self = .blue; return }
		self.init(red: Double(value >> 16) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
	}
}
