import CalDAVSync
import SwiftUI
import UIKit

/// 時間軸で選んでいる予定。指で動かしている間も、離した後も、時間軸の上に浮かせて描く。仕様は docs/modeling/20 の 4 節。
@Observable
final class TimelineSelection {
	/// nil なら、これから作る予定。
	private(set) var occurrence: EventOccurrence?
	private(set) var drag: EventDrag?
	/// 指に付いて左右へずれている幅。
	private(set) var shift: CGFloat = 0
	private(set) var isHeld = false
	/// 離した後、保存が済むか、どの回までを変えるかが決まるまで。
	var isSettling = false

	@ObservationIgnored private var part = EventDrag.Part.whole
	@ObservationIgnored private var grabbed = CGPoint.zero
	/// つかんだ所から、動かす端までの分。
	@ObservationIgnored private var offset: Double = 0
	@ObservationIgnored private(set) var hasLeft = false

	func select(_ occurrence: EventOccurrence?, _ drag: EventDrag) { (self.occurrence, self.drag, shift) = (occurrence, drag, 0) }
	func clear() { (occurrence, drag, shift, isHeld, isSettling) = (nil, nil, 0, false, false) }

	func grab(_ part: EventDrag.Part, at point: CGPoint, on day: Date) {
		guard let minutes = drag?.minutes(on: day) else { return }
		(self.part, grabbed, hasLeft, isHeld) = (part, point, false, true)
		offset = Double(part == .end ? minutes.end : minutes.start) - DayMetrics.minute(y: point.y)
	}

	func pull(to point: CGPoint, on day: Date) {
		// 押さえただけの指の揺れで、時刻を変えない。
		hasLeft = hasLeft || hypot(point.x - grabbed.x, point.y - grabbed.y) > 8
		guard hasLeft else { return }
		drag?.move(part, to: DayMetrics.minute(y: point.y) + offset, on: day)
		if part == .whole { shift = point.x - grabbed.x }
	}

	/// 触れたらすぐ動かせる所。つまみは、見た目より外まで含める。
	func part(at point: CGPoint, on day: Date, width: CGFloat) -> EventDrag.Part? {
		guard occurrence != nil, let minutes = drag?.minutes(on: day) else { return nil }
		func isNear(_ x: CGFloat, _ minute: Int) -> Bool { abs(point.x - x) < 24 && abs(point.y - DayMetrics.y(minute)) < 18 }
		if Self.showsStart(minutes), isNear(width - DayMetrics.right - 16, minutes.start) { return .start }
		if Self.showsEnd(minutes), isNear(DayMetrics.left + 16, minutes.end) { return .end }
		return point.x >= DayMetrics.left && (DayMetrics.y(minutes.start) ... DayMetrics.y(max(minutes.end, minutes.start + 15))).contains(point.y) ? .whole : nil
	}

	/// 別の日にある端には、つまみを出さない。
	static func showsStart(_ minutes: (start: Int, end: Int)) -> Bool { minutes.start >= 0 }
	static func showsEnd(_ minutes: (start: Int, end: Int)) -> Bool { minutes.end <= 1440 }

	var movesDays: Bool { isHeld && hasLeft && part == .whole }

	func release() { (isHeld, shift) = (false, 0) }
	func reset() { drag?.reset() }
}

/// 押さえ続けた指を追う。SwiftUI の長押しとドラッグの組み合わせは、スクロールの始まりを奪う。
struct HoldGesture: UIGestureRecognizerRepresentable {
	/// 長押しを待たずに始める所。
	let isReady: (CGPoint) -> Bool
	let handle: (UIGestureRecognizer.State, CGPoint) -> Void

	func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
		let recognizer = UILongPressGestureRecognizer()
		recognizer.delegate = context.coordinator
		return recognizer
	}

	func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) { context.coordinator.isReady = isReady }

	func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
		handle(recognizer.state, context.converter.location(in: .named(DayMetrics.space)))
	}

	func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(isReady: isReady, converter: converter) }

	final class Coordinator: NSObject, UIGestureRecognizerDelegate {
		var isReady: (CGPoint) -> Bool
		private let converter: CoordinateSpaceConverter

		init(isReady: @escaping (CGPoint) -> Bool, converter: CoordinateSpaceConverter) { (self.isReady, self.converter) = (isReady, converter) }

		func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
			let point = converter.convert(globalPoint: touch.location(in: nil), to: .named(DayMetrics.space))
			(recognizer as? UILongPressGestureRecognizer)?.minimumPressDuration = isReady(point) ? 0 : 0.5
			return true
		}

		/// 予定のボタンは、長押しでないと分かるまで待たせる。待たせないと、押さえている間に先に始まり、長押しを止める。
		func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { !(other is UIPanGestureRecognizer) }
	}
}

/// 浮かせた予定と、つまみ、削除のボタン。
struct LiftedEvent: View {
	let selection: TimelineSelection
	let visible: VisibleSpan
	let day: Date
	let width: CGFloat
	let tint: Color
	let delete: () -> Void

	var body: some View {
		if let drag = selection.drag {
			let minutes = drag.minutes(on: day), top = max(minutes.start, 0), bottom = min(max(minutes.end, minutes.start + 15), 1440)
			if top < bottom {
				let y = DayMetrics.y(top), height = DayMetrics.y(bottom) - y - 1
				block(height, showsStart: TimelineSelection.showsStart(minutes), showsEnd: TimelineSelection.showsEnd(minutes))
					.allowsHitTesting(false)
					.frame(width: max(0, width - DayMetrics.left - DayMetrics.right), height: height)
					.offset(x: DayMetrics.left + selection.shift, y: y + 0.5)
				if selection.isHeld {
					ForEach(Set([minutes.start, minutes.end]).filter { $0 % 60 != 0 && (0 ..< 1440).contains($0) }.sorted(), id: \.self) { minute in
						Text(verbatim: ":" + (minute % 60).formatted(.number.precision(.integerLength(2)))).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
							.frame(width: 53, height: 14, alignment: .trailing).offset(y: DayMetrics.y(minute) - 7)
					}
					.accessibilityHidden(true)
				} else if selection.occurrence != nil, !selection.isSettling {
					Button("削除", role: .destructive, action: delete)
						.font(.subheadline).padding(.horizontal, 16).frame(height: 36)
						.glassEffect(.regular.interactive(), in: .capsule)
						.frame(width: max(0, width - DayMetrics.left))
						// 上に入らなければ、下に出す。
						.offset(x: DayMetrics.left, y: y - 48 > visible.range.lowerBound ? y - 48 : y + height + 14)
				}
			}
		}
	}

	private func block(_ height: CGFloat, showsStart: Bool, showsEnd: Bool) -> some View {
		HStack(alignment: .top) {
			Text(selection.occurrence?.displayTitle ?? "新規予定").font(.system(size: height < 20 ? 8 : 12, weight: .semibold)).lineLimit(1)
			Spacer(minLength: 0)
			if selection.occurrence?.isRecurring ?? false, height >= 20 { Image(systemName: "repeat").font(.system(size: 9)) }
		}
		.foregroundStyle(.white)
		.padding(.horizontal, 11).padding(.vertical, height < 20 ? 1.5 : 4)
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
		.background(tint, in: .rect(cornerRadius: 4))
		.shadow(color: .black.opacity(0.25), radius: 8, y: 4)
		.overlay(alignment: .topTrailing) { if showsStart, selection.occurrence != nil { knob.offset(x: -11, y: -5) } }
		.overlay(alignment: .bottomLeading) { if showsEnd, selection.occurrence != nil { knob.offset(x: 11, y: 5) } }
		.accessibilityHidden(true)
	}

	private var knob: some View { Circle().fill(.white).stroke(tint, lineWidth: 1.5).frame(width: 9, height: 9) }
}
