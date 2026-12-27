import CalDAVSync
import Foundation
import Observation
import UIKit
import WidgetKit

/// アプリに登録したアカウント。今は 1 つだけ。
@Observable
final class Session {
	enum State {
		case loading, signedOut, failed
		case ready(Account)
	}

	private(set) var state = State.loading
	let notifier = Notifier()
	/// 消している途中のアカウントを、通知やウィジェットの処理が開き直さないようにする。
	@ObservationIgnored private var isSigningOut = false

	private let folder = URL.applicationSupportDirectory.appending(path: "Account", directoryHint: .isDirectory)
	private var settings: URL { folder.appending(path: "account.json") }

	init() {
		notifier.complete = { [weak self] target in await self?.answer { try await $0.complete(target.href, due: target.start, now: .now) } }
		notifier.snooze = { [weak self] target, choice in await self?.answer { try await $0.snooze(target, choice, now: .now) } }
	}

	/// 通知の選択肢が押されたとき。
	private func answer(_ change: (TaskStore) async throws -> Void) async {
		// 通知を押しただけで起動したときは、まだ画面がない。
		open()
		guard case .ready(let account) = state else { return }
		try? await change(account.store)
		await account.updateWidgets()
		await notifier.refresh(account.planner, mayAsk: false)
		await account.sync()
		await account.updateWidgets()
	}

	/// ウィジェットの丸が押されたとき。ウィジェットは、この処理が終わるまで描き直されない。通信は終わった後に続ける。
	func complete(_ href: String, occurrence: String?) async {
		open()
		guard case .ready(let account) = state else { return }
		try? await account.store.complete(href, occurrence: occurrence, now: .now)
		await account.updateWidgets()
		var work = UIBackgroundTaskIdentifier.invalid
		func finish() {
			guard work != .invalid else { return }
			UIApplication.shared.endBackgroundTask(work)
			work = .invalid
		}
		// 時間切れで終えないと、iOS がアプリを終わらせる。送れなかった分は、次の同期で送る。
		work = UIApplication.shared.beginBackgroundTask { finish() }
		Task {
			await notifier.refresh(account.planner, mayAsk: false)
			await account.sync()
			await account.updateWidgets()
			finish()
		}
	}

	/// 車とつながったか切れたとき。通信を待つと知らせるのが遅れるので、端末にある内容で決める。
	func ringCar(leaving: Bool) async throws {
		open()
		guard case .ready(let account) = state else { return }
		try await notifier.ringCar(account.planner, leaving: leaving)
	}

	/// 閉じている間の同期。ほかの端末やチャットで足したものも鳴らすため。
	func refreshInBackground() async {
		open()
		guard case .ready(let account) = state else { return }
		// iOS に打ち切られたら待つのをやめる。続けると、予約を入れ替える途中で止められる。
		let synced = AsyncStream<Void> { done in Task { await account.sync(); done.finish() } }
		for await _ in synced {}
		guard !Task.isCancelled else { return }
		await account.updateWidgets()
		await notifier.refresh(account.planner, mayAsk: false)
	}

	func open() {
		guard case .loading = state, !isSigningOut else { return }
		do {
			guard FileManager.default.fileExists(atPath: settings.path(percentEncoded: false)) else { return state = .signedOut }
			let saved = try JSONDecoder().decode(Account.Settings.self, from: Data(contentsOf: settings))
			state = .ready(try Account(settings: saved, folder: folder))
		} catch { state = .failed }
	}

	func signIn(server: String, userName: String, password: String) async throws(AccountSetupError) {
		let address = try ServerAddress(server: server, userName: userName)
		let found = try await AccountDiscovery(address: address, transport: address.transport { password }).run()
		do {
			try PasswordStore(address: address).save(password)
			try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
			let saved = Account.Settings(address: address, home: found.home)
			let account = try Account(settings: saved, folder: folder)
			// 最後に書く。途中で終わっても、次に開いたときは未登録に戻るだけ。
			try JSONEncoder().encode(saved).write(to: settings, options: .atomic)
			// 登録する前に押された古いウィジェットのリストは、もうない。
			notifier.opened = nil
			state = .ready(account)
			account.syncSoon()
		} catch { state = .failed }
	}

	/// 端末の内容とパスワードを消す。サーバーの内容には触れない。
	func signOut() async {
		guard case .ready(let account) = state else { return }
		// 消し終えるまで登録画面を出さない。先に登録し直されると、新しいパスワードと保存先まで消してしまう。
		(state, isSigningOut) = (.loading, true)
		defer { isSigningOut = false }
		await account.stop()
		await notifier.clear(account.planner)
		await account.store.removeWidgetContent()
		WidgetCenter.shared.reloadAllTimelines()
		try? PasswordStore(address: account.settings.address).delete()
		try? FileManager.default.removeItem(at: folder)
		state = .signedOut
	}
}
