import CalDAVSync
import SwiftUI

extension TaskList {
	/// 透明度は使わない。薄い色のリストで、題名と丸が読めなくなる。
	var tint: Color {
		guard let color, color.hasPrefix("#"), case let digits = color.dropFirst().prefix(6), digits.count == 6, let value = Int(digits, radix: 16) else { return .blue }
		return Color(red: Double(value >> 16) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
	}
}
