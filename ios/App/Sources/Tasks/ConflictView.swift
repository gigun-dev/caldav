import CalDAVSync
import SwiftUI

/// 採らなかった方の内容を見せて、選び直せるようにする。
struct ConflictView: View {
	let row: TaskRow
	let model: ListModel
	@Environment(\.dismiss) private var dismiss
	@State private var conflicts: [Conflict] = []

	var body: some View {
		NavigationStack {
			List(conflicts) { conflict in
				Section(conflict.summary.heading) {
					Text(conflict.summary.detail)
					Button(conflict.summary == .deletion ? "削除する" : "この内容に替える", role: conflict.summary == .deletion ? .destructive : nil) { choose(conflict, true) }
					Button("今の内容のままにする") { choose(conflict, false) }
				}
			}
			.navigationTitle(row.title)
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる", role: .close) { dismiss() } } }
			.task { conflicts = await model.conflicts(for: row.href) }
		}
		.presentationDetents([.medium, .large])
	}

	private func choose(_ conflict: Conflict, _ useAlternative: Bool) {
		model.resolve(conflict, useAlternative: useAlternative)
		conflicts.removeAll { $0.id == conflict.id }
		if conflicts.isEmpty { dismiss() }
	}
}

private extension Conflict.Summary {
	var heading: String {
		switch self {
		case .title: "他の端末での題名"
		case .notes: "他の端末でのメモ"
		case .url: "他の端末での URL"
		case .schedule: "他の端末での日時"
		case .deletion: "他の端末で削除"
		case .wholeItem: "他の端末での内容"
		}
	}

	var detail: String {
		switch self {
		case .title(let text), .notes(let text), .url(let text): text.isEmpty ? "(空)" : text
		case .schedule: "期日か繰り返しが違います"
		case .deletion: "この項目は、他の端末で削除されていました"
		case .wholeItem: "項目全体が、他の端末でも変わっていました"
		}
	}
}
