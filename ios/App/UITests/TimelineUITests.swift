import XCTest

/// 時間軸で予定を直接動かす操作(docs/modeling/20 の 4 節)を、アプリとサーバーを通して確かめる。
@MainActor
final class TimelineUITests: XCTestCase {
	private let app = XCUIApplication()
	private let server = TestServer()

	private func start(repeating rule: String) async throws {
		continueAfterFailure = false
		try await server.setEvents([("Early", "0900", "1000")], repeating: rule)
		app.launchQuietly()
		app.signIn(to: server)
		app.show(.calendar)
		XCTAssert(early.waitForExistence(timeout: 10))
		app.showMorning()
	}

	private var early: XCUIElement { app.events("Early").firstMatch }
	private func point(_ element: XCUIElement, _ dx: CGFloat = 0, _ dy: CGFloat = 0) -> XCUICoordinate {
		element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: dx, dy: dy))
	}
	private func drag(from start: XCUICoordinate, _ dx: CGFloat, _ dy: CGFloat, after hold: TimeInterval = 0.8, stay: TimeInterval = 0.3) {
		start.press(forDuration: hold, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)), withVelocity: .slow, thenHoldForDuration: stay)
	}
	private func expect(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
		let found = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
		XCTAssert(found.waitForExistence(timeout: 5), label, file: file, line: line)
	}
	private func expectOnServer(_ message: String, file: StaticString = #filePath, line: UInt = #line, _ matches: ([String]) -> Bool) async throws {
		try await app.wait(for: server, message, file: file, line: line, matches)
	}

	func test長押しで動かしつまみで長さを変えて消す() async throws {
		try await start(repeating: "FREQ=DAILY;COUNT=1")
		drag(from: point(early), 0, 50)
		if app.buttons["この予定のみ保存"].waitForExistence(timeout: 2) { app.buttons["この予定のみ保存"].firstMatch.tap() }
		expect("Early、10:00から11:00まで")
		// 選んだままなので、つまみは長押しなしで動く。左下が終わり。
		let end = early.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 1)).withOffset(CGVector(dx: 16, dy: 0))
		drag(from: end, 0, 25, after: 0.05)
		if app.buttons["この予定のみ保存"].waitForExistence(timeout: 2) { app.buttons["この予定のみ保存"].firstMatch.tap() }
		expect("Early、10:00から11:30まで")
		try await expectOnServer("動かした日時") { $0.count == 1 && $0[0].contains("T100000") && $0[0].contains("T113000") }
		// 長く押しても、後ろの時間軸の長押しにはならない。
		app.buttons["削除"].firstMatch.press(forDuration: 0.8)
		app.buttons["この予定のみを削除"].firstMatch.tap()
		XCTAssert(early.waitForNonExistence(timeout: 5))
		try await expectOnServer("消える") { $0.isEmpty }
	}

	func test繰り返しはどの回までかを選びやめると戻る() async throws {
		try await start(repeating: "FREQ=DAILY;COUNT=5")
		drag(from: point(early), 0, 100)
		XCTAssert(app.buttons["今後の予定も保存"].waitForExistence(timeout: 5))
		app.buttons["キャンセル"].firstMatch.tap()
		expect("Early、9:00から10:00まで")
		drag(from: point(early), 0, 100)
		app.buttons["この予定のみ保存"].firstMatch.tap()
		expect("Early、11:00から12:00まで")
		try await expectOnServer("1 回だけの変更") { $0.count == 1 && $0[0].contains("RECURRENCE-ID") }
		app.buttons["削除"].firstMatch.tap()
		app.buttons["今後のすべての予定を削除"].firstMatch.tap()
		XCTAssert(early.waitForNonExistence(timeout: 5))
		try await expectOnServer("すべて消える") { $0.isEmpty }
	}

	func test空きを長押しするとその時刻で作れる() async throws {
		try await start(repeating: "FREQ=DAILY;COUNT=5")
		// 6:30 を押さえると、6:00 から 1 時間になる。そのまま 1 時間下へ動かす。
		drag(from: point(early, 0, -150), 0, 50)
		XCTAssert(app.buttons["保存"].waitForExistence(timeout: 5))
		XCTAssert(app.buttons["7:00"].firstMatch.exists && app.buttons["8:00"].firstMatch.exists)
		app.buttons["キャンセル"].tap()
		XCTAssert(app.staticTexts["新規予定"].waitForNonExistence(timeout: 5))
		// 押さえずに送れば、作らずに日が変わる。
		app.swipeLeft()
		XCTAssertFalse(app.buttons["保存"].waitForExistence(timeout: 1))
	}

	func test端で止めると隣の日へ移る() async throws {
		try await start(repeating: "FREQ=DAILY;COUNT=5")
		let tomorrow = Date(timeIntervalSinceNow: 86400).formatted(.dateTime.month().day().weekday(.wide).locale(Locale(identifier: "ja_JP")))
		let start = point(early)
		drag(from: start, app.frame.maxX - 5 - start.screenPoint.x, 0, stay: 1.2)
		XCTAssert(app.buttons[tomorrow].firstMatch.wait(for: \.isSelected, toEqual: true, timeout: 5))
		// 別の日へ動かした回は、聞かずにその回だけが変わる。
		try await expectOnServer("1 回だけの変更") { $0.count == 1 && $0[0].contains("RECURRENCE-ID") && !$0[0].contains("UNTIL=") }
		XCTAssertFalse(app.buttons["この予定のみ保存"].exists)
	}
}
