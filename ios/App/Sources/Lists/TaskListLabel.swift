import CalDAVSync
import SwiftUI

struct TaskListLabel: View {
	let list: TaskList

	var body: some View {
		Label {
			Text(list.name)
			if list.isMissing { Text("サーバーから消えました。送っていない変更だけを残しています").font(.caption).foregroundStyle(.secondary) }
			else if !list.isWritable { Text("読み取り専用").font(.caption).foregroundStyle(.secondary) }
		} icon: {
			Image(systemName: "list.bullet.circle.fill").foregroundStyle(list.tint)
		}
	}
}
