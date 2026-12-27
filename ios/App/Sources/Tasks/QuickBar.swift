import CalDAVSync
import SwiftUI

/// 編集中の行の下に出る、日付・時刻・繰り返し・場所のボタン。仕様は docs/modeling/16。
struct QuickBar: View {
	let details: TaskDetails
	let change: (@escaping (inout TaskDetails) -> Void) -> Void
	let customize: (QuickEditor.Kind) -> Void
	let isLocating: Bool
	let locate: () -> Void
	let stopLocating: () -> Void
	private let known = KnownPlaces()

	var body: some View {
		ScrollView(.horizontal) {
			HStack(spacing: 8) {
				if details.canEditSchedule {
					day
					if details.due != nil {
						time
						repeats
					}
				}
				place
			}
			.menuStyle(.button)
			.buttonStyle(.plain)
		}
		.contentMargins(.trailing, 10, for: .scrollContent)
		.scrollIndicators(.hidden)
		.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
	}

	private var day: some View {
		let choices = DueDay.choices(now: .now), selected = details.due.flatMap { due in choices.firstIndex { $0.matches(due) } }
		return Menu {
			option("なし", isOn: details.due == nil) { $0.due = nil }
			Divider()
			ForEach(choices.indices, id: \.self) { i in
				// 開いたまま日をまたいでも、押したときの「今日」にする。
				option(choices[i].title, "\(choices[i].number()).calendar", isOn: selected == i) { $0.setDay(DueDay.choices(now: .now)[i]) }
			}
			custom(.date)
		} label: { chip("calendar", details.due?.ownDayText(now: .now)) }
			.accessibilityLabel("日付").accessibilityValue(details.due?.ownDayText(now: .now) ?? "")
	}

	private var time: some View {
		Menu {
			option("なし", isOn: details.due?.hasTime != true) { $0.removeTime() }
			Divider()
			ForEach(DueTime.allCases, id: \.self) { time in
				option(time.title, "clock", detail: time.name, isOn: details.due.map(time.matches) ?? false) { $0.setTime(time) }
			}
			custom(.time)
		} label: { chip("clock", details.due?.ownTimeText()) }
			.accessibilityLabel("時刻").accessibilityValue(details.due?.ownTimeText() ?? "")
	}

	private var repeats: some View {
		let preset = details.rule?.preset.flatMap { RepeatRule.Preset.quick.contains($0) ? $0 : nil }
		return Menu {
			option("しない", isOn: details.rule == nil) { $0.rule = nil }
			Divider()
			ForEach(RepeatRule.Preset.quick, id: \.self) { choice in
				option(RepeatRule(choice).text, isOn: preset == choice) { $0.rule = RepeatRule(choice, end: $0.rule?.end ?? .never) }
			}
			Divider()
			Toggle("カスタム", isOn: Binding { details.rule != nil && preset == nil } set: { _ in customize(.repeats) })
		} label: { chip("repeat", details.rule?.text) }
			.accessibilityLabel("繰り返し").accessibilityValue(details.rule?.text ?? "")
	}

	private var place: some View {
		let name = details.place.map { $0.place?.title ?? $0.label }
		let chosen = details.place?.isLeaving == false ? known.kind(of: details.place?.place) : nil
		return Menu {
			placeOption("なし", isOn: details.place == nil, nil)
			Divider()
			Button("現在地", systemImage: "location.fill", action: locate)
			ForEach(known.registered, id: \.kind) { kind, place in placeOption(kind.name + "到着時", kind.image, isOn: chosen == kind, .arrive(place)) }
			placeOption("乗車時", "car.fill", isOn: details.place == .enterCar, .enterCar)
			placeOption("降車時", "car.fill", isOn: details.place == .leaveCar, .leaveCar)
			Button("カスタム", systemImage: "ellipsis") {
				stopLocating()
				customize(.place)
			}
		} label: { chip(name == nil ? "location" : "location.fill", name, isBusy: isLocating) }
			.accessibilityLabel("場所").accessibilityValue(name ?? "")
	}

	private func option(_ title: String, _ image: String? = nil, detail: String? = nil, isOn: Bool, _ edit: @escaping (inout TaskDetails) -> Void) -> some View {
		Toggle(isOn: Binding { isOn } set: { _ in change(edit) }) {
			if let image { Label(title, systemImage: image) } else { Text(title) }
			if let detail { Text(detail) }
		}
	}

	private func placeOption(_ title: String, _ image: String? = nil, isOn: Bool, _ alert: PlaceAlert?) -> some View {
		Toggle(isOn: Binding { isOn } set: { _ in
			stopLocating()
			change { $0.place = alert }
		}) {
			if let image { Label(title, systemImage: image) } else { Text(title) }
		}
	}

	private func custom(_ kind: QuickEditor.Kind) -> some View { Button("カスタム", systemImage: "ellipsis") { customize(kind) } }

	private func chip(_ image: String, _ value: String?, isBusy: Bool = false) -> some View {
		HStack(spacing: 6) {
			if isBusy { ProgressView().controlSize(.small) } else { Image(systemName: image) }
			if let value { Text(value).lineLimit(1) }
		}
		.font(.subheadline)
		.foregroundStyle(value == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
		.padding(.horizontal, value == nil ? 0 : 10)
		.frame(minWidth: 36, minHeight: 36)
		.background(Color(.tertiarySystemFill), in: .capsule)
		.contentShape(.capsule)
	}
}

/// ボタンの「カスタム」で開く画面。
struct QuickEditor: View {
	enum Kind { case date, time, repeats, place }

	private let kind: Kind
	private let original: TaskDetails
	private let save: (TaskDetails) -> Void
	@State private var details: TaskDetails
	@State private var picker: ScheduleFields.Picker?

	init(kind: Kind, details: TaskDetails, save: @escaping (TaskDetails) -> Void) {
		(self.kind, original, self.save) = (kind, details, save)
		var details = details
		switch kind {
		case .date: if details.due == nil { details.due = Due(day: .now) }
		case .time: if details.due?.hasTime != true { details.addTime(now: .now) }
		case .repeats: if details.rule == nil { details.rule = RepeatRule(.daily) }
		case .place: break
		}
		_details = State(initialValue: details)
		_picker = State(initialValue: kind == .time ? .time : .date)
	}

	var body: some View {
		if kind == .repeats {
			RepeatEditor(rule: details.rule ?? RepeatRule(.daily), start: .init(details.due?.date ?? .now, timeZone: details.due?.timeZone ?? .current), isReminder: true) {
				details.rule = $0
			}
			// 選ぶたびに保存すると、前に選んだものとの競合になる。純正と同じく、払って閉じても決まる。
			.onDisappear(perform: finish)
		} else {
			NavigationStack {
				Group {
					if kind == .place {
						PlacePicker(alert: $details.place)
					} else {
						Form { ScheduleFields(details: $details, picker: $picker, original: original.rule) }
							.animation(.default, value: picker)
							.animation(.default, value: details.due?.hasTime)
					}
				}
				.editBar(kind == .place ? "場所" : "日付と時刻", hasChanges: details != original, canSave: kind != .place || details.place != nil, save: finish)
			}
			.keepsEdits(details != original)
		}
	}

	/// 題名のない新しい行は一覧から外れているので、何も変えていなくても保存する。
	private func finish() { if details != original || original.hasBlankTitle { save(details) } }
}
