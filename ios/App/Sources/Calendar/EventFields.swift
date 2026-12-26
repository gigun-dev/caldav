import CalDAVSync
import SwiftUI

/// 入力画面の、題名、日時、繰り返し、場所。
struct EventFields: View {
	private enum Field: Hashable { case startDay, startTime, endDay, endTime }

	@Binding var draft: EventDraft
	let tint: Color
	/// 開いている選択欄。同時に開くのは 1 つだけ。
	@State private var open: Field?
	@FocusState private var isTitleFocused: Bool

	var body: some View {
		Section {
			HStack(spacing: 10) {
				Capsule().fill(tint).frame(width: 5)
				TextField("タイトル", text: $draft.details.title, axis: .vertical).font(.title3.bold()).focused($isTitleFocused).accessibilityLabel("タイトル")
			}
			.fixedSize(horizontal: false, vertical: true)
			// 新しい予定は、すぐ題名を打てるようにする。
			.onAppear { if draft.isNew { isTitleFocused = true } }
		}
		.listSectionSpacing(12)
		Section {
			row("開始", start, day: .startDay, time: .startTime)
			row("終了", end, day: .endDay, time: .endTime)
			Toggle("終日", isOn: isAllDay)
		}
		if draft.canChangeSeries {
			Section {
				RepeatFields(rule: $draft.details.rule, original: draft.original.rule, start: draft.details.start.date, ruleZone: draft.details.start.timeZone,
					presets: [.daily, .weekly, .biweekly, .monthly, .yearly], isReminder: false)
			}
		}
		Section("位置情報") {
			HStack(spacing: 16) {
				Image(systemName: "location").foregroundStyle(.secondary).frame(width: 28).accessibilityHidden(true)
				TextField("場所", text: $draft.details.location, axis: .vertical).accessibilityLabel("場所")
			}
		}
	}

	private var start: Binding<Date> { Binding { draft.details.start.date } set: { draft.details.setStart($0) } }
	private var end: Binding<Date> { Binding { draft.details.end.date } set: { draft.details.setEnd($0) } }
	private var isAllDay: Binding<Bool> {
		Binding { draft.details.isAllDay } set: {
			open = nil
			draft.details.setAllDay($0, now: .now)
		}
	}

	@ViewBuilder private func row(_ title: LocalizedStringKey, _ date: Binding<Date>, day: Field, time: Field) -> some View {
		let isWrong = day == .endDay && draft.details.endsBeforeStart
		HStack {
			Text(title)
			Spacer()
			pill(date.wrappedValue.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits)), day, isWrong)
			if !draft.details.isAllDay { pill(date.wrappedValue.formatted(.dateTime.hour().minute()), time, isWrong) }
		}
		.accessibilityElement(children: .contain)
		.accessibilityLabel(title)
		if open == day { DatePicker(title, selection: date, displayedComponents: .date).datePickerStyle(.graphical) }
		if open == time { TimeWheel(date: date).accessibilityLabel(title) }
	}

	private func pill(_ text: String, _ field: Field, _ isWrong: Bool) -> some View {
		Button {
			isTitleFocused = false
			withAnimation { open = open == field ? nil : field }
		} label: {
			Text(text).monospacedDigit().strikethrough(isWrong).foregroundStyle(open == field ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
				.padding(.horizontal, 12).padding(.vertical, 6)
				.background(Color(.tertiarySystemFill), in: .capsule)
		}
		.buttonStyle(.plain)
	}
}

/// カレンダーと通知。詳細でも入力画面でも変えられる。
struct EventOptions: View {
	@Binding var details: EventDetails
	let calendars: [TaskList]
	/// 繰り返しの途中の回だけを、別のカレンダーへは移せない。
	let canMove: Bool
	let canEdit: Bool

	var body: some View {
		Section("オプション") {
			Picker(selection: $details.calendar) {
				ForEach(calendars) { calendar in Label { Text(calendar.name) } icon: { Image(uiImage: .dot(calendar.tint)) }.tag(calendar.href) }
			} label: { IconRow("カレンダー", "calendar") }
			.disabled(!canEdit || !canMove)
		}
		.listSectionSpacing(12)
		Section {
			// 1 つ付けると、2 つ目の欄が出る。
			ForEach(0 ..< max(details.alerts.count, min(details.alerts.count + 1, 2)), id: \.self) { index in
				Picker(selection: alert(index)) {
					Text("なし").tag(EventAlert?.none)
					Divider()
					ForEach(choices(index), id: \.self) { Text($0.text(isAllDay: details.isAllDay)).tag(EventAlert?.some($0)) }
				} label: { IconRow(index == 0 ? "通知" : "\(index + 1)番目の通知", "bell") }
			}
			.disabled(!canEdit)
		}
	}

	/// 他のアプリで決めた長さも、選んだままにできる。
	private func choices(_ index: Int) -> [EventAlert] {
		let usual = EventAlert.choices(isAllDay: details.isAllDay)
		guard index < details.alerts.count, !usual.contains(details.alerts[index]) else { return usual }
		return usual + [details.alerts[index]]
	}

	private func alert(_ index: Int) -> Binding<EventAlert?> {
		Binding { index < details.alerts.count ? details.alerts[index] : nil } set: { new in
			var alerts = details.alerts
			if index < alerts.count { alerts.remove(at: index) }
			if let new { alerts.insert(new, at: min(index, alerts.count)) }
			details.alerts = alerts
		}
	}
}

/// 入力画面の、メモと URL。
struct EventNotes: View {
	@Binding var details: EventDetails

	var body: some View {
		Section("詳細") {
			field("text.alignleft") { TextField("メモ", text: $details.notes, axis: .vertical).accessibilityLabel("メモ") }
			field("link") { TextField("URL", text: $details.url).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled() }
		}
	}

	private func field(_ image: String, @ViewBuilder _ content: () -> some View) -> some View {
		HStack(spacing: 16) {
			Image(systemName: image).foregroundStyle(.secondary).frame(width: 28).accessibilityHidden(true)
			content()
		}
	}
}

private extension UIImage {
	/// 選択欄の中では、SwiftUI で付けた色も大きさも使われない。
	static func dot(_ color: Color) -> UIImage {
		UIImage(systemName: "circle.fill", withConfiguration: SymbolConfiguration(pointSize: 9))?.withTintColor(UIColor(color), renderingMode: .alwaysOriginal) ?? UIImage()
	}
}
