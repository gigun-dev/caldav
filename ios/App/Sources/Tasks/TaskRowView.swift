import CalDAVSync
import SwiftUI

struct TaskRowView: View {
	let row: TaskRow
	@Bindable var model: ListModel
	let tint: Color
	let focus: FocusState<ListModel.Field?>.Binding
	let showConflict: () -> Void
	let showDetails: () -> Void
	let customize: (QuickEditor.Kind) -> Void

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
				HStack(alignment: .firstTextBaseline, spacing: 12) {
					VStack(alignment: .leading, spacing: 2) {
						HStack(alignment: .firstTextBaseline, spacing: 4) {
							if let mark = row.priority.mark { Text(mark).foregroundStyle(tint).accessibilityLabel(row.priority.spoken) }
							TextField("題名", text: $model[title: row.href], prompt: Text(verbatim: ""), axis: .vertical)
								.focused(focus, equals: .title(row.href))
								// 外付けキーボードの Return は、改行の文字ではなくこちらに届く。
								.onSubmit { model.submitTitle(row.href) }
								.foregroundStyle(row.isCompleted ? .secondary : .primary)
								// 縦に伸びる入力欄は、空の間だけ基準線を 1 行上に返し、カーソルが丸より下に出る(iOS 27.3)。
								.alignmentGuide(.firstTextBaseline) { [isEmpty = model[title: row.href].isEmpty] size in
									isEmpty ? UIFont.preferredFont(forTextStyle: .body).ascender : size[.firstTextBaseline]
								}
						}
						if isEditing || !row.notes.isEmpty {
							TextField("メモ", text: $model[notes: row.href], prompt: Text("メモを追加"), axis: .vertical)
								.focused(focus, equals: .notes(row.href))
								.font(.subheadline)
								.foregroundStyle(.secondary)
						}
					}
					if isEditing {
						Button("詳細を編集", systemImage: "info.circle", action: showDetails)
							.labelStyle(.iconOnly).buttonStyle(.plain)
							.disabled(model[title: row.href].allSatisfy(\.isWhitespace))
					}
				}
				if isEditing, let details = model.editing?.details {
					// 回ごとに内容を変えた繰り返しの日時は、ボタンでは変えられないので、文字で出す。
					if let due = row.due, !details.canEditSchedule { DueText(due: due, rule: row.rule, isCompleted: row.isCompleted) }
					QuickBar(details: details, change: { model.change(row.href, $0) }, customize: customize, isLocating: model.isLocating(row.href)) {
						model.locate(row.href) { await Place.current() }
					} stopLocating: {
						model.stopLocating(row.href)
					}
						.padding(.top, 6).padding(.trailing, -10)
				} else {
					if let due = row.due { DueText(due: due, rule: row.rule, isCompleted: row.isCompleted) }
					if let place = row.place { PlaceTag(alert: place) }
				}
				if let refusal = row.refusal {
					Label(refusal.isDeletion ? "サーバーが削除を受け付けませんでした(\(refusal.status))" : "サーバーが受け付けませんでした(\(refusal.status))。内容はこの端末にあります", systemImage: "exclamationmark.triangle")
						.font(.caption).foregroundStyle(.orange)
				}
				if row.hasConflict {
					Button("他の端末と内容が違います", systemImage: "arrow.trianglehead.branch", action: showConflict)
						.font(.caption).buttonStyle(.borderless).foregroundStyle(.orange)
				}
			}
			.disabled(!model.list.isWritable)
		}
		.background {
			if isEditing {
				// 影は行の端で切れるので、行の余白に収まる大きさにする。行の背景に描く案は、reorderable() が行ごとの指定を捨てるので使えない(iOS 27.3)。
				RoundedRectangle(cornerRadius: 24).fill(Color(.secondarySystemGroupedBackground)).shadow(color: .black.opacity(0.15), radius: 2, y: 2)
					.padding(.horizontal, -10).padding(.top, -5).padding(.bottom, -12)
			}
		}
		.padding(.bottom, isEditing ? 11 : 0)
		// 新しい行は、画面に出てからでないと入力欄を選べない。
		.onAppear { if let field = model.focused, field.href == row.href { focus.wrappedValue = field } }
	}
}

/// 期日と繰り返し。期限を過ぎたら赤くするので、開いたままでも 1 分ごとに見直す。
private struct DueText: View {
	let due: Due
	let rule: RepeatRule?
	let isCompleted: Bool

	var body: some View {
		TimelineView(.everyMinute) { context in
			let day = due.text(now: context.date)
			Group {
				if let rule { Text("\(day)  \(Image(systemName: "repeat")) \(rule.text)") } else { Text(day) }
			}
			.font(.subheadline)
			.foregroundStyle(!isCompleted && due.isOverdue(now: context.date) ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
		}
	}
}

/// 場所の通知の札。
private struct PlaceTag: View {
	let alert: PlaceAlert

	var body: some View {
		HStack(spacing: 6) {
			Image(systemName: alert.place == nil ? "car.circle.fill" : "mappin.circle.fill")
				.foregroundStyle(.white, alert.place == nil ? .blue : .red).imageScale(.large).accessibilityHidden(true)
			if let place = alert.place { Text("\(Text("\(alert.label):").bold()) \(place.title)") } else { Text(alert.label).bold() }
		}
		.font(.caption)
		.lineLimit(1)
		.padding(.vertical, 5).padding(.leading, 6).padding(.trailing, 10)
		.background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 8))
		.padding(.top, 2)
	}
}

private extension Priority {
	var mark: String? {
		switch self {
		case .none: nil
		case .low: "!"
		case .medium: "!!"
		case .high: "!!!"
		}
	}

	var spoken: LocalizedStringKey {
		switch self {
		case .none: ""
		case .low: "優先順位: 低"
		case .medium: "優先順位: 中"
		case .high: "優先順位: 高"
		}
	}
}
