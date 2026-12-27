import SwiftUI

extension View {
	/// 変えた内容を ✓ で保存し、✕ なら確かめてから捨てる画面。`NavigationStack` の中に付ける。
	/// 変えていなくても ✓ で `save` を呼ぶ。保存が要るかは呼び出し側が決める。
	/// `keepsEdits` は外に付ける。中に付けると、次の画面へ進んだときに外れる。
	func editBar(_ title: LocalizedStringKey, hasChanges: Bool, canSave: Bool = true, save: @escaping () -> Void) -> some View {
		modifier(EditBar(title: title, hasChanges: hasChanges, canSave: canSave, save: save))
	}
}

private struct EditBar: ViewModifier {
	let title: LocalizedStringKey
	let hasChanges: Bool, canSave: Bool
	let save: () -> Void
	@State private var asksToDiscard = false
	@Environment(\.dismiss) private var dismiss

	func body(content: Content) -> some View {
		content
			.navigationTitle(title)
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("キャンセル", systemImage: "xmark", role: .cancel) { if hasChanges { asksToDiscard = true } else { dismiss() } }
						.confirmationDialog("この変更を破棄してもよろしいですか?", isPresented: $asksToDiscard, titleVisibility: .visible) {
							Button("変更内容を破棄", role: .destructive) { dismiss() }
						}
				}
				ToolbarItem(placement: .confirmationAction) {
					Button("保存", systemImage: "checkmark") {
						save()
						dismiss()
					}
					.disabled(!canSave)
				}
			}
	}
}
