import XCTest

/// 予定を作る・直す・消す(docs/modeling/20 の 4〜6 節)を、アプリとサーバーを通して確かめる。
@MainActor
final class EventEditingUITests: XCTestCase {
	private let app = XCUIApplication()
	private let server = TestServer()

	override func setUp() async throws {
		continueAfterFailure = false
		try await server.setEvents([("Early", "0900", "1000")], repeating: "FREQ=DAILY;COUNT=5")
		app.launchQuietly()
		app.signIn(to: server)
		app.show(.calendar)
		XCTAssert(app.events("Early").firstMatch.waitForExistence(timeout: 10))
	}

	private func open(_ title: String) {
		app.showMorning()
		app.events(title).firstMatch.tap()
		XCTAssert(app.buttons["編集"].waitForExistence(timeout: 5))
	}

	private var titleField: XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == 'タイトル'")).firstMatch }

	private func addToTitle(_ text: String) {
		app.buttons["編集"].tap()
		let title = titleField
		XCTAssert(title.waitForExistence(timeout: 5))
		title.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
		title.typeText(text)
		app.buttons["保存"].tap()
	}

	private func expectOnServer(_ message: String, file: StaticString = #filePath, line: UInt = #line, _ matches: ([String]) -> Bool) async throws {
		try await app.wait(for: server, message, file: file, line: line, matches)
	}

	func test新しい予定を作る() async throws {
		app.buttons["予定を追加"].tap()
		let save = app.buttons["保存"]
		XCTAssert(save.waitForExistence(timeout: 5))
		XCTAssertFalse(save.isEnabled)
		titleField.typeText("Lunch")
		app.switches["終日"].firstMatch.switches.firstMatch.tap()
		save.tap()
		XCTAssert(app.events("Lunch").firstMatch.waitForExistence(timeout: 5))
		try await expectOnServer("終日の予定") { $0.contains { $0.contains("SUMMARY:Lunch\r\n") && $0.contains("DTSTART;VALUE=DATE:") } }
	}

	private func chooseCustom() {
		app.buttons.matching(NSPredicate(format: "label BEGINSWITH '繰り返し'")).firstMatch.tap()
		app.buttons["カスタム"].firstMatch.tap()
		XCTAssert(app.navigationBars["カスタム"].waitForExistence(timeout: 5))
	}

	private func choose(_ name: String) {
		app.buttons.matching(NSPredicate(format: "label BEGINSWITH '頻度'")).firstMatch.tap()
		app.buttons[name].firstMatch.tap()
	}

	func testカスタムの繰り返しは確定するまで変えない() async throws {
		app.buttons["予定を追加"].tap()
		XCTAssert(app.buttons["保存"].waitForExistence(timeout: 5))
		titleField.typeText("Lunch")
		chooseCustom()
		choose("毎月")
		app.navigationBars["カスタム"].buttons["キャンセル"].tap()
		XCTAssert(app.navigationBars["カスタム"].waitForNonExistence(timeout: 5))
		XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '繰り返し: '")).firstMatch.exists)

		chooseCustom()
		choose("毎月")
		app.buttons.matching(NSPredicate(format: "label BEGINSWITH '毎' AND label CONTAINS '1か月'")).firstMatch.tap()
		app.pickerWheels.element(boundBy: 0).adjust(toPickerWheelValue: "2")
		app.buttons.matching(NSPredicate(format: "label BEGINSWITH '毎' AND label CONTAINS '2か月'")).firstMatch.tap()
		app.buttons["週と曜日…"].tap()
		app.pickerWheels.element(boundBy: 0).adjust(toPickerWheelValue: "最終")
		app.pickerWheels.element(boundBy: 1).adjust(toPickerWheelValue: "平日")
		XCTAssert(app.staticTexts["繰り返し: 2か月ごとの最後の平日"].waitForExistence(timeout: 3))
		app.navigationBars["カスタム"].buttons["完了"].tap()
		XCTAssert(app.buttons["繰り返し: 2か月ごとの最後の平日"].waitForExistence(timeout: 5))
		app.buttons["保存"].tap()
		try await expectOnServer("選んだ規則") { $0.contains { $0.contains("SUMMARY:Lunch\r\n") && $0.contains("RRULE:FREQ=MONTHLY;INTERVAL=2;BYSETPOS=-1;BYDAY=MO,TU,WE,TH,FR\r\n") } }
	}

	/// 毎年の間隔は 100 まで。ホイールを開いたまま単位を変えると、選んでいた行がなくなる。
	func test間隔を大きくしてから毎年にすると上限に収まる() {
		app.buttons["予定を追加"].tap()
		XCTAssert(app.buttons["保存"].waitForExistence(timeout: 5))
		chooseCustom()
		app.buttons.matching(NSPredicate(format: "label BEGINSWITH '毎' AND label CONTAINS '1日'")).firstMatch.tap()
		let wheel = app.pickerWheels.element(boundBy: 0)
		for _ in 0 ..< 6 { wheel.swipeUp(velocity: .fast) }
		XCTAssert(app.buttons.matching(NSPredicate(format: "label MATCHES '毎.*[1-9][0-9]{2}日'")).firstMatch.waitForExistence(timeout: 5))
		choose("毎年")
		XCTAssert(app.staticTexts["繰り返し: 100年ごと"].waitForExistence(timeout: 3))
		XCTAssertEqual(wheel.value as? String, "100")
	}

	func testこの予定のみを変え今後を消す() async throws {
		open("Early")
		addToTitle("X")
		app.buttons["この予定のみ保存"].firstMatch.tap()
		// 保存すると、詳細に戻る。
		XCTAssert(app.staticTexts["EarlyX"].firstMatch.waitForExistence(timeout: 5))
		app.buttons["閉じる"].tap()
		XCTAssert(app.events("EarlyX").firstMatch.waitForExistence(timeout: 5))
		try await expectOnServer("1 回だけの変更") { $0.count == 1 && $0[0].contains("RECURRENCE-ID") && $0[0].contains("SUMMARY:Early\r\n") }

		app.swipeLeft()
		// 隣の日も先に作られているので、画面の中の方を押す。
		let window = app.frame
		let next = try XCTUnwrap(app.events("Early").allElementsBoundByIndex.first { window.contains($0.frame) })
		next.tap()
		XCTAssert(app.buttons["予定を削除"].waitForExistence(timeout: 5))
		app.buttons["予定を削除"].tap()
		app.buttons["今後のすべての予定を削除"].firstMatch.tap()
		XCTAssert(app.events("Early").firstMatch.waitForNonExistence(timeout: 5))
		try await expectOnServer("前の回で終わる") { $0.count == 1 && $0[0].contains("UNTIL=") }
	}

	func test終わりが始まりより前だと保存しない() {
		open("Early")
		app.buttons["編集"].tap()
		XCTAssert(app.switches["終日"].firstMatch.waitForExistence(timeout: 5))
		app.buttons["10:00"].firstMatch.tap()
		app.pickerWheels.firstMatch.adjust(toPickerWheelValue: "8")
		app.buttons["保存"].tap()
		XCTAssert(app.alerts["予定を保存できません"].waitForExistence(timeout: 5))
		app.alerts.buttons.firstMatch.tap()
		app.buttons["キャンセル"].tap()
		app.buttons["変更内容を破棄"].firstMatch.tap()
		XCTAssert(app.buttons["編集"].waitForExistence(timeout: 5))
	}

	func test他の端末と同じ所を変えたら選び直せる() async throws {
		try await server.setEvents([("Once", "0900", "1000")], repeating: "FREQ=DAILY;COUNT=1")
		app.buttons["リマインダー"].firstMatch.tap()
		app.show(.calendar)
		XCUIDevice.shared.press(.home)
		app.activate()
		XCTAssert(app.events("Once").firstMatch.waitForExistence(timeout: 10))
		open("Once")
		try await server.rename("Once", to: "Remote")
		addToTitle("X")
		if app.buttons["この予定のみ保存"].waitForExistence(timeout: 2) { app.buttons["今後の予定も保存"].firstMatch.tap() }
		XCTAssert(app.staticTexts["OnceX"].firstMatch.waitForExistence(timeout: 5))
		app.buttons["閉じる"].tap()
		let notice = app.buttons["確認が必要な予定"].firstMatch
		XCTAssert(notice.waitForExistence(timeout: 10))
		notice.tap()
		app.buttons["OnceX"].firstMatch.tap()
		XCTAssert(app.staticTexts["Remote"].waitForExistence(timeout: 5))
		app.buttons["この内容に替える"].tap()
		app.buttons["完了"].firstMatch.tap()
		XCTAssert(app.events("Remote").firstMatch.waitForExistence(timeout: 5))
		XCTAssert(notice.waitForNonExistence(timeout: 5))
	}
}
