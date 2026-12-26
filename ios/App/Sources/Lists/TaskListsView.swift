import CalDAVSync
import SwiftUI

struct TaskListsView: View {
	let account: Account
	let showCalendar: () -> Void
	let enterPassword: () -> Void
	let setNotifications: () -> Void
	@Environment(Session.self) private var session
	@State private var isConfirmingSignOut = false
	@State private var path: [String] = []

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
					TasksView(account: account, list: list).id(href)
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
					Button("アカウントを削除", systemImage: "trash", role: .destructive) { isConfirmingSignOut = true }
				}
			}
			.confirmationDialog("アカウントをこの端末から削除しますか?", isPresented: $isConfirmingSignOut, titleVisibility: .visible) {
				Button("削除", role: .destructive) { Task { await session.signOut() } }
			} message: {
				Text("サーバーの内容は残ります。まだ送っていない変更は失われます。")
			}
		}
		.onChange(of: session.notifier.opened, initial: true) { _, target in
			guard let target, target.kind == .task else { return }
			path = [target.list]
			session.notifier.opened = nil
		}
	}
}
