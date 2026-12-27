import CalDAVSync
import SwiftUI

/// 日付、時刻、時間帯、繰り返しの欄。詳細画面と、編集中の行の「カスタム」で使う。
struct ScheduleFields: View {
	enum Picker { case date, time }

	@Binding var details: TaskDetails
	/// 開いている選択欄。同時に開くのは 1 つだけ。
	@Binding var picker: Picker?
	/// 開いたときの繰り返し。
	let original: RepeatRule?
	/// 期日を決めた時間帯。日付と時刻は、この時間帯で見せる。
	private var timeZone: TimeZone { details.due?.timeZone ?? .current }

	var body: some View {
		Group { fields }.disabled(!details.canEditSchedule).environment(\.calendar, .init(identifier: .gregorian))
	}

	@ViewBuilder private var fields: some View {
		Section {
			header("日付", "calendar", details.due?.ownDayText(now: .now), .date, isOn: hasDate)
			if picker == .date, details.due != nil {
				DatePicker("日付", selection: day, displayedComponents: .date).datePickerStyle(.graphical).environment(\.timeZone, timeZone)
			}
			header("時刻", "clock", details.due?.ownTimeText(), .time, isOn: hasTime)
			if picker == .time, let due = details.due, due.hasTime {
				TimeWheel(date: day, timeZone: timeZone)
				NavigationLink {
					TimeZonePicker(selected: timeZone, date: due.date) { details.setTimeZone($0) }
				} label: {
					LabeledContent { Text(TimeZoneChoice(timeZone, at: due.date).city) } label: { IconRow("時間帯", "globe") }
				}
			}
		} header: { Text("日付と時刻") } footer: {
			if !details.canEditSchedule { Text("回ごとに内容を変えた繰り返しなので、日付と時刻はここでは変えられません。") }
		}
		.listSectionSpacing(details.due == nil ? 20 : 8)
		if details.due != nil {
			Section {
				RepeatFields(rule: $details.rule, original: original, start: details.due?.date ?? .now, timeZone: timeZone,
					presets: RepeatRule.Preset.allCases, isReminder: true)
			}
		}
	}

	/// 値があるときは、タップで選択欄を開閉する。ボタンを Toggle の名札に入れると、VoiceOver が切り替えの名前を読めない。
	private func header(_ title: LocalizedStringKey, _ image: String, _ value: String?, _ kind: Picker, isOn: Binding<Bool>) -> some View {
		HStack {
			Button { picker = picker == kind ? nil : kind } label: {
				IconRow(title, image, value: value).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
			}
			.buttonStyle(.plain)
			.allowsHitTesting(value != nil)
			.accessibilityHidden(value == nil)
			Toggle(title, isOn: isOn).labelsHidden()
		}
	}

	// MARK: 入力欄と値の対応

	private var hasDate: Binding<Bool> {
		Binding { details.due != nil } set: { on in
			details.due = on ? Due(day: .now) : nil
			picker = on ? .date : nil
		}
	}

	private var hasTime: Binding<Bool> {
		Binding { details.due?.hasTime == true } set: { on in
			if on { details.addTime(now: .now) } else { details.removeTime() }
			picker = on ? .time : nil
		}
	}

	private var day: Binding<Date> {
		Binding { details.due?.date ?? .now } set: { details.due?.date = $0 }
	}
}
