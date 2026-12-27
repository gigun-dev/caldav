import CalDAVSync
import SwiftUI
import WidgetKit

/// 並べ方と寸法は、純正の「次はこちら」で測った(docs/modeling/22 の 4 節)。
struct UpNextView: View {
	let entry: UpNextEntry
	@Environment(\.widgetFamily) private var family

	var body: some View {
		Group {
			switch entry.content {
			case .events(let upNext, let tints):
				switch family {
				case .systemSmall, .systemMedium: Rows(upNext: upNext, tints: tints, isWide: family == .systemMedium)
				default: Timetable(upNext: upNext, tints: tints, hours: family == .systemLarge ? 4 ... 7 : 8 ... 12)
				}
			case .noAccount: note("アプリを開いて、アカウントを追加してください")
			case .expired: note("アプリを開くと、最新の予定が表示されます")
			}
		}
		// 行の数と時間割の高さが決まっているので、文字の大きさは変えない。
		.dynamicTypeSize(.large)
		.widgetURL(WidgetLink.today)
		.containerBackground(.background, for: .widget)
	}

	private func note(_ text: LocalizedStringKey) -> some View {
		Text(text).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
	}
}

// MARK: 小と中

private struct Rows: View {
	let upNext: UpNext
	let tints: [String: Color]
	let isWide: Bool

	var body: some View {
		GeometryReader { geometry in
			let rows = upNext.rows(left: geometry.size.height - 86, right: isWide ? geometry.size.height - 39 : nil)
			HStack(alignment: .top, spacing: 16) {
				VStack(alignment: .leading, spacing: 0) {
					Today(date: upNext.now).padding(.top, 4).frame(height: 46, alignment: .top)
					if rows.left.isEmpty {
						Text("今日の予定なし").font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 24)
					} else { stack(rows.left).padding(.top, 8) }
				}
				.padding(.top, 18)
				.frame(maxWidth: .infinity, alignment: .leading)
				if isWide { stack(rows.right).padding(.top, 18).frame(maxWidth: .infinity, alignment: .leading) }
			}
			.padding(.horizontal, 18)
		}
	}

	private func stack(_ rows: [UpNext.Row]) -> some View {
		VStack(alignment: .leading, spacing: UpNext.spacing) {
			ForEach(rows.enumerated(), id: \.offset) { index, row in
				content(row).frame(height: row.height).padding(.top, index > 0 && row.isHeading ? UpNext.spacing : 0)
			}
		}
	}

	@ViewBuilder private func content(_ row: UpNext.Row) -> some View {
		switch row {
		case .allDay(let event): AllDayPill(event: event, tint: tints[event.list] ?? .blue, size: 12)
		case .allDays(let events): AllDayCount(events: events, tints: tints, size: 12)
		case .otherAllDays(let events):
			HStack(spacing: 4) {
				Icons(events: events, tints: tints, size: 13)
				Text("その他\(events.count)件の終日の予定").font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
			}
		case .event(let event, let day, let showsLocation): EventRow(event: event, day: day, showsLocation: showsLocation, tint: tints[event.list] ?? .blue)
		case .others(let events): Others(events: events, tints: tints)
		case .heading(let date): Heading(date: date, now: upNext.now)
		}
	}
}

private extension UpNext.Row {
	var isHeading: Bool { if case .heading = self { true } else { false } }
}

private struct EventRow: View {
	let event: EventOccurrence
	let day: DateInterval
	let showsLocation: Bool
	let tint: Color

	var body: some View {
		EventLink(event: event) {
			HStack(spacing: 4) {
				Capsule().fill(tint).frame(width: 2.5).padding(.vertical, 2).widgetAccentable()
				VStack(alignment: .leading, spacing: 0) {
					Text(event.displayTitle).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint.readable(0.4))
					if showsLocation { Text(event.location.replacing("\n", with: " ")).font(.system(size: 11.5)) }
					Text(time).font(.system(size: 11.5)).monospacedDigit()
				}
				.foregroundStyle(tint.readable(0.2))
				Spacer(minLength: 0)
			}
			.lineLimit(1)
			.padding(.horizontal, 2)
			.frame(maxHeight: .infinity)
			.background(tint.opacity(0.08), in: .rect(cornerRadius: 4))
		}
	}

	private var time: String {
		let start = event.start.formatted(.dateTime.hour().minute()), end = event.end.formatted(.dateTime.hour().minute())
		// 日の終わりちょうどに終わるものは、前の日から続くときだけ「終日」になる。
		return switch (event.start < day.start, event.start < day.start ? event.end >= day.end : event.end > day.end) {
		case (true, true): "終日"
		case (true, false): "\(end)に終了"
		case (false, true): start
		case (false, false): event.start == event.end ? start : "\(start)\u{2009}–\u{2009}\(end)"
		}
	}
}

// MARK: 大と特大

private struct Timetable: View {
	let upNext: UpNext
	let tints: [String: Color]
	let hours: ClosedRange<Int>

	var body: some View {
		let columns = upNext.columns(hours: hours), isToday = columns.right.day == upNext.today
		GeometryReader { geometry in
			let width = (geometry.size.width - 36 - 9) / 2
			let left = upNext.today.allDay.isEmpty ? 86.0 : 102, right = isToday ? left : upNext.tomorrow.allDay.isEmpty ? 50 : 71
			let size = CGSize(width: width, height: geometry.size.height)
			ZStack(alignment: .topLeading) {
				Today(date: upNext.now).offset(x: 18, y: 24)
				allDay(upNext.today, width: isToday ? geometry.size.width - 36 - HourGrid.label : width - HourGrid.label).offset(x: 18 + HourGrid.label, y: 66)
				HourGrid(column: columns.left, now: upNext.now, tints: tints, top: left, bottom: isToday && !columns.right.others.isEmpty ? 39 : 26, size: size).offset(x: 18)
				if !isToday {
					Heading(date: upNext.tomorrow.interval.start, now: upNext.now).offset(x: 27 + width + HourGrid.label, y: 18)
					allDay(upNext.tomorrow, width: width - HourGrid.label).offset(x: 27 + width + HourGrid.label, y: 36)
				}
				HourGrid(column: columns.right, now: isToday ? upNext.now : nil, tints: tints, top: right, bottom: columns.right.others.isEmpty ? 26 : 39, size: size).offset(x: 27 + width)
				if !columns.right.others.isEmpty {
					Others(events: columns.right.others, tints: tints).frame(height: 14).offset(x: 27 + width + HourGrid.label + 2, y: geometry.size.height - 32)
				}
			}
		}
	}

	@ViewBuilder private func allDay(_ day: UpNext.Day, width: Double) -> some View {
		Group {
			if day.allDay.count == 1, let event = day.allDay.first { AllDayPill(event: event, tint: tints[event.list] ?? .blue, size: 10.5) }
			else if !day.allDay.isEmpty { AllDayCount(events: day.allDay, tints: tints, size: 10.5) }
		}
		.frame(width: width, height: 17, alignment: .leading)
	}
}

/// 時刻の線と予定。
private struct HourGrid: View {
	static let label = 25.0

	let column: UpNext.Column
	/// 現在時刻の線を引く列だけに渡す。
	let now: Date?
	let tints: [String: Color]
	let top: Double, bottom: Double
	let size: CGSize

	var body: some View {
		let hour = max(1, size.height - top - bottom) / Double(column.hours.count), first = column.hours.lowerBound
		let width = size.width - Self.label
		// 題名と線が重ならない、いちばん低い高さ。
		let blocks = column.blocks(shortest: Int((20 / hour * 60).rounded(.up)))
		ZStack(alignment: .topLeading) {
			ForEach(column.hours.lowerBound ..< column.hours.upperBound + 1, id: \.self) { value in
				HStack(spacing: 2) {
					Text("\(value % 24)時").font(.system(size: 9.5, weight: .medium)).monospacedDigit().foregroundStyle(.secondary).fixedSize().frame(width: Self.label - 2, alignment: .trailing)
					Rectangle().fill(.quaternary).frame(height: 0.5)
				}
				.frame(width: size.width, height: 12)
				.offset(y: top + Double(value - first) * hour - 6)
				.accessibilityHidden(true)
			}
			ForEach(blocks) { block in
				let share = width / Double(block.columns), shift = min(8 * Double(block.depth), share * 0.5)
				let start = Double(block.start - first * 60) / 60 * hour, end = min(Double(block.drawnEnd - first * 60) / 60, Double(column.hours.count)) * hour
				let height = max(0, end - start - 1)
				// 上に重なる予定があれば、文字はその手前までにする。
				let covered = blocks.filter { $0.depth > block.depth && $0.start > block.start && $0.start < block.drawnEnd && (block.column ..< block.column + block.span).contains($0.column) }.map(\.start).min()
				let clear = covered.map { Double($0 - block.start) / 60 * hour - 1 } ?? height
				TimedBlock(event: block.occurrence, day: column.day.interval, tint: tints[block.occurrence.list] ?? .blue, height: clear)
					.frame(width: max(0, share * Double(block.span) - shift - 1), height: height)
					.offset(x: Self.label + share * Double(block.column) + shift, y: top + start + 0.5)
			}
			if let now, let minute {
				HStack(spacing: 0) {
					Circle().fill(.red).frame(width: 5, height: 5)
					Rectangle().fill(.red).frame(height: 1.5)
				}
				.frame(width: size.width, height: 5)
				.offset(y: top + minute / 60 * hour - 2.5)
				.accessibilityLabel("現在時刻 \(now.formatted(.dateTime.hour().minute()))")
			}
		}
		.frame(width: size.width, height: size.height, alignment: .topLeading)
	}

	/// 列の上端から現在時刻までの分。
	private var minute: Double? {
		guard let now else { return nil }
		let parts = Calendar(identifier: .gregorian).dateComponents([.hour, .minute], from: now)
		let minute = ((parts.hour ?? 0) - column.hours.lowerBound) * 60 + (parts.minute ?? 0)
		return minute >= 0 && minute < column.hours.count * 60 ? Double(minute) : nil
	}
}

private struct TimedBlock: View {
	let event: EventOccurrence
	let day: DateInterval
	let tint: Color
	/// 文字を出せる高さ。
	let height: Double

	var body: some View {
		EventLink(event: event) {
			HStack(alignment: .top, spacing: 3) {
				Capsule().fill(tint).frame(width: 2.5).widgetAccentable()
				VStack(alignment: .leading, spacing: 0) {
					Text(event.displayTitle).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(tint.readable(0.4))
						// 時刻の行を残す。
						.lineLimit(max(1, Int((height - 6) / 13) - 1)).layoutPriority(1)
					if height >= 32 { Text(start).font(.system(size: 10.5)).monospacedDigit().lineLimit(1) }
					if height >= 45, !event.location.isEmpty { Text(event.location).font(.system(size: 10.5)).lineLimit(max(1, Int((height - 32) / 13))) }
				}
				.foregroundStyle(tint.readable(0.2))
				Spacer(minLength: 0)
			}
			.padding(.horizontal, 2).padding(.vertical, 3)
			.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
			.background(tint.opacity(0.15), in: .rect(cornerRadius: 3))
			.clipShape(.rect(cornerRadius: 3))
		}
	}

	private var start: String { event.start < day.start ? event.start.formatted(.dateTime.month().day()) : event.start.formatted(.dateTime.hour().minute()) }
}

// MARK: 共通の部品

/// 大きな日の数字と、縦に並べた曜日。
private struct Today: View {
	let date: Date

	var body: some View {
		HStack(spacing: 6) {
			Text(date, format: .verbatim("\(day: .defaultDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
				.font(.system(size: 44, weight: .regular)).tracking(-2).monospacedDigit().frame(height: 34).widgetAccentable()
			Rectangle().fill(.quaternary).frame(width: 0.5, height: 32)
			VStack(spacing: 0) {
				ForEach(Array(date.formatted(.dateTime.weekday(.wide))).enumerated(), id: \.offset) { Text(String($0.element)).font(.system(size: 10, weight: .semibold)).frame(height: 11.5) }
			}
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(date.formatted(.dateTime.month().day().weekday(.wide)))
	}
}

private struct Heading: View {
	let date: Date
	let now: Date

	var body: some View {
		let isTomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now).map { Calendar.current.isDate($0, inSameDayAs: date) } ?? false
		Text(isTomorrow ? "明日" : date.formatted(.dateTime.month().day().weekday(.wide))).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1).frame(height: 12)
	}
}

private struct AllDayPill: View {
	let event: EventOccurrence
	let tint: Color
	let size: Double

	var body: some View {
		EventLink(event: event) {
			HStack(spacing: 4) {
				Icons(events: [event], tints: [event.list: tint], size: size + 3)
				Text(event.displayTitle).font(.system(size: size, weight: .semibold)).foregroundStyle(tint.readable(0.4)).lineLimit(1)
				Spacer(minLength: 0)
			}
			.padding(.leading, 1)
			.frame(maxHeight: .infinity)
			.background(tint.opacity(0.1), in: .capsule)
		}
		.accessibilityLabel("\(event.displayTitle)、終日")
	}
}

private struct AllDayCount: View {
	let events: [EventOccurrence]
	let tints: [String: Color]
	let size: Double

	var body: some View {
		HStack(spacing: 4) {
			Icons(events: events, tints: tints, size: size + 3)
			ViewThatFits(in: .horizontal) {
				Text("\(events.count)件の終日の予定")
				Text("\(events.count)件の終日")
			}
			.font(.system(size: size, weight: .semibold)).lineLimit(1)
		}
		.padding(.leading, 1)
	}
}

/// 終日の予定の丸い印。3 つまで重ねる。
private struct Icons: View {
	let events: [EventOccurrence]
	let tints: [String: Color]
	let size: Double

	var body: some View {
		HStack(spacing: -size * 0.4) {
			ForEach(events.prefix(3)) { event in
				Image(systemName: "calendar").font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(.white)
					.frame(width: size, height: size).background(tints[event.list] ?? .blue, in: .circle).widgetAccentable()
			}
		}
		.accessibilityHidden(true)
	}
}

/// 「その他 N 件の予定」。左の線はカレンダーの色で、3 本まで。
private struct Others: View {
	let events: [EventOccurrence]
	let tints: [String: Color]

	var body: some View {
		let lists = events.map(\.list).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
		HStack(spacing: 2.5) {
			ForEach(lists.prefix(3), id: \.self) { Capsule().fill(tints[$0] ?? .blue).frame(width: 2.5, height: 12).widgetAccentable() }
			Text("その他\(events.count)件の予定").font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 1)
		}
		.padding(.leading, 2)
	}
}

private struct EventLink<Label: View>: View {
	let event: EventOccurrence
	@ViewBuilder let label: Label

	var body: some View {
		if let url = WidgetLink.url(event: event) { Link(destination: url) { label } } else { label }
	}
}
