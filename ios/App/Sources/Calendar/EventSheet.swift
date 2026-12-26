import CalDAVSync
import SwiftUI

/// 1 つの予定の詳細と入力。純正と同じく、同じシートの中で入れ替わる。仕様は docs/modeling/20 の 4、5 節。
struct EventSheet: View {
	private let model: CalendarModel
	private let calendars: [TaskList]
	private let tints: [String: Color]
	private let syncSoon: () -> Void
	@State private var draft: EventDraft
	@State private var isEditing: Bool
	/// どの回までを変えるか、選んでもらっている内容。
	/// 選択肢を押したとき、閉じる知らせと押した知らせのどちらが先に届くかは決まっていないので、`draft` とは別に持つ。
	@State private var asked: EventDraft?
	@State private var asksToDelete = false
	@State private var asksToDiscard = false
	@State private var failure: LocalizedStringKey?
	@State private var isSaving = false
	@Environment(\.dismiss) private var dismiss

	init(draft: EventDraft, model: CalendarModel, calendars: [TaskList], tints: [String: Color], syncSoon: @escaping () -> Void) {
		(self.model, self.calendars, self.tints, self.syncSoon) = (model, calendars, tints, syncSoon)
		_draft = State(initialValue: draft)
		_isEditing = State(initialValue: draft.isNew)
	}

	/// 書けないカレンダーの予定は、見るだけにする。
	private var canEdit: Bool { draft.isNew || calendars.contains { $0.href == draft.original.calendar && $0.canHoldNewEvents } }

	var body: some View {
		NavigationStack {
			Form {
				if isEditing {
					EventFields(draft: $draft, tint: tint)
					EventOptions(details: $draft.details, calendars: choices, canMove: draft.canChangeSeries, canEdit: true)
					EventNotes(details: $draft.details)
				} else {
					EventSummary(draft: draft, tint: tint)
					if !draft.details.isAllDay {
						EventPreview(draft: draft, blocks: model.agenda.days[Calendar.current.startOfDay(for: draft.details.start.date)]?.timed ?? [], tints: tints)
					}
					EventOptions(details: $draft.details, calendars: choices, canMove: draft.canChangeSeries, canEdit: canEdit)
					EventNotesText(details: draft.details)
				}
				if !draft.isNew, canEdit { deleteButton }
			}
			.contentMargins(.top, 8, for: .scrollContent)
			.environment(\.calendar, .init(identifier: .gregorian))
			.navigationTitle(!isEditing ? "" : draft.isNew ? "新規予定" : "予定を編集")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { toolbar }
			.disabled(isSaving)
			// 詳細のままカレンダーや通知を変えたら、その場で保存する。
			.onChange(of: draft.details) { if !isEditing, draft.hasChanges { save() } }
			.alert("予定を保存できません", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {} message: { if let failure { Text(failure) } }
		}
		.interactiveDismissDisabled(draft.hasChanges)
	}

	private var tint: Color { tints[draft.details.calendar] ?? .blue }
	private var choices: [TaskList] { calendars.filter { $0.canHoldNewEvents || $0.href == draft.original.calendar } }

	@ToolbarContentBuilder private var toolbar: some ToolbarContent {
		ToolbarItem(placement: .cancellationAction) {
			Button(isEditing ? "キャンセル" : "閉じる", systemImage: "xmark", role: .cancel) {
				if draft.hasChanges { asksToDiscard = true } else { leaveEditing() }
			}
			.confirmationDialog(draft.isNew ? "この新規予定を破棄してもよろしいですか?" : "この変更を破棄してもよろしいですか?", isPresented: $asksToDiscard, titleVisibility: .visible) {
				Button("変更内容を破棄", role: .destructive, action: leaveEditing)
			}
		}
		if isEditing {
			ToolbarItem(placement: .confirmationAction) {
				Button("保存", systemImage: "checkmark", action: save)
					.disabled(draft.details.hasBlankTitle || !draft.hasChanges)
					.confirmationDialog("繰り返しの予定を保存", isPresented: saveQuestion(true)) { saveChoices }
			}
		} else if canEdit {
			ToolbarItem(placement: .topBarTrailing) {
				Button("編集") { isEditing = true }
					.confirmationDialog("繰り返しの予定を保存", isPresented: saveQuestion(false)) { saveChoices }
			}
		}
	}

	/// 詳細で変えたときにやめたら、見た目も元へ戻す。入力画面では、入力を残す。
	private func saveQuestion(_ editing: Bool) -> Binding<Bool> {
		Binding { asked != nil && isEditing == editing } set: { shown in
			guard !shown else { return }
			asked = nil
			if !editing, !isSaving { draft.details = draft.original }
		}
	}

	@ViewBuilder private var saveChoices: some View {
		if let asked {
			ForEach(asked.saveScopes, id: \.self) { scope in Button(scope == .this ? "この予定のみ保存" : "今後の予定も保存") { save(asked, scope) } }
		}
		Button("キャンセル", role: .cancel) {}
	}

	private var deleteButton: some View {
		Section {
			Button("予定を削除", role: .destructive) { asksToDelete = true }.frame(maxWidth: .infinity)
				.confirmationDialog(draft.isRecurring ? "この予定を削除してもよろしいですか? これは繰り返しの予定です。" : "この予定を削除してもよろしいですか?", isPresented: $asksToDelete, titleVisibility: .visible) {
					if draft.deleteScopes.isEmpty { Button("予定を削除", role: .destructive) { delete(.following) } }
					ForEach(draft.deleteScopes, id: \.self) { scope in
						Button(scope == .this ? "この予定のみを削除" : "今後のすべての予定を削除", role: .destructive) { delete(scope) }
					}
				}
		}
	}

	private func leaveEditing() {
		guard isEditing, !draft.isNew else { return dismiss() }
		isEditing = false
		draft.details = draft.original
	}

	private func save() {
		if draft.details.endsBeforeStart { failure = "開始日は終了日より前でなければなりません。" }
		else if draft.saveScopes.isEmpty { save(draft, .following) }
		else { asked = draft }
	}

	private func save(_ draft: EventDraft, _ scope: EventScope) {
		perform {
			let saved = try await model.save(draft, scope)
			guard !draft.isNew, let saved else { return dismiss() }
			isEditing = false
			self.draft = saved
		}
	}

	private func delete(_ scope: EventScope) {
		perform {
			try await model.delete(draft, scope)
			dismiss()
		}
	}

	private func perform(_ action: @escaping () async throws -> Void) {
		isSaving = true
		Task {
			do { try await action(); syncSoon() } catch { failure = "この端末に保存できませんでした。空き容量を確かめてください。" }
			isSaving = false
		}
	}
}
