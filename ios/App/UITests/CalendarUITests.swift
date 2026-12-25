import XCTest

/// docs/modeling/20 の日の画面を、アプリとサーバーを通して確かめる。
@MainActor
final class CalendarUITests: XCTestCase {
	private let app = XCUIApplication()
	private let server = TestServer()

	override func setUp() async throws {
		continueAfterFailure = false
		try await server.setEvents([("Early", "0900", "1000"), ("Side", "0930", "1030"), ("Late", "1500", "1600")])
		app.launch()
		app.signIn(to: server)
		app.show(.calendar)
	}

	private func events(_ title: String) -> XCUIElementQuery {
		app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title + "、"))
	}
	private func event(_ title: String) -> XCUIElement { events(title).firstMatch }
	/// 選んでいる日。
	private var selectedDay: String { app.buttons.matching(NSPredicate(format: "selected == true AND label CONTAINS '曜日'")).firstMatch.label }
	private func label(_ days: Int) -> String {
		Date(timeIntervalSinceNow: Double(days) * 86400).formatted(.dateTime.month().day().weekday(.wide).locale(Locale(identifier: "ja_JP")))
	}
	private func expectDay(_ days: Int, file: StaticString = #filePath, line: UInt = #line) {
		let day = app.buttons[label(days)].firstMatch
		XCTAssert(day.wait(for: \.isSelected, toEqual: true, timeout: 5), "選んでいる日: \(selectedDay)", file: file, line: line)
		// 選んだ週が、上の帯に見えていること。隣の週も先に作るので、要素があるだけでは足りない。
		let window = app.frame
		let shown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in window.contains(day.frame) }, object: nil)
		XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 5), .completed, "\(day.frame)", file: file, line: line)
	}

	/// 隣の日も先に作るので、要素があるかではなく、画面の中にあるかを見る。
	private func expectOnScreen(_ title: String, _ expected: Bool, file: StaticString = #filePath, line: UInt = #line) {
		let window = app.frame
		let matches = XCTNSPredicateExpectation(predicate: NSPredicate { [found = events(title)] _, _ in found.allElementsBoundByIndex.contains { window.contains($0.frame) } == expected }, object: nil)
		XCTAssertEqual(XCTWaiter().wait(for: [matches], timeout: 6), .completed, file: file, line: line)
	}

	func test今日の予定が重なりを分けて並ぶ() {
		XCTAssert(event("Early").waitForExistence(timeout: 10))
		let (early, side) = (event("Early").frame, event("Side").frame)
		XCTAssertLessThanOrEqual(early.maxX, side.minX + 1)
		XCTAssertEqual(side.minY - early.minY, 25, accuracy: 1)
		// 予定が時刻の線に合っていること。
		XCTAssertEqual(app.staticTexts["9:00"].firstMatch.frame.midY, early.minY, accuracy: 2)
		XCTAssertEqual(app.staticTexts["12:00"].firstMatch.frame.midY - early.minY, 150, accuracy: 2)
		XCTAssertEqual(event("Late").frame.minY - early.minY, 300, accuracy: 1)
	}

	func test左右に送ると日が変わり今日で戻る() {
		XCTAssert(event("Early").waitForExistence(timeout: 10))
		app.swipeLeft()
		expectDay(1)
		expectOnScreen("Early", true)
		app.swipeLeft()
		expectDay(2)
		expectOnScreen("Early", false)
		app.buttons["今日"].firstMatch.tap()
		expectDay(0)
		expectOnScreen("Early", true)
	}

	func test週を送ると同じ曜日へ移り日を押すと選ぶ() {
		expectDay(0)
		app.buttons[label(0)].firstMatch.swipeLeft()
		expectDay(7)
		// 日の画面も一緒に移る。今日と明日だけの予定は、もう見えない。
		expectOnScreen("Early", false)
		// 週をまたいで戻るとき、上の帯も付いてくること。
		app.buttons["今日"].firstMatch.tap()
		expectDay(0)
		expectOnScreen("Early", true)
		let weekday = Calendar(identifier: .gregorian).component(.weekday, from: .now)
		let other = weekday == 1 ? 1 : -1
		app.buttons[label(other)].firstMatch.tap()
		expectDay(other)
	}

	func testカレンダーを隠すと予定が消える() {
		XCTAssert(event("Early").waitForExistence(timeout: 10))
		func toggle() {
			app.buttons["カレンダー"].firstMatch.tap()
			let calendar = app.cells.buttons.firstMatch
			XCTAssert(calendar.waitForExistence(timeout: 5))
			calendar.tap()
			app.buttons["完了"].firstMatch.tap()
		}
		toggle()
		XCTAssert(event("Early").waitForNonExistence(timeout: 5))
		toggle()
		XCTAssert(event("Early").waitForExistence(timeout: 5))
	}

	func testほかの端末の変更が開き直すと映る() async throws {
		XCTAssert(event("Early").waitForExistence(timeout: 10))
		XCUIDevice.shared.press(.home)
		try await server.setEvents([("New", "1100", "1200")])
		app.activate()
		XCTAssert(event("New").waitForExistence(timeout: 10))
		XCTAssertFalse(event("Early").exists)
	}

	private var back: XCUIElement { app.navigationBars.buttons["戻る"].firstMatch }
	private func expectTitle(_ month: Date, file: StaticString = #filePath, line: UInt = #line) {
		let format = Date.FormatStyle.dateTime.locale(Locale(identifier: "ja_JP"))
		let title = "\(month.formatted(format.year()))、\(month.formatted(format.month(.wide)))"
		XCTAssert(app.navigationBars.descendants(matching: .any)[title].firstMatch.waitForExistence(timeout: 5), title, file: file, line: line)
	}

	func test月の日を押すとその日が開き戻ると月が見える() {
		XCTAssert(event("Early").waitForExistence(timeout: 10))
		back.tap()
		expectTitle(.now)
		let today = app.buttons[label(0)].firstMatch
		XCTAssert(today.wait(for: \.isHittable, toEqual: true, timeout: 5))
		XCTAssertEqual(today.value as? String, "Early、Side、Late")
		let other = Calendar.current.component(.day, from: .now) > 1 ? -1 : 1
		app.buttons[label(other)].firstMatch.tap()
		XCTAssert(back.waitForExistence(timeout: 5))
		expectDay(other)
		// 右へ送ると前の日へ移る。戻る操作と取り違えて、月の画面に出ないこと。
		app.swipeRight()
		expectDay(other - 1)
		XCTAssert(back.exists)
	}

	func test月を送ると離れた月の予定も見え今日で戻る() async throws {
		XCTAssert(event("Early").waitForExistence(timeout: 10))
		XCUIDevice.shared.press(.home)
		try await server.setEvents([("Weekly", "0900", "1000")], repeating: "FREQ=WEEKLY")
		app.activate()
		XCTAssert(event("Weekly").waitForExistence(timeout: 10))
		back.tap()
		expectTitle(.now)
		let today = app.buttons[label(0)].firstMatch, top = today.frame.minY
		for _ in 0 ..< 6 { app.swipeUp(velocity: .fast) }
		XCTAssertFalse(today.exists && today.isHittable)
		// 先に読んだ範囲の外の月にも、予定が出ること。
		let ahead = app.buttons.matching(NSPredicate(format: "label CONTAINS '曜日' AND value BEGINSWITH 'Weekly'")).firstMatch
		XCTAssert(ahead.waitForExistence(timeout: 10))
		app.buttons["今日"].firstMatch.tap()
		expectTitle(.now)
		XCTAssert(today.wait(for: \.isHittable, toEqual: true, timeout: 5))
		let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in abs(today.frame.minY - top) < 2 }, object: nil)
		XCTAssertEqual(XCTWaiter().wait(for: [settled], timeout: 5), .completed, "\(today.frame.minY) \(top)")
	}
}
