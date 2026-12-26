import CalDAVSync
import SwiftUI
import UIKit

/// 日の画面。仕様は docs/modeling/20 の 3、4 節。
struct DayView: View {
	private let model: CalendarModel
	private let days: DayIndex
	private let tints: [String: Color]
	private let notice: AccountNotice
	private let bar: CalendarBar
	/// 書き込めるカレンダー。
	private let writable: Set<String>
	/// 新しい予定を置くカレンダー。
	private let newEvents: String?
	private let syncSoon: () -> Void
	@Binding private var opened: EventDraft?
	@State private var position = ScrollPosition(y: DayView.nowOffset)
	@State private var visible = VisibleSpan()
	/// 横に送って見えている日。
	@State private var page: Int?
	@State private var width: CGFloat = 0
	@State private var selection = TimelineSelection()
	/// 指の位置。縦は、画面に見えている範囲の上端から。
	@State private var finger = CGPoint.zero
	/// 指が端にある間、時間軸や日を送り続ける。
	@State private var edges: Task<Void, Never>?
	/// どの回までを変えるか、選んでもらっている内容と、動かした先。
	@State private var asked: (draft: EventDraft, drag: EventDrag)?
	@State private var deleting: EventDraft?
	@State private var hasFailed = false

	init(model: CalendarModel, days: DayIndex, tints: [String: Color], notice: AccountNotice, bar: CalendarBar, writable: Set<String>, newEvents: String?, opened: Binding<EventDraft?>, syncSoon: @escaping () -> Void) {
		(self.model, self.days, self.tints, self.notice, self.bar) = (model, days, tints, notice, bar)
		(self.writable, self.newEvents, self.syncSoon, _opened) = (writable, newEvents, syncSoon, opened)
		_page = State(initialValue: days.index(model.selected))
	}

	private var schedule: DaySchedule { model.agenda.days[model.selected] ?? DaySchedule() }

	var body: some View {
		ScrollView {
			ZStack(alignment: .topLeading) {
				// 「削除」を長く押したときに、後ろの時間軸の長押しにならないよう、重ねる前に付ける。
				pager
					.gesture(HoldGesture(isReady: { !selection.isSettling && selection.part(at: $0, on: model.selected, width: width) != nil }, handle: press))
					.onTapGesture { if !selection.isHeld, !selection.isSettling { selection.clear() } }
				LiftedEvent(selection: selection, visible: visible, day: model.selected, width: width, tint: tints[selection.occurrence?.list ?? newEvents ?? ""] ?? .blue, delete: askToDelete)
			}
			.frame(height: DayMetrics.height)
			.coordinateSpace(.named(DayMetrics.space))
		}
		.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
		.scrollPosition($position)
		.onScrollGeometryChange(for: ClosedRange<CGFloat>.self) { geometry in
			let top = geometry.visibleRect.minY + geometry.contentInsets.top
			return top ... max(top, geometry.visibleRect.maxY)
		} action: { visible.range = $1 }
		.overlay { HiddenBlockLines(blocks: schedule.timed, visible: visible, tints: tints) }
		.safeAreaBar(edge: .top, spacing: 0) { header }
		.navigationBarTitleDisplayMode(.inline)
		.toolbar { bar.content(month: model.selected) { select($0); withAnimation { scrollToNow() } } }
		.onAppear { scrollToNow() }
		.onDisappear { if selection.isHeld { drop(); cancel() } }
		.sensoryFeedback(.selection, trigger: selection.drag) { _, _ in selection.isHeld }
		.onChange(of: model.selected) { if !selection.isHeld, !selection.isSettling { selection.clear() } }
		.onChange(of: schedule) { refresh() }
		.onChange(of: opened == nil) { _, isClosed in if isClosed, selection.occurrence == nil { selection.clear() } }
		.alert("", isPresented: Binding { asked != nil } set: { if !$0 { stopAsking() } }) {
			if let asked {
				ForEach(asked.draft.saveScopes, id: \.self) { scope in
					Button(scope == .this ? "この予定のみ保存" : "今後の予定も保存") { self.asked = nil; save(asked.draft, scope, at: asked.drag) }
				}
			}
			Button("キャンセル", role: .cancel) {}
		}
		.confirmationDialog("これは繰り返しの予定です。", isPresented: Binding { deleting != nil } set: { if !$0 { stopDeleting() } }, titleVisibility: .visible) {
			if let deleting {
				ForEach(deleting.deleteScopes, id: \.self) { scope in
					Button(scope == .this ? "この予定のみを削除" : "今後のすべての予定を削除", role: .destructive) { self.deleting = nil; delete(deleting, scope) }
				}
			}
		}
		.alert("予定を保存できません", isPresented: $hasFailed) {} message: { Text("この端末に保存できませんでした。空き容量を確かめてください。") }
	}

	private var pager: some View {
		ScrollView(.horizontal) {
			LazyHStack(spacing: 0) {
				ForEach(days.range, id: \.self) { index in
					let day = days.date(index)
					DayTimeline(day: day, blocks: model.agenda.days[day]?.timed ?? [], tints: tints, open: open).containerRelativeFrame(.horizontal)
				}
			}
			.scrollTargetLayout()
		}
		.scrollTargetBehavior(.paging)
		.scrollIndicators(.hidden)
		.follows(days.index(model.selected), position: $page) { select(days.date($0)) }
	}

	private var header: some View {
		VStack(spacing: 0) {
			WeekStrip(days: days, selected: model.selected, select: select)
			notice.font(.footnote).padding(.bottom, 6)
			Divider()
			if !schedule.allDay.isEmpty {
				AllDayEvents(events: schedule.allDay, tints: tints, open: open).id(model.selected)
				Divider()
			}
		}
	}

	private func select(_ day: Date) {
		guard !days.calendar.isDate(day, inSameDayAs: model.selected) else { return }
		model.select(day)
	}

	private static var nowOffset: CGFloat { max(0, DayMetrics.y(DayMetrics.minute(.now)) - 200) }
	private func scrollToNow() { position.scrollTo(y: Self.nowOffset) }

	private func open(_ occurrence: EventOccurrence) {
		guard !selection.isSettling else { return }
		selection.clear()
		Task { opened = await model.open(occurrence) }
	}

	// MARK: 時間軸で直接動かす

	/// 予定か空きを長押しした。選んでいる予定なら、触れただけで動かせる。
	private func press(_ state: UIGestureRecognizer.State, _ point: CGPoint) {
		guard state == .began else { return follow(state, point) }
		guard !selection.isSettling else { return }
		if let part = selection.part(at: point, on: model.selected, width: width) { return grab(part, point) }
		let block = schedule.timed.last { DayMetrics.frame($0, width: width).contains(point) }
		if let block {
			guard writable.contains(block.occurrence.list) else { return }
			selection.select(block.occurrence, EventDrag(block.occurrence))
		} else {
			guard newEvents != nil, point.x >= DayMetrics.left else { return }
			selection.select(nil, EventDrag(around: DayMetrics.minute(y: point.y), on: model.selected))
		}
		grab(.whole, point)
	}

	private func grab(_ part: EventDrag.Part, _ point: CGPoint) {
		selection.grab(part, at: point, on: model.selected)
		finger = CGPoint(x: point.x, y: point.y - visible.range.lowerBound)
		edges?.cancel()
		edges = Task { await pushEdges() }
	}

	private func follow(_ state: UIGestureRecognizer.State, _ point: CGPoint) {
		guard selection.isHeld else { return }
		switch state {
		case .changed:
			finger = CGPoint(x: point.x, y: point.y - visible.range.lowerBound)
			selection.pull(to: point, on: model.selected)
		case .ended: drop(); settle()
		default: drop(); cancel()
		}
	}

	private func drop() {
		edges?.cancel()
		withAnimation(.snappy) { selection.release() }
	}

	/// 指を止めていても、時間軸は下で動く。そのたびに、指の下の時刻へ合わせ直す。
	private func pushEdges() async {
		let clock = ContinuousClock()
		var turned: ContinuousClock.Instant?
		while !Task.isCancelled {
			try? await Task.sleep(for: .milliseconds(16))
			guard !Task.isCancelled, selection.isHeld, selection.hasLeft else { continue }
			let height = visible.range.upperBound - visible.range.lowerBound
			// 下は、帯のボタンに隠れる所も端とみなす。
			let speed: CGFloat = finger.y < 30 ? -6 : finger.y > height - 110 ? 6 : 0
			if speed != 0 {
				let y = max(0, visible.range.lowerBound + speed)
				if visible.range.upperBound < DayMetrics.height + 110 || speed < 0 { position.scrollTo(y: y) }
				selection.pull(to: CGPoint(x: finger.x, y: finger.y + visible.range.lowerBound), on: model.selected)
			}
			let side = finger.x < 16 ? -1 : finger.x > width - 16 ? 1 : 0
			guard side != 0, selection.movesDays else { turned = nil; continue }
			guard let last = turned else { turned = clock.now; continue }
			if clock.now - last > .milliseconds(800) {
				turned = clock.now
				select(days.date(days.index(model.selected) + side))
				selection.pull(to: CGPoint(x: finger.x, y: finger.y + visible.range.lowerBound), on: model.selected)
			}
		}
	}

	private func settle() {
		guard let drag = selection.drag else { return }
		guard let occurrence = selection.occurrence else {
			if let newEvents { opened = model.newEvent(in: newEvents, at: drag) } else { selection.clear() }
			return
		}
		guard drag.hasMoved else { return }
		selection.isSettling = true
		Task {
			// 開いている間に消えていたら、動かすものがない。
			guard var draft = await model.open(occurrence) else { return selection.clear() }
			draft.move(to: drag)
			if draft.saveScopes.isEmpty {
				save(draft, .following, at: drag)
			} else if drag.changesDay {
				// 純正は、別の日へ動かした回だけを、聞かずに変える。
				save(draft, .this, at: drag)
			} else {
				asked = (draft, drag)
			}
		}
	}

	private func cancel() {
		guard selection.occurrence != nil else { return selection.clear() }
		withAnimation(.snappy) { selection.reset() }
		// 別の日へ動かした後なら、戻した先はこの画面にない。
		if let minutes = selection.drag?.minutes(on: model.selected), minutes.end <= 0 || minutes.start >= 1440 { selection.clear() }
	}

	/// 選択肢を押したときも、閉じる知らせが先に届くことがある。そのときは `save` が、もう一度動かした先に置く。
	private func stopAsking() {
		guard asked != nil else { return }
		asked = nil
		selection.isSettling = false
		cancel()
	}

	private func save(_ draft: EventDraft, _ scope: EventScope, at drag: EventDrag) {
		selection.select(draft.occurrence, drag)
		perform {
			guard let saved = try await model.save(draft, scope)?.occurrence else { return selection.clear() }
			selection.select(saved, EventDrag(saved))
		}
	}

	private func askToDelete() {
		guard let occurrence = selection.occurrence, !selection.isSettling else { return }
		selection.isSettling = true
		Task {
			guard let draft = await model.open(occurrence) else { return selection.clear() }
			if draft.deleteScopes.isEmpty { delete(draft, .following) } else { deleting = draft }
		}
	}

	private func stopDeleting() {
		guard deleting != nil else { return }
		deleting = nil
		selection.isSettling = false
	}

	private func delete(_ draft: EventDraft, _ scope: EventScope) {
		perform {
			try await model.delete(draft, scope)
			selection.clear()
		}
	}

	private func perform(_ action: @escaping () async throws -> Void) {
		selection.isSettling = true
		Task {
			do { try await action(); syncSoon() } catch { hasFailed = true; cancel() }
			selection.isSettling = false
		}
	}

	/// 選んでいる予定が、同期で変わったか消えた。
	private func refresh() {
		guard let occurrence = selection.occurrence, !selection.isHeld, !selection.isSettling else { return }
		guard let new = schedule.timed.first(where: { $0.occurrence.id == occurrence.id })?.occurrence else { return selection.clear() }
		if new != occurrence { selection.select(new, EventDrag(new)) }
	}
}
