import CalDAVSync
import SwiftUI

struct UndoBar: View {
	let undo: ListModel.Undo
	let model: ListModel

	private var message: LocalizedStringKey {
		switch undo {
		case .completion: "完了にしました"
		case .deletion: "削除しました"
		}
	}

	var body: some View {
		HStack {
			Text(message)
			Spacer()
			Button("取り消す") { withAnimation { model.performUndo() } }.bold()
		}
		.padding(.horizontal, 20)
		.padding(.vertical, 14)
		.glassEffect(in: .capsule)
		.padding(.horizontal)
		.padding(.bottom, 8)
		.task(id: model.undoRevision) {
			AccessibilityNotification.Announcement("取り消せます").post()
			do { try await Task.sleep(for: .seconds(6)) } catch { return }
			withAnimation { model.dismissUndo() }
		}
	}
}
