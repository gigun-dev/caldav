import CalDAVSync
import SwiftUI

/// 時間軸の寸法。純正で測った値(docs/modeling/20 の 3 節)。
enum DayMetrics {
	static let hour: CGFloat = 50
	static let left: CGFloat = 69
	static let right: CGFloat = 3
	private static let top: CGFloat = 12
	static let height = top * 2 + 24 * hour

	static func y(_ minute: Int) -> CGFloat { top + CGFloat(minute) * hour / 60 }

	static func minute(y: CGFloat) -> Double { Double((y - top) * 60 / hour) }
	/// 時間軸の座標。横に送っても動かない。
	static let space = "timeline"

	static func minute(_ date: Date) -> Int {
		let parts = Calendar(identifier: .gregorian).dateComponents([.hour, .minute], from: date)
		return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
	}

	static func frame(_ block: DaySchedule.Block, width: CGFloat) -> CGRect {
		let column = max(0, width - left - right) / CGFloat(block.columns), full = column * CGFloat(block.span)
		let shift = min(11 * CGFloat(block.depth), full * 0.75)
		return CGRect(x: left + column * CGFloat(block.column) + shift, y: y(block.start), width: full - shift, height: y(block.drawnEnd) - y(block.start))
	}
}

/// 1 日の時間軸。
struct DayTimeline: View {
	let day: Date
	let blocks: [DaySchedule.Block]
	let tints: [String: Color]
	/// 詳細で開いている予定。濃く塗る。
	var selected: String?
	let open: (EventOccurrence) -> Void

	var body: some View {
		GeometryReader { geometry in
			TimelineView(.everyMinute) { context in
				let now = Calendar.current.isDate(context.date, inSameDayAs: day) ? DayMetrics.minute(context.date) : nil
				// TimelineView は中の部品を縦に積む。重ねないと、線の間隔が広がって予定とずれる。
				ZStack(alignment: .topLeading) {
					ForEach(0 ... 24, id: \.self) { hour in
						HStack(spacing: 9) {
							Text("\(hour % 24):00").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).frame(width: 53, alignment: .trailing)
								// 今の時刻の札と重なって読めなくなる。
								.opacity(now.map { abs($0 - hour * 60) < 18 } ?? false ? 0 : 1)
							Rectangle().fill(Color(.separator)).frame(height: 0.5)
						}
						.frame(height: 14)
						.offset(y: DayMetrics.y(hour * 60) - 7)
					}
				}
			}
			.accessibilityHidden(true)
			ForEach(blocks) { block in
				let frame = DayMetrics.frame(block, width: geometry.size.width)
				Button { open(block.occurrence) } label: {
					EventBlock(block: block, tint: tints[block.occurrence.list] ?? .blue, height: frame.height - 1, isSelected: block.id == selected)
				}
				.buttonStyle(.plain)
				.frame(width: max(0, frame.width - 1), height: frame.height - 1)
				.offset(x: frame.minX, y: frame.minY + 0.5)
			}
			TimelineView(.everyMinute) { context in
				if Calendar.current.isDate(context.date, inSameDayAs: day) { NowLine(now: context.date) }
			}
		}
	}
}

private struct NowLine: View {
	let now: Date

	var body: some View {
		HStack(spacing: 0) {
			Text(now, format: .dateTime.hour().minute())
				.font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
				.padding(.horizontal, 5).padding(.vertical, 2)
				.background(.red, in: .capsule)
				.frame(width: DayMetrics.left - 7, alignment: .trailing)
			Rectangle().fill(.red).frame(height: 1)
		}
		.frame(height: 18)
		.offset(y: DayMetrics.y(DayMetrics.minute(now)) - 9)
		.allowsHitTesting(false)
		.accessibilityHidden(true)
	}
}

private struct EventBlock: View {
	let block: DaySchedule.Block
	let tint: Color
	let height: CGFloat
	let isSelected: Bool

	private var event: EventOccurrence { block.occurrence }
	private var isTiny: Bool { height < 20 }

	var body: some View {
		HStack(alignment: .top, spacing: 5) {
			Capsule().fill(tint).frame(width: 3)
			VStack(alignment: .leading, spacing: 1) {
				HStack(alignment: .top, spacing: 2) {
					Text(event.displayTitle).font(.system(size: isTiny ? 8 : 12, weight: .semibold))
					if event.isRecurring, !isTiny {
						Spacer(minLength: 0)
						Image(systemName: "repeat").font(.system(size: 9))
					}
				}
				ForEach(details.prefix(max(0, Int((height - 22) / 15))), id: \.icon) { detail in
					HStack(spacing: 2) {
						Image(systemName: detail.icon).font(.system(size: 9))
						Text(detail.text).font(.system(size: 11)).monospacedDigit()
					}
					.foregroundStyle(isSelected ? .white : tint.readable(0.2))
				}
			}
			.foregroundStyle(isSelected ? .white : tint.readable(0.5))
			.lineLimit(1)
			Spacer(minLength: 0)
		}
		.padding(.horizontal, 3)
		.padding(.vertical, isTiny ? 1.5 : 4)
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
		.background(tint.opacity(isSelected ? 1 : 0.15), in: .rect(cornerRadius: 4))
		.clipShape(.rect(cornerRadius: 4))
		.accessibilityElement(children: .ignore)
		.accessibilityLabel([event.displayTitle, spokenTime, event.location, event.isRecurring ? "繰り返し" : ""].filter { !$0.isEmpty }.joined(separator: "、"))
	}

	private var details: [(icon: String, text: String)] {
		(event.location.isEmpty ? [] : [("location.circle", event.location.replacing("\n", with: " "))]) + [("clock", time)]
	}

	private func clock(_ date: Date) -> String { date.formatted(.dateTime.hour().minute()) }

	private var time: String {
		switch (block.continuesFromYesterday, block.continuesTomorrow) {
		case (true, true): "終日"
		case (true, false): "\(clock(event.end))まで"
		case (false, true): clock(event.start)
		case (false, false): event.start == event.end ? clock(event.start) : "\(clock(event.start))–\(clock(event.end))"
		}
	}

	private var spokenTime: String {
		block.continuesFromYesterday || block.continuesTomorrow || event.start == event.end ? time : "\(clock(event.start))から\(clock(event.end))まで"
	}
}

extension EventOccurrence {
	var displayTitle: String { title.isEmpty ? "名称未設定" : title }
}

extension Color {
	/// 薄い色の上でも読める濃さにする。
	func readable(_ amount: Double) -> Color { mix(with: .primary, by: amount) }
}

/// 時間軸の見えている範囲。スクロールのたびに変わるので、使う部品だけが描き直すように分ける。
@Observable
final class VisibleSpan {
	var range: ClosedRange<CGFloat> = 0 ... DayMetrics.height
}

/// 画面の外の予定を、上下の端に細い線で残す。
struct HiddenBlockLines: View {
	let blocks: [DaySchedule.Block]
	let visible: VisibleSpan
	let tints: [String: Color]

	var body: some View {
		GeometryReader { geometry in
			// 今の画面にいちばん近い予定を、いちばん端に描く。
			lines(blocks.filter { DayMetrics.y($0.drawnEnd) <= visible.range.lowerBound }.reversed(), width: geometry.size.width) { CGFloat($0) * 4 }
			lines(blocks.filter { DayMetrics.y($0.start) >= visible.range.upperBound }, width: geometry.size.width) { geometry.size.height - 3 - CGFloat($0) * 4 }
		}
		.ignoresSafeArea(edges: .bottom)
		.allowsHitTesting(false)
		.accessibilityHidden(true)
	}

	/// 同じ列の線は 3 本まで。
	private func lines(_ blocks: [DaySchedule.Block], width: CGFloat, y: @escaping (Int) -> CGFloat) -> some View {
		let ranked = blocks.enumerated().map { i, block in (block: block, rank: blocks[..<i].count { $0.column < block.column + block.span && block.column < $0.column + $0.span }) }
		return ForEach(ranked.filter { $0.rank < 3 }, id: \.block.id) { block, rank in
			let frame = DayMetrics.frame(block, width: width)
			Rectangle().fill((tints[block.occurrence.list] ?? .blue).opacity(0.35)).frame(width: max(0, frame.width - 1), height: 2).offset(x: frame.minX, y: y(rank))
		}
	}
}
