import CalDAVSync
import SwiftUI

/// 利用者の確認が要る予定。黙っていると、予定が足りないことや、送れていないことに気づけない。
struct EventNoticesView: View {
	let model: CalendarModel
	let syncSoon: () -> Void
	@State private var conflicted: Agenda.Notice?
	@Environment(\.dismiss) private var dismiss

	private func notices(_ matches: (Agenda.Notice.Kind) -> Bool) -> [Agenda.Notice] { model.agenda.notices.filter { matches($0.kind) } }

	var body: some View {
		let conflicts = notices { $0 == .conflict }, incomplete = notices { $0 == .incomplete }
		let rejected = notices { if case .rejected(let refusal) = $0 { !refusal.isDeletion } else { false } }
		let undeleted = notices { if case .rejected(let refusal) = $0 { refusal.isDeletion } else { false } }
		NavigationStack {
			List {
				if !conflicts.isEmpty {
					Section { ForEach(conflicts) { notice in Button(notice.displayTitle) { conflicted = notice } } } footer: {
						Text("他の端末でも変わっていました。選ぶと、もう一方の内容を見られます。")
					}
				}
				if !rejected.isEmpty {
					Section { ForEach(rejected) { Text($0.displayTitle) } } footer: { Text("サーバーが受け付けませんでした。内容はこの端末にあります。") }
				}
				if !undeleted.isEmpty {
					Section { ForEach(undeleted) { Text($0.displayTitle) } } footer: { Text("サーバーが削除を受け付けなかったので、元に戻しました。") }
				}
				if !incomplete.isEmpty {
					Section { ForEach(incomplete) { Text($0.displayTitle) } } footer: {
						Text("この繰り返し方にはまだ対応していないので、最初の回と、個別に変えた回だけを表示しています。")
					}
				}
			}
			.overlay { if model.agenda.notices.isEmpty { Text("確認が必要な予定はありません").foregroundStyle(.secondary) } }
			.navigationTitle("確認が必要な予定")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了", systemImage: "checkmark") { dismiss() } } }
			.sheet(item: $conflicted) { notice in
				ConflictView(title: notice.displayTitle) { await model.conflicts(for: notice.href) } resolve: { conflict, useAlternative in
					Task { try? await model.resolve(conflict, useAlternative: useAlternative); syncSoon() }
				}
			}
		}
	}
}

private extension Agenda.Notice {
	var displayTitle: String { title.isEmpty ? "名称未設定" : title }
}
