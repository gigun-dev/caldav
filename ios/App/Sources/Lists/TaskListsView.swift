import CalDAVSync
import SwiftUI

struct TaskListsView: View {
	let account: Account
	@Environment(Session.self) private var session
	@State private var isEnteringPassword = false
	@State private var isConfirmingSignOut = false

	var body: some View {
		NavigationStack {
			List {
				if account.needsPassword {
					Button("パスワードを入れ直す", systemImage: "key") { isEnteringPassword = true }.foregroundStyle(.red)
				} else if account.isOverdue {
					Label("1 日以上、サーバーに送れていない変更があります", systemImage: "exclamationmark.icloud").foregroundStyle(.orange)
				}
				Section {
					ForEach(account.lists) { list in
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
				ToolbarOverflowMenu {
					Button("アカウントを削除", systemImage: "trash", role: .destructive) { isConfirmingSignOut = true }
				}
			}
			.confirmationDialog("アカウントをこの端末から削除しますか?", isPresented: $isConfirmingSignOut, titleVisibility: .visible) {
				Button("削除", role: .destructive) { Task { await session.signOut() } }
			} message: {
				Text("サーバーの内容は残ります。まだ送っていない変更は失われます。")
			}
			.sheet(isPresented: $isEnteringPassword) { PasswordView(account: account) }
		}
		.task { await account.run() }
		.task { await account.sync() }
	}
}
