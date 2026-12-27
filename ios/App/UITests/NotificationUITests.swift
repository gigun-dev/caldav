import XCTest

/// 通知(docs/modeling/21)が本当に鳴り、押すと開き、実行済みにできることを確かめる。
@MainActor
final class NotificationUITests: XCTestCase {
	private let app = XCUIApplication()
	private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
	private let server = TestServer()

	private func banner(_ title: String) -> XCUIElement { springboard.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'NotificationShortLookView' AND label CONTAINS %@", title)).firstMatch }

	private func start() async throws {
		continueAfterFailure = false
		try await server.removeAll()
		try await server.setEvents([])
		app.launchArguments = ["-notifiesAllDay", "NO"]
	}

	/// 尋ねるのは、鳴らすものがあるときの最初の 1 回だけ。
	private func open() {
		app.launch()
		app.signIn(to: server)
		let allow = springboard.buttons["許可"].firstMatch
		if allow.waitForExistence(timeout: 5) { allow.tap() }
	}

	func test鳴ったリマインダーを押すとリストが開く() async throws {
		try await start()
		try await server.addTask("Ring", dueIn: 45)
		open()
		app.show(.calendar)
		// 開いたままでも出る。
		XCTAssert(banner("Ring").waitForExistence(timeout: 60))
		banner("Ring").tap()
		XCTAssert(app.navigationBars["Tasks"].waitForExistence(timeout: 5))
	}

	func test閉じていても鳴り通知から実行済みにできる() async throws {
		try await start()
		try await server.addTask("Done", dueIn: 45)
		open()
		XCTAssert(app.navigationBars["マイリスト"].waitForExistence(timeout: 5) || app.buttons["今日"].exists)
		try await Task.sleep(for: .seconds(2))
		XCUIDevice.shared.press(.home)
		XCTAssert(banner("Done").waitForExistence(timeout: 60))
		banner("Done").press(forDuration: 1.2)
		let complete = springboard.buttons["実行済みにする"].firstMatch
		XCTAssert(complete.waitForExistence(timeout: 5))
		complete.tap()
		var items: [String] = []
		for _ in 0 ..< 20 where items != ["✓Done"] {
			try await Task.sleep(for: .milliseconds(500))
			items = try await server.items()
		}
		XCTAssertEqual(items, ["✓Done"])
	}

	func test通知を長押しして後で知らせることを選べる() async throws {
		try await start()
		try await server.addTask("Later", dueIn: 45)
		open()
		XCTAssert(app.navigationBars["マイリスト"].waitForExistence(timeout: 5) || app.buttons["今日"].exists)
		try await Task.sleep(for: .seconds(2))
		XCUIDevice.shared.press(.home)
		XCTAssert(banner("Later").waitForExistence(timeout: 60))
		banner("Later").press(forDuration: 1.2)
		let hour = springboard.buttons["1時間後にリマインダー"].firstMatch
		XCTAssert(hour.waitForExistence(timeout: 5))
		XCTAssert(springboard.buttons["実行済みにする"].exists && springboard.buttons["明日再通知"].exists)
		XCTAssert(springboard.buttons.matching(NSPredicate(format: "label ENDSWITH ':00にリマインダー通知'")).firstMatch.exists)
		hour.tap()
		try await assertSnoozed("Later")
	}

	func test予定の通知を長押しして再通知を選べる() async throws {
		try await start()
		try await server.addEvent("Standup", startsIn: 45)
		open()
		app.show(.reminders)
		try await Task.sleep(for: .seconds(2))
		XCUIDevice.shared.press(.home)
		XCTAssert(banner("Standup").waitForExistence(timeout: 60))
		banner("Standup").press(forDuration: 1.2)
		let again = springboard.buttons["再通知"].firstMatch
		XCTAssert(again.waitForExistence(timeout: 5))
		XCTAssertFalse(springboard.buttons["実行済みにする"].exists)
		again.tap()
		try await assertSnoozed("Standup")
	}

	private func assertSnoozed(_ title: String) async throws {
		var text = ""
		for _ in 0 ..< 20 where !text.contains("RELTYPE=SNOOZE") {
			try await Task.sleep(for: .milliseconds(500))
			text = try await server.text(of: title) ?? ""
		}
		XCTAssert(text.contains("ACKNOWLEDGED:") && text.contains("RELATED-TO;RELTYPE=SNOOZE:"), text)
	}

	func test予定の通知を押すと詳細が開く() async throws {
		try await start()
		try await server.addEvent("Meeting", startsIn: 45)
		open()
		app.show(.reminders)
		XCTAssert(banner("Meeting").waitForExistence(timeout: 60))
		banner("Meeting").tap()
		XCTAssert(app.staticTexts["Meeting"].firstMatch.waitForExistence(timeout: 5))
		XCTAssert(app.buttons["予定を削除"].firstMatch.waitForExistence(timeout: 5))
	}

	func test書きかけの予定があれば破棄するまで移らない() async throws {
		try await start()
		try await server.addTask("Hold", dueIn: 45)
		open()
		app.show(.calendar)
		app.buttons["予定を追加"].firstMatch.tap()
		let title = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'タイトル'")).firstMatch
		XCTAssert(title.waitForExistence(timeout: 5))
		title.typeText("Draft")
		XCTAssert(banner("Hold").waitForExistence(timeout: 60))
		banner("Hold").tap()
		XCTAssertFalse(app.navigationBars["Tasks"].waitForExistence(timeout: 2))
		XCTAssertEqual(title.value as? String, "Draft")
		app.buttons["キャンセル"].firstMatch.tap()
		app.buttons["変更内容を破棄"].firstMatch.tap()
		XCTAssert(app.navigationBars["Tasks"].waitForExistence(timeout: 5))
	}

	func test通知の設定を開いていても予定の通知から詳細が開く() async throws {
		try await start()
		try await server.addEvent("Over", startsIn: 45)
		open()
		app.show(.reminders)
		app.buttons["さらに表示"].firstMatch.tap()
		app.buttons["通知"].firstMatch.tap()
		XCTAssert(app.switches["リマインダー"].firstMatch.waitForExistence(timeout: 5))
		XCTAssert(banner("Over").waitForExistence(timeout: 60))
		banner("Over").tap()
		XCTAssert(app.buttons["予定を削除"].firstMatch.waitForExistence(timeout: 5))
	}

	/// 着いたときに鳴ることは、実機で確かめる。シミュレーターの iOS 27.3 は、純正の場所の通知も鳴らさない(docs/modeling/21)。
	func test位置情報を断ると場所の通知が鳴らないことを知らせる() async throws {
		try await start()
		try await server.addTaskAtStation("Arrive")
		app.resetAuthorizationStatus(for: .location)
		let deny = "許可しない"
		// ほかの操作の途中で出ても、同じ答えにする。
		let monitor = addUIInterruptionMonitor(withDescription: "位置情報") { alert in
			guard alert.buttons["アプリの使用中は許可"].exists else { return false }
			alert.buttons[deny].firstMatch.tap()
			return true
		}
		defer { removeUIInterruptionMonitor(monitor) }
		open()
		if springboard.buttons["アプリの使用中は許可"].firstMatch.waitForExistence(timeout: 5) { springboard.buttons[deny].firstMatch.tap() }
		app.show(.reminders)
		app.buttons["さらに表示"].firstMatch.tap()
		app.buttons["通知"].firstMatch.tap()
		XCTAssert(app.buttons["設定で位置情報を許可"].firstMatch.waitForExistence(timeout: 5))
	}

	func test設定でリマインダーを切ると鳴らない() async throws {
		try await start()
		try await server.addTask("Silent", dueIn: 45)
		app.launchArguments += ["-notifiesTasks", "NO"]
		open()
		XCTAssertFalse(banner("Silent").waitForExistence(timeout: 55))
	}
}
