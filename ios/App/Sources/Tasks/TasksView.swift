import CalDAVSync
import SwiftUI

/// 1 つのリスト。仕様は docs/modeling/16。
struct TasksView: View {
	private let account: Account
	private let list: TaskList
	@State private var model: ListModel
	@State private var conflicted: TaskRow?
	@State private var detailed: TaskRow?
	@FocusState private var focus: ListModel.Field?
	private let refresh: () async -> Void
	/// ここに書き始めてほしいリスト。始めたら nil に戻す。
	@Binding private var adding: String?

	init(account: Account, list: TaskList, adding: Binding<String?>) {
		_adding = adding
		(self.account, self.list) = (account, list)
		refresh = { await account.sync() }
		_model = State(initialValue: ListModel(list: list, store: account.store) { account.syncSoon() })
	}

	var body: some View {
		List {
			ForEach(model.rows) { row in
				TaskRowView(row: row, model: model, tint: list.tint, focus: $focus) {
					// 先に確定する。後から確定すると、選んだ内容を書きかけで上書きする。
					model.focus(nil)
					conflicted = row
				} showDetails: {
					// 書きかけも含めた内容で開く。
					model.focus(nil)
					detailed = model.rows.first { $0.href == row.href }
				}
					.swipeActions(edge: .trailing, allowsFullSwipe: true) {
						Button("削除", systemImage: "trash", role: .destructive) { withAnimation { model.delete(row.href) } }
					}
			}
			.reorderable()
			// reorderable() は、内側の行に付けた指定を捨てる。
			.listRowInsets(.vertical, 6)
			.listRowSeparator(.hidden)
			Button { model.addAtEnd() } label: {
				Color.clear.frame(minHeight: 320).contentShape(.rect)
			}
			.buttonStyle(.plain)
			.listRowSeparator(.hidden)
			.accessibilityHidden(true)
		}
		.reorderContainer(for: TaskRow.self) { change in
			guard let moved = change.sources.first, change.destination.position != .before(moved) else { return }
			let others = model.rows.map(\.href).filter { $0 != moved }
			let index = switch change.destination.position {
			case .before(let next): others.firstIndex(of: next) ?? others.endIndex
			case .end: others.endIndex
			}
			model.move(moved, after: index > 0 ? others[index - 1] : nil)
		}
		.listStyle(.plain)
		.animation(.default, value: model.rows.map(\.href))
		.scrollDismissesKeyboard(.interactively)
		.overlay {
			if model.isLoaded, model.rows.isEmpty { Text("リマインダーなし").foregroundStyle(.secondary).allowsHitTesting(false) }
		}
		.navigationTitle(list.name)
		.navigationBarTitleDisplayMode(.large)
		.refreshable { await refresh() }
		.toolbar {
			if model.editing != nil {
				ToolbarItem(placement: .confirmationAction) { Button("完了", systemImage: "checkmark") { model.focus(nil) } }
			}
			ToolbarItem(placement: .largeTitle) {
				Text(list.name).font(.largeTitle.bold()).foregroundStyle(list.tint).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 11)
			}
			// 編集中も外さない。普段はキーボードに隠れるうえ、「完了」と同時に出し入れすると、
			// UIKit のアニメーションが終わらない扱いになることがある(iOS 27.3)。
			if list.isWritable {
				ToolbarSpacer(.flexible, placement: .bottomBar)
				ToolbarItem(placement: .bottomBar) {
					Button("新規リマインダー", systemImage: "plus") { model.addAtEnd() }.buttonStyle(.glassProminent).tint(list.tint)
				}
			}
		}
		.safeAreaInset(edge: .bottom) {
			if let undo = model.undo { UndoBar(undo: undo, model: model) }
		}
		.background {
			// 入力欄の中では、文字の取り消しが先に受け取る。
			Button("取り消す") { withAnimation { model.performUndo() } }.keyboardShortcut("z").hidden()
		}
		.onChange(of: focus) { old, new in
			// 次の行へ移った後に、前の入力欄が外れた知らせが届くことがある(onSubmit など)。移った先を閉じない。
			if new == nil, old != model.focused { return }
			if new != model.focused { model.focus(new) }
		}
		.onChange(of: model.focused) { if focus != model.focused { focus = model.focused } }
		.onChange(of: list) { model.update(list) }
		.onChange(of: model.isLoaded && adding == list.href, initial: true) { _, isReady in
			guard isReady else { return }
			(adding, conflicted, detailed) = (nil, nil, nil)
			model.startNew()
		}
		.onDisappear { model.focus(nil) }
		.task { await model.run() }
		.sheet(item: $conflicted) { row in ConflictView(title: row.title) { await model.conflicts(for: row.href) } resolve: { model.resolve($0, useAlternative: $1) } }
		.sheet(item: $detailed) { row in TaskDetailView(row: row, list: list, lists: account.lists.filter(\.canHoldNewTasks)) { model.save($0, for: row, in: $1.href) } }
		.alert(model.problem == .notSaved ? "保存できませんでした" : "この繰り返しは完了にできません", isPresented: $model.hasProblem) {} message: {
			Text(model.problem == .notSaved ? "端末の空き容量を確かめてください。" : "次の回の日付を決められません。")
		}
	}
}

extension TaskList {
	var canHoldNewTasks: Bool { holdsTasks && isWritable && !isMissing }
}

private extension ListModel {
	var hasProblem: Bool {
		get { problem != nil }
		set { if !newValue { problem = nil } }
	}
}
