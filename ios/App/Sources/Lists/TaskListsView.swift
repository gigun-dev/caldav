import CalDAVSync
import SwiftUI

struct TaskListsView: View {
	let account: Account
	let showCalendar: () -> Void
	let enterPassword: () -> Void
	let setNotifications: () -> Void
	@Environment(Session.self) private var session
	@State private var isConfirmingSignOut = false
	@State private var isSettingPlaces = false
	@State private var path: [String] = []
	/// 書き始めるリスト。
	@State private var adding: String?

	var body: some View {
		NavigationStack(path: $path) {
			List {
				AccountNotice(account: account, enterPassword: enterPassword)
				Section {
					ForEach(account.lists.filter(\.holdsTasks)) { list in
						NavigationLink(value: list.href) { TaskListLabel(list: list) }
					}
				}
			}
			.navigationTitle("マイリスト")
			.navigationDestination(for: String.self) { href in
				if let list = account.lists.first(where: { $0.href == href }) {
					TasksView(account: account, list: list, adding: $adding).id(href)
				} else if account.lists.isEmpty {
					// 通知を押して起動した直後は、まだ読んでいない。
					ProgressView()
				} else {
					ContentUnavailableView("このリストはなくなりました", systemImage: "list.bullet")
				}
			}
			.refreshable { await account.sync() }
			.toolbar {
				ToolbarItem(placement: .bottomBar) { Button("カレンダー", systemImage: "calendar", action: showCalendar) }
				ToolbarSpacer(.flexible, placement: .bottomBar)
				ToolbarOverflowMenu {
					Button("通知", systemImage: "bell", action: setNotifications)
					Button("自宅と勤務先", systemImage: "house") { isSettingPlaces = true }
					Button("アカウントを削除", systemImage: "trash", role: .destructive) { isConfirmingSignOut = true }
				}
			}
			.confirmationDialog("アカウントをこの端末から削除しますか?", isPresented: $isConfirmingSignOut, titleVisibility: .visible) {
				Button("削除", role: .destructive) { Task { await session.signOut() } }
			} message: {
				Text("サーバーの内容は残ります。まだ送っていない変更は失われます。")
			}
		}
		.sheet(isPresented: $isSettingPlaces) {
			NavigationStack {
				KnownPlacesView()
					.toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了", systemImage: "checkmark") { isSettingPlaces = false } } }
			}
		}
		.onChange(of: session.notifier.opened, initial: true) { open() }
		.onChange(of: account.lists) { open() }
		// 読み終える前に戻ったら、やめる。残すと、次に開いたときに書き始めてしまう。
		.onChange(of: path) { if path.last != adding { adding = nil } }
	}

	private func open() {
		guard let target = session.notifier.opened, target.kind == .task else { return }
		isSettingPlaces = false
		switch target {
		case .newTask:
			// 起動した直後は、まだ読んでいない。読み終えたら、もう一度ここへ来る。
			guard !account.lists.isEmpty else { return }
			adding = account.lists.first(where: \.canHoldNewTasks)?.href
			path = adding.map { [$0] } ?? []
		case .allLists: (adding, path) = (nil, [])
		default: (adding, path) = (nil, [target.list])
		}
		session.notifier.opened = nil
	}
}
