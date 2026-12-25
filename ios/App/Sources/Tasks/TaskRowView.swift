import CalDAVSync
import SwiftUI

struct TaskRowView: View {
	let row: TaskRow
	@Bindable var model: ListModel
	let tint: Color
	let focus: FocusState<ListModel.Field?>.Binding
	let showConflict: () -> Void

	private var isEditing: Bool { model.editing?.href == row.href }

	var body: some View {
		HStack(alignment: .firstTextBaseline, spacing: 12) {
			Button(row.isCompleted ? "未完了に戻す" : "完了にする", systemImage: row.isCompleted ? "largecircle.fill.circle" : "circle") {
				model.toggleCompletion(row.href)
			}
			.labelStyle(.iconOnly)
			.buttonStyle(.plain)
			.font(.title2)
			.foregroundStyle(row.isCompleted ? AnyShapeStyle(tint) : AnyShapeStyle(.tertiary))
			VStack(alignment: .leading, spacing: 2) {
				TextField("題名", text: $model[title: row.href], prompt: Text(verbatim: ""), axis: .vertical)
					.focused(focus, equals: .title(row.href))
					// 外付けキーボードの Return は、改行の文字ではなくこちらに届く。
					.onSubmit { model.submitTitle(row.href) }
					.foregroundStyle(row.isCompleted ? .secondary : .primary)
				if isEditing || !row.notes.isEmpty {
					TextField("メモ", text: $model[notes: row.href], prompt: Text("メモを追加"), axis: .vertical)
						.focused(focus, equals: .notes(row.href))
						.font(.subheadline)
						.foregroundStyle(.secondary)
				}
				if let status = row.rejectedStatus {
					Label("サーバーが受け付けませんでした(\(status))。内容はこの端末にあります", systemImage: "exclamationmark.triangle")
						.font(.caption).foregroundStyle(.orange)
				}
				if row.hasConflict {
					Button("他の端末と内容が違います", systemImage: "arrow.trianglehead.branch", action: showConflict)
						.font(.caption).buttonStyle(.borderless).foregroundStyle(.orange)
				}
			}
			.disabled(!model.list.isWritable)
		}
		// 新しい行は、画面に出てからでないと入力欄を選べない。
		.onAppear { if let field = model.focused, field.href == row.href { focus.wrappedValue = field } }
	}
}
