import CalDAVSync
import SwiftUI

/// 詳細の上の、題名と日時。
struct EventSummary: View {
	let draft: EventDraft
	let tint: Color

	var body: some View {
		let details = draft.details
		// 行にすると、色の縦棒が行の角の丸みで欠ける。
		Section {} header: {
			HStack(alignment: .top, spacing: 10) {
				Capsule().fill(tint).frame(width: 6)
				VStack(alignment: .leading, spacing: 3) {
					Text(details.title.isEmpty ? "名称未設定" : details.title).font(.title2.bold()).textSelection(.enabled)
					if !details.location.isEmpty { Text(details.location).foregroundStyle(.secondary).textSelection(.enabled) }
					Text(when.first).monospacedDigit()
					Text(when.second).monospacedDigit()
					if draft.isRecurring {
						HStack(spacing: 8) {
							Image(systemName: "repeat").accessibilityHidden(true)
							Text("繰り返し: \(details.rule?.text ?? "カスタム")")
						}
						.foregroundStyle(.secondary)
					}
				}
				Spacer(minLength: 0)
			}
			.fixedSize(horizontal: false, vertical: true)
			.listRowInsets(EdgeInsets())
			.font(.body).foregroundStyle(.primary).textCase(nil)
		}
	}

	private var when: (first: String, second: String) {
		let (start, end) = (draft.details.start.date, draft.details.end.date)
		func day(_ date: Date) -> String { date.formatted(.dateTime.year().month().day().weekday(.wide)) }
		func time(_ date: Date) -> String { date.formatted(.dateTime.hour().minute()) }
		let isOneDay = Calendar.current.isDate(start, inSameDayAs: end)
		return switch (draft.details.isAllDay, isOneDay) {
		case (true, true): (day(start), "終日")
		case (true, false): ("\(day(start))から", "\(day(end))まで")
		case (false, true): (day(start), start == end ? time(start) : "\(time(start))–\(time(end))")
		case (false, false): ("\(day(start)) \(time(start))から", "\(day(end)) \(time(end))まで")
		}
	}
}

/// 前後の時間軸の見本。
struct EventPreview: View {
	let draft: EventDraft
	let blocks: [DaySchedule.Block]
	let tints: [String: Color]

	var body: some View {
		let minute = DayMetrics.minute(draft.details.start.date)
		let shown = blocks.first { $0.id == draft.occurrence?.id }
		let length = min(shown.map { $0.drawnEnd - $0.start } ?? 60, 180)
		// 始まりの 1 時間ほど前から見せる。一日の端では、時間軸の外へはみ出さない。
		let height = CGFloat(length) * DayMetrics.hour / 60 + 90
		let top = min(max(DayMetrics.y(max(minute / 60 * 60 - 60, 0)) - 12, 0), DayMetrics.height - height)
		Section {
			DayTimeline(day: draft.details.start.date, blocks: blocks, tints: tints, selected: draft.occurrence?.id) { _ in }
				.frame(height: DayMetrics.height)
				.offset(y: -top)
				.frame(height: height, alignment: .top)
				.clipped()
				.allowsHitTesting(false)
				.accessibilityElement(children: .ignore)
				.accessibilityHidden(true)
				.listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 12))
		}
	}
}

/// 詳細の下の、メモと URL。
struct EventNotesText: View {
	let details: EventDetails

	var body: some View {
		if !details.notes.isEmpty || !details.url.isEmpty {
			Section("詳細") {
				if !details.notes.isEmpty { Text(details.notes).textSelection(.enabled) }
				if let url = URL(string: details.url), ["http", "https"].contains(url.scheme?.lowercased()) { Link(details.url, destination: url) }
				else if !details.url.isEmpty { Text(details.url).textSelection(.enabled) }
			}
		}
	}
}
