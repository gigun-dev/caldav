import CalDAVSync
import SwiftUI
import WidgetKit

/// 並べ方と行の数は、純正の「リスト」に合わせる(docs/modeling/22)。
struct ListWidgetView: View {
	let entry: ListEntry
	@Environment(\.widgetFamily) private var family

	var body: some View {
		Group {
			switch entry.content {
			case .list(let list): content(list).widgetURL(WidgetLink.url(list: list.href))
			case .noAccount: note("アプリを開いて、アカウントを追加してください")
			case .missing: note("リストがありません。長押しして、リストを選んでください")
			}
		}
		// 行の数は決まっている。これより大きい文字は、行に収まらない。
		.dynamicTypeSize(...DynamicTypeSize.xxLarge)
		.padding(.horizontal, 18)
		.containerBackground(.background, for: .widget)
	}

	@ViewBuilder private func content(_ list: WidgetContent.List) -> some View {
		switch family {
		case .systemSmall:
			VStack(alignment: .leading, spacing: 0) {
				HStack(alignment: .firstTextBaseline) {
					name(list)
					Spacer(minLength: 4)
					count(list, .title2)
				}
				if list.rows.isEmpty {
					Text(list.hasClosed ? "すべてのリマインダー実行済み" : "リマインダーなし").font(.footnote).foregroundStyle(.secondary).padding(.top, 4)
					Spacer(minLength: 0)
				} else { Rows(list: list, limit: 3) }
			}
			.padding(.top, 13).padding(.bottom, 6)
		case .systemMedium:
			HStack(spacing: 14) {
				VStack(alignment: .leading, spacing: 0) {
					ListIcon(color: Color(listColor: list.color))
					Spacer(minLength: 0)
					count(list)
					name(list)
				}
				.frame(width: 90, alignment: .leading).padding(.vertical, 18)
				rows(list, limit: 4).padding(.vertical, 5)
			}
		default:
			VStack(alignment: .leading, spacing: 0) {
				HStack(alignment: .center) {
					VStack(alignment: .leading, spacing: 0) {
						count(list)
						name(list)
					}
					Spacer()
					ListIcon(color: Color(listColor: list.color))
				}
				.padding(.top, 18).padding(.bottom, 6)
				Divider().padding(.vertical, 5)
				rows(list, limit: family == .systemLarge ? 7 : WidgetContent.maxRows)
			}
			.padding(.bottom, 12)
		}
	}

	@ViewBuilder private func rows(_ list: WidgetContent.List, limit: Int) -> some View {
		if list.rows.isEmpty {
			Text(list.hasClosed ? "すべてのリマインダー実行済み" : "リマインダーなし").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
		} else { Rows(list: list, limit: limit) }
	}

	private func name(_ list: WidgetContent.List) -> some View {
		Text(list.name).font(.subheadline).fontDesign(.rounded).fontWeight(.semibold).foregroundStyle(Color(listColor: list.color)).lineLimit(1).widgetAccentable()
	}

	private func count(_ list: WidgetContent.List, _ font: Font = .title) -> some View {
		Text(list.count, format: .number).font(font).fontDesign(.rounded).fontWeight(.bold).lineLimit(1).contentTransition(.numericText())
			.accessibilityLabel("\(list.count)件のリマインダー")
	}

	private func note(_ text: LocalizedStringKey) -> some View {
		Text(text).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
	}
}

private struct Rows: View {
	let list: WidgetContent.List
	let limit: Int

	var body: some View {
		let rows = Array(list.rows.prefix(limit))
		VStack(spacing: 0) {
			ForEach(rows) { row in
				HStack(spacing: 0) {
					if list.isWritable {
						// 題名は含めない。含めると、リストを開くつもりで題名を押しただけで済んでしまう。
						Toggle(isOn: false, intent: CompleteReminder(href: row.href, occurrence: row.occurrence)) { Text(row.title) }
							.toggleStyle(CircleStyle(tint: Color(listColor: list.color)))
					} else {
						CircleMark(isOn: false, tint: .gray)
					}
					Text(row.title).font(.footnote).lineLimit(1)
				}
				.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
			}
			// 少ないときも行の間を広げず、上から詰める。
			ForEach(rows.count ..< max(limit, rows.count), id: \.self) { _ in Color.clear }
		}
	}
}

private struct CircleStyle: ToggleStyle {
	let tint: Color

	func makeBody(configuration: Configuration) -> some View {
		CircleMark(isOn: configuration.isOn, tint: tint)
	}
}

private struct CircleMark: View {
	let isOn: Bool
	let tint: Color

	var body: some View {
		Circle().strokeBorder(isOn ? AnyShapeStyle(tint) : AnyShapeStyle(.tertiary), lineWidth: 1.5)
			.overlay { if isOn { Circle().fill(tint).padding(3.5) } }
			.frame(width: 22, height: 22)
			// 行の高さいっぱいを、押せる範囲にする。
			.frame(width: 32, alignment: .leading).frame(maxHeight: .infinity).contentShape(.rect)
	}
}

private struct ListIcon: View {
	let color: Color

	var body: some View {
		Image(systemName: "list.bullet").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
			.frame(width: 34, height: 34).background(color, in: .circle).widgetAccentable().accessibilityHidden(true)
	}
}
