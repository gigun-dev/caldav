import CalDAVSync
import SwiftUI
import WidgetKit

// カレンダーのウィジェットに共通の部品。

extension UpNext.Row {
	var isHeading: Bool { if case .heading = self { true } else { false } }
}

/// 予定を出せないときの案内。
struct WidgetNote: View {
	let content: UpNextEntry.Content

	var body: some View {
		Text(text).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
	}

	private var text: LocalizedStringKey {
		if case .expired = content { "アプリを開くと、最新の予定が表示されます" } else { "アプリを開いて、アカウントを追加してください" }
	}
}

struct Heading: View {
	let date: Date
	let now: Date
	var size = 10.0

	var body: some View {
		let isTomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now).map { Calendar.current.isDate($0, inSameDayAs: date) } ?? false
		Text(isTomorrow ? "明日" : date.formatted(.dateTime.month().day().weekday(.wide))).font(.system(size: size, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1).frame(height: size + 2)
	}
}

struct AllDayPill: View {
	let event: EventOccurrence
	let tint: Color
	let size: Double
	var showsTime = false

	var body: some View {
		EventLink(event: event) {
			HStack(spacing: 4) {
				Icons(events: [event], tints: [event.list: tint], size: size + 3)
				Text(event.displayTitle).font(.system(size: size, weight: .semibold)).foregroundStyle(tint.readable(0.4)).lineLimit(1)
				Spacer(minLength: 0)
				if showsTime { Text("終日").font(.system(size: size)).foregroundStyle(tint.readable(0.4)).padding(.trailing, 6) }
			}
			.padding(.leading, showsTime ? 5 : 1)
			.frame(maxHeight: .infinity)
			.background(tint.opacity(0.1), in: .capsule)
		}
		.accessibilityLabel("\(event.displayTitle)、終日")
	}
}

struct AllDayCount: View {
	let events: [EventOccurrence]
	let tints: [String: Color]
	let size: Double
	var text: String?

	var body: some View {
		HStack(spacing: 4) {
			Icons(events: events, tints: tints, size: size + 3)
			ViewThatFits(in: .horizontal) {
				Text(text ?? "\(events.count)件の終日の予定")
				Text("\(events.count)件の終日")
			}
			.font(.system(size: size, weight: .semibold)).lineLimit(1)
		}
		.padding(.leading, 1)
	}
}

/// 終日の予定の丸い印。3 つまで重ねる。
struct Icons: View {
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
struct Others: View {
	let events: [EventOccurrence]
	let tints: [String: Color]
	var size = 10.5

	var body: some View {
		let lists = events.map(\.list).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
		HStack(spacing: 2.5) {
			ForEach(lists.prefix(3), id: \.self) { Capsule().fill(tints[$0] ?? .blue).frame(width: 2.5, height: 12).widgetAccentable() }
			Text("その他\(events.count)件の予定").font(.system(size: size)).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 1)
		}
		.padding(.leading, 2)
	}
}

struct EventLink<Label: View>: View {
	let event: EventOccurrence
	@ViewBuilder let label: Label

	var body: some View {
		if let url = WidgetLink.url(event: event) { Link(destination: url) { label } } else { label }
	}
}
