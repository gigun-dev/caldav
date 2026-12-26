import Foundation
import Observation

/// 日の画面と月の画面の状態。
@MainActor @Observable
public final class CalendarModel {
	/// 選んでいる日の 0 時。
	public private(set) var selected: Date
	public private(set) var agenda = Agenda()
	/// 月の画面の、週ごとの帯。鍵は `MonthWeek.id`。
	public private(set) var bars: [Date: MonthBars] = [:]
	/// 出さないカレンダー。
	public private(set) var hidden: Set<String>

	@ObservationIgnored private let library: EventLibrary
	@ObservationIgnored private let store: TaskStore
	@ObservationIgnored private let device: TimeZone
	@ObservationIgnored private var center: Date?
	@ObservationIgnored private var revision = 0
	/// 月の画面で見ている月と、帯を読み終えた範囲の真ん中の月。
	@ObservationIgnored private var month: Date
	@ObservationIgnored private var monthCenter: Date?
	@ObservationIgnored private var needsMonths = false
	@ObservationIgnored private var isLoadingMonths = false
	@ObservationIgnored private let calendar: Calendar
	/// 前後に指で送っても、読み終わるのを待たせない日数。
	private static let reach = 10
	private static let monthReach = 6

	/// 週の始まりは `firstWeekday`(日曜が 1)に従う。
	public init(store: TaskStore, hidden: Set<String>, now: Date = .now, device: TimeZone = .current, firstWeekday: Int = Calendar.current.firstWeekday) {
		(self.store, self.hidden, self.device) = (store, hidden, device)
		var calendar = Calendar.gregorian(device)
		calendar.firstWeekday = firstWeekday
		self.calendar = calendar
		library = EventLibrary(store: store)
		selected = calendar.startOfDay(for: now)
		month = calendar.startOfMonth(now)
	}

	/// 画面が出ている間、保存先の変化を映し続ける。
	public func run() async {
		let changes = await store.changes()
		await loadAll()
		for await _ in changes { await loadAll() }
	}

	/// 選んだ日はその場で変える。遅れて変わると、スクロールの位置が前の日へ引き戻される。
	public func select(_ day: Date) {
		selected = calendar.startOfDay(for: day)
		if let center, abs(selected.timeIntervalSince(center)) < Double(Self.reach - 3) * 86400 { return }
		Task { await load() }
	}

	public func setHidden(_ new: Set<String>) async {
		hidden = new
		await loadAll()
	}

	// MARK: 予定の編集

	public func newEvent(in list: String, now: Date = .now) -> EventDraft { EventDraft(on: selected, in: list, now: now, device: device) }

	/// 時間軸の空きを押さえて決めた日時で作る。
	public func newEvent(in list: String, at drag: EventDrag) -> EventDraft { EventDraft(from: drag.start, to: drag.end, in: list, device: device) }

	/// 詳細を開く。表示した後に消えていれば nil。
	public func open(_ occurrence: EventOccurrence) async -> EventDraft? {
		guard let text = try? await store.item(occurrence.href)?.current else { return nil }
		return EventDraft(occurrence, text: text, device: device)
	}

	/// 通知から開く。その日へ移り、詳細を返す。その回がなくなっていれば nil。
	public func open(_ href: String, startingAt start: Date) async -> EventDraft? {
		select(start)
		guard let item = try? await store.item(href), let text = item.current else { return nil }
		return CalendarEvent(text, device: device)?.occurrences(in: DateInterval(start: start, duration: 1), href: href, list: item.list).first { $0.start == start }
			.flatMap { EventDraft($0, text: text, device: device) }
	}

	/// 保存し、保存した後の回を開き直して返す。
	public func save(_ draft: EventDraft, _ scope: EventScope, now: Date = .now) async throws -> EventDraft? {
		let change = draft.saving(scope, now: now), start = draft.details.start.date
		try await store.apply(change)
		guard let href = change.href, let text = try await store.item(href)?.current, let event = CalendarEvent(text, device: device) else { return nil }
		let found = event.occurrences(in: DateInterval(start: start, duration: 1), href: href, list: draft.details.calendar).filter { $0.start == start }
		// 別の回が同じ時刻に始まることもある。
		return (found.first { $0.key == draft.occurrence?.key } ?? found.first).flatMap { EventDraft($0, text: text, device: device) }
	}

	public func delete(_ draft: EventDraft, _ scope: EventScope, now: Date = .now) async throws { try await store.apply(draft.deleting(scope, now: now)) }

	public func conflicts(for href: String) async -> [Conflict] { (try? await store.conflicts(for: href)) ?? [] }

	public func resolve(_ conflict: Conflict, useAlternative: Bool) async throws { try await store.resolve(conflict, useAlternative: useAlternative) }

	/// 月の画面で見ている月を伝える。
	public func show(month new: Date) {
		month = calendar.startOfMonth(new)
		if let monthCenter, abs(calendar.dateComponents([.month], from: monthCenter, to: month).month ?? .max) <= Self.monthReach / 2 { return }
		Task { await loadMonths() }
	}

	private func loadAll() async {
		await load()
		await loadMonths()
	}

	/// 読んでいる間に呼ばれたら、終わってからもう 1 度だけ読む。速く送る間の月ごとに読むと、順番待ちが溜まる。
	func loadMonths() async {
		needsMonths = true
		guard !isLoadingMonths else { return }
		isLoadingMonths = true
		defer { isLoadingMonths = false }
		while needsMonths {
			needsMonths = false
			let center = month, hidden = hidden
			let weeks = (-Self.monthReach ... Self.monthReach).flatMap { offset in
				calendar.date(byAdding: .month, value: offset, to: center).map { MonthWeek.weeks(of: $0, calendar: calendar) } ?? []
			}
			guard let found = try? await library.bars(in: weeks, hidden: hidden, device: device),
				// 待つ間に隠したカレンダーの予定を、いったん出してしまわない。続けて読み直す。
				hidden == self.hidden else { continue }
			monthCenter = center
			if found != bars { bars = found }
		}
	}

	func load() async {
		revision += 1
		let mine = revision, day = selected
		let first = calendar.date(byAdding: .day, value: -Self.reach, to: day) ?? day
		guard let found = try? await library.agenda(from: first, count: Self.reach * 2 + 1, hidden: hidden, device: device),
			// 待っている間に別の日へ移っていたら、後から始めた方の結果を使う。
			mine == revision else { return }
		center = day
		if found != agenda { agenda = found }
	}
}

private extension Calendar {
	func startOfMonth(_ date: Date) -> Date { dateInterval(of: .month, for: date)?.start ?? date }
}
