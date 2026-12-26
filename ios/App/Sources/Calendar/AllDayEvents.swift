import CalDAVSync
import SwiftUI

/// 終日の予定。2 件以上は 2 列で、2 段半より多ければこの欄だけがスクロールする。
struct AllDayEvents: View {
	let events: [EventOccurrence]
	let tints: [String: Color]
	let open: (EventOccurrence) -> Void
	private static let row: CGFloat = 26

	var body: some View {
		let columns = min(events.count, 2), rows = (events.count + 1) / 2
		HStack(alignment: .top, spacing: 0) {
			Text("終日").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 55, height: Self.row, alignment: .trailing)
				.padding(.trailing, DayMetrics.left - 55)
				.accessibilityHidden(true)
			ScrollView {
				LazyVGrid(columns: Array(repeating: GridItem(spacing: 2), count: columns), spacing: 2) {
					ForEach(events) { event in Button { open(event) } label: { pill(event) }.buttonStyle(.plain) }
				}
			}
			.scrollBounceBehavior(.basedOnSize)
			.frame(height: Self.row * min(CGFloat(rows), 2.5))
		}
		.padding(.trailing, DayMetrics.right - 1)
		.padding(.vertical, 3)
	}

	private func pill(_ event: EventOccurrence) -> some View {
		let tint = tints[event.list] ?? .blue
		return HStack(spacing: 4) {
			Image(systemName: "calendar").font(.system(size: 8, weight: .bold)).foregroundStyle(.white).frame(width: 17, height: 17).background(tint, in: .circle)
			Text(event.displayTitle).font(.system(size: 12, weight: .semibold)).lineLimit(1).foregroundStyle(tint.readable(0.5))
			Spacer(minLength: 0)
		}
		.padding(.horizontal, 4)
		.frame(height: Self.row - 2)
		.background(tint.opacity(0.15), in: .capsule)
		.accessibilityElement(children: .ignore)
		.accessibilityLabel("\(event.displayTitle)、終日")
	}
}
