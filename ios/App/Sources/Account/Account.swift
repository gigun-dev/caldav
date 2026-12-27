import CalDAVSync
import Foundation
import Observation
import WidgetKit

/// 登録済みのアカウントの保存先と同期。
@Observable
final class Account {
	struct Settings: Codable {
		var address: ServerAddress
		var home: String
	}

	let settings: Settings
	let store: TaskStore
	let planner: AlertPlanner
	private(set) var lists: [TaskList] = []
	private(set) var needsPassword = false
	/// 1 日を超えて送れていない。
	private(set) var isOverdue = false

	private let scheduler: SyncScheduler
	@ObservationIgnored private let events: EventLibrary
	@ObservationIgnored private var widgetUpdate: Task<Void, Never>?
	private static let hiddenKey = "hiddenCalendars"

	/// アプリで隠しているカレンダー。
	var hiddenCalendars: Set<String> {
		get { Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? []) }
		set { UserDefaults.standard.set(newValue.sorted(), forKey: Self.hiddenKey) }
	}

	init(settings: Settings, folder: URL) throws {
		self.settings = settings
		store = try TaskStore(path: folder.appending(path: "tasks.sqlite").path(percentEncoded: false), widgetFile: WidgetLink.file)
		planner = AlertPlanner(store: store)
		events = EventLibrary(store: store)
		let passwords = PasswordStore(address: settings.address)
		let transport = settings.address.transport {
			guard let password = try passwords.password() else { throw MissingCredentials() }
			return password
		}
		scheduler = SyncScheduler(account: AccountSync(store: store, transport: transport, home: settings.home), store: store)
	}

	/// 画面が出ている間、保存先の変化を映し続ける。
	func run() async {
		let changes = await store.changes()
		await reload()
		for await _ in changes { await reload() }
	}

	/// 保存先が変わるたびに、通知の予約を合わせる。
	func keepNotifications(_ notifier: Notifier) async {
		let changes = await store.changes()
		await notifier.refresh(planner)
		for await _ in changes { await notifier.refresh(planner) }
	}

	/// 保存先が変わるたびに、ウィジェットを描き直す。
	func keepWidgets() async {
		let changes = await store.changes()
		await updateWidgets()
		for await _ in changes { await updateWidgets() }
	}

	/// 1 つずつ順に行う。予定を読んでから書くまでの間に別の呼び出しが書くと、古い内容で上書きする。
	func updateWidgets() async {
		let previous = widgetUpdate
		let update = Task {
			await previous?.value
			guard let schedule = try? await events.widgetSchedule(hidden: hiddenCalendars) else { return }
			if (try? await store.writeWidgetContent(schedule)) == true { WidgetCenter.shared.reloadAllTimelines() }
		}
		widgetUpdate = update
		await update.value
	}

	private func reload() async {
		lists = (try? await store.lists()) ?? lists
		isOverdue = (try? await store.isOverdue(now: .now)) ?? false
		needsPassword = await scheduler.status == .needsCredentials
	}

	func sync() async { try? await scheduler.request() }
	func syncSoon() { Task { await sync() } }
	func stop() async { await scheduler.stop() }

	func changePassword(_ password: String) async throws(AccountSetupError) {
		let address = settings.address
		_ = try await AccountDiscovery(address: address, transport: address.transport { password }).run()
		do { try PasswordStore(address: address).save(password) } catch { throw .unavailable }
		try? await scheduler.credentialsChanged()
		await reload()
	}
}
