import CalDAVSync
import SwiftUI

struct TaskListsView: View {
	let account: Account
	let showCalendar: () -> Void
	let enterPassword: () -> Void
	@Environment(Session.self) private var session
	@State private var isConfirmingSignOut = false

	var body: some View {
		NavigationStack {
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
				} else {
					ContentUnavailableView("このリストはなくなりました", systemImage: "list.bullet")
				}
			}
			.refreshable { await account.sync() }
			.toolbar {
				ToolbarItem(placement: .bottomBar) { Button("カレンダー", systemImage: "calendar", action: showCalendar) }
				ToolbarSpacer(.flexible, placement: .bottomBar)
				ToolbarOverflowMenu {
					Button("アカウントを削除", systemImage: "trash", role: .destructive) { isConfirmingSignOut = true }
				}
			}
			.confirmationDialog("アカウントをこの端末から削除しますか?", isPresented: $isConfirmingSignOut, titleVisibility: .visible) {
				Button("削除", role: .destructive) { Task { await session.signOut() } }
			} message: {
				Text("サーバーの内容は残ります。まだ送っていない変更は失われます。")
			}
		}
	}
}
