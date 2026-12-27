import XCTest

@MainActor
extension XCUIApplication {
	enum Screen: String { case reminders = "リマインダー", calendar = "カレンダー" }

	/// 通知を切って開く。許可を尋ねる表示が、操作を遮らないようにする。
	func launchQuietly(_ more: [String] = []) {
		launchArguments = ["-notifiesTasks", "NO", "-notifiesEvents", "NO"] + more
		launch()
	}

	/// 登録済みなら何もしない。
	func signIn(to server: TestServer) {
		let serverField = textFields["サーバー"]
		if serverField.waitForExistence(timeout: 3) {
			serverField.tap(); serverField.typeText(server.url)
			textFields["名前"].tap(); textFields["名前"].typeText("u")
			secureTextFields["パスワード"].tap(); secureTextFields["パスワード"].typeText("p")
			buttons["接続"].tap()
			let later = buttons["今はしない"].firstMatch
			if later.waitForExistence(timeout: 5) {
				// iOS のシートは、出てくる途中のタップを捨て、閉じる途中も下の一覧へのタップを奪う。
				for _ in 0 ..< 3 where later.exists {
					later.tap()
					_ = later.waitForNonExistence(timeout: 2)
				}
				XCTAssertFalse(later.exists)
			}
		}
	}

	/// 予定がサーバーに届くまで待つ。
	func wait(for server: TestServer, _ message: String, file: StaticString, line: UInt, _ matches: ([String]) -> Bool) async throws {
		var texts: [String] = []
		for _ in 0 ..< 20 {
			texts = try await server.events()
			if matches(texts) { return }
			try await Task.sleep(for: .milliseconds(500))
		}
		XCTFail("\(message)\n\(texts.joined(separator: "\n"))", file: file, line: line)
	}

	/// 日の画面の朝 9 時ごろを、画面の中ほどに置く。開いたときの位置は今の時刻で変わり、予定が隠れることがある。
	func showMorning() {
		for _ in 0 ..< 3 { swipeDown(velocity: .fast) }
		let middle = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
		middle.press(forDuration: 0, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: .slow, thenHoldForDuration: 0.3)
	}

	/// 日の画面の予定。
	func events(_ title: String) -> XCUIElementQuery { descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title + "、")) }

	/// 前に開いていた画面を覚えているので、違えば切り替える。
	func show(_ screen: Screen) {
		let isCalendar = buttons["今日"].firstMatch, isReminders = navigationBars["マイリスト"]
		XCTAssert(isCalendar.waitForExistence(timeout: 3) || isReminders.waitForExistence(timeout: 3))
		if (screen == .calendar) != isCalendar.exists { buttons[screen.rawValue].firstMatch.tap() }
	}
}
