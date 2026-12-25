import Foundation
import Observation

/// 日の画面の状態。
@MainActor @Observable
public final class CalendarModel {
	/// 選んでいる日の 0 時。
	public private(set) var selected: Date
	public private(set) var agenda = Agenda()
	/// 出さないカレンダー。
	public private(set) var hidden: Set<String>

	@ObservationIgnored private let library: EventLibrary
	@ObservationIgnored private let store: TaskStore
	@ObservationIgnored private let device: TimeZone
	@ObservationIgnored private var center: Date?
	@ObservationIgnored private var revision = 0
	/// 前後に指で送っても、読み終わるのを待たせない日数。
	private static let reach = 10

	public init(store: TaskStore, hidden: Set<String>, now: Date = .now, device: TimeZone = .current) {
		(self.store, self.hidden, self.device) = (store, hidden, device)
		library = EventLibrary(store: store)
		selected = Calendar.gregorian(device).startOfDay(for: now)
	}

	/// 画面が出ている間、保存先の変化を映し続ける。
	public func run() async {
		let changes = await store.changes()
		await load()
		for await _ in changes { await load() }
	}

	/// 選んだ日はその場で変える。遅れて変わると、スクロールの位置が前の日へ引き戻される。
	public func select(_ day: Date) {
		selected = Calendar.gregorian(device).startOfDay(for: day)
		if let center, abs(selected.timeIntervalSince(center)) < Double(Self.reach - 3) * 86400 { return }
		Task { await load() }
	}

	public func setHidden(_ new: Set<String>) async {
		hidden = new
		await load()
	}

	func load() async {
		revision += 1
		let mine = revision, day = selected
		let first = Calendar.gregorian(device).date(byAdding: .day, value: -Self.reach, to: day) ?? day
		guard let found = try? await library.agenda(from: first, count: Self.reach * 2 + 1, hidden: hidden, device: device),
			// 待っている間に別の日へ移っていたら、後から始めた方の結果を使う。
			mine == revision else { return }
		center = day
		if found != agenda { agenda = found }
	}
}
