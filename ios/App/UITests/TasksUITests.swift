import AppIntentsTesting
import XCTest

/// docs/modeling/16 の画面の動きを、アプリとサーバーを通して確かめる。
@MainActor
final class TasksUITests: XCTestCase {
	private let app = XCUIApplication()
	private let server = TestServer()

	override func setUp() async throws {
		continueAfterFailure = false
		try await server.removeAll()
		app.launchQuietly()
		app.signIn(to: server)
		app.show(.reminders)
		openList()
	}

	private func openList() {
		let list = app.staticTexts["Tasks"].firstMatch
		XCTAssert(list.waitForExistence(timeout: 5))
		XCTAssert(list.wait(for: \.isHittable, toEqual: true, timeout: 5))
		list.tap()
		// 「+」では待てない。書きかけがあると、編集中として開くので出てこない。
		XCTAssert(app.navigationBars["Tasks"].waitForExistence(timeout: 5))
	}

	private var add: XCUIElement { app.buttons["新規リマインダー"].firstMatch }
	private var done: XCUIElement { app.buttons["完了"].firstMatch }
	private func row(_ title: String) -> XCUIElement { app.textFields.matching(NSPredicate(format: "value == %@", title)).firstMatch }
	private func circle(beside title: String) -> XCUIElement {
		app.cells.containing(NSPredicate(format: "value == %@", title)).firstMatch.buttons.firstMatch
	}
	private func titles() -> [String] { app.textFields.allElementsBoundByIndex.compactMap { $0.value as? String }.filter { !$0.isEmpty && $0 != "メモを追加" } }

	private func write(_ titles: String...) {
		add.tap()
		XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
		for (i, title) in titles.enumerated() { app.typeText(i == 0 ? title : "\n" + title) }
		done.tap()
	}

	private func expectServer(_ expected: [String], file: StaticString = #filePath, line: UInt = #line) async throws {
		var actual: [String] = []
		for _ in 0 ..< 50 {
			actual = try await server.items()
			if actual == expected { return }
			try await Task.sleep(for: .milliseconds(200))
		}
		XCTAssertEqual(actual, expected, file: file, line: line)
	}

	func test続けて書くとキーボードを閉じずに保存する() async throws {
		add.tap()
		let keyboard = app.keyboards.firstMatch
		XCTAssert(keyboard.waitForExistence(timeout: 5))
		app.typeText("Alpha")
		app.typeText("\n")
		XCTAssert(keyboard.exists)
		app.typeText("Bravo\n")
		XCTAssert(keyboard.exists)
		app.typeText("\n")
		XCTAssert(keyboard.waitForNonExistence(timeout: 5))
		XCTAssertEqual(titles(), ["Alpha", "Bravo"])
		try await expectServer(["Alpha", "Bravo"])
	}

	func test空の行でも丸と入力欄の高さが揃う() async throws {
		add.tap()
		XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
		let title = app.textFields.firstMatch, circle = app.buttons["完了にする"].firstMatch
		XCTAssertEqual(title.frame.midY, circle.frame.midY, accuracy: 4)
		let before = title.frame
		app.typeText("A")
		XCTAssertEqual(title.frame.midY, circle.frame.midY, accuracy: 4)
		XCTAssertEqual(title.frame.minY, before.minY, accuracy: 1)
		// 書きかけを残すと、次のテストがその続きから始まる。
		done.tap()
		try await expectServer(["A"])
	}

	func test一気に書いても文字を失わない() async throws {
		add.tap()
		XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
		let titles = (1 ... 6).map { "Item\($0)abcdefgh" }
		app.typeText(titles.joined(separator: "\n"))
		done.tap()
		try await expectServer(titles)
	}

	/// 仕様は docs/modeling/16 の「編集中の行のボタン」。
	func test編集中の行のボタンで日時と繰り返しを選ぶ() async throws {
		let keyboard = app.keyboards.firstMatch
		func choose(_ name: String, _ option: String) {
			let button = app.buttons[name].firstMatch, choice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", option)).firstMatch
			XCTAssert(button.waitForExistence(timeout: 5))
			button.tap()
			XCTAssert(choice.waitForExistence(timeout: 5), option)
			choice.tap()
			XCTAssert(choice.waitForNonExistence(timeout: 5))
			XCTAssert(keyboard.exists)
		}
		add.tap()
		XCTAssert(keyboard.waitForExistence(timeout: 5))
		app.typeText("A")
		XCTAssertFalse(app.buttons["時刻"].exists)
		choose("日付", "明日")
		choose("時刻", "19:00")
		choose("繰り返し", "毎週")
		app.typeText("B")
		XCTAssertEqual(["日付", "時刻", "繰り返し"].map { app.buttons[$0].firstMatch.value as? String }, ["明日", "19:00", "毎週"])
		attach("編集中の行")
		done.tap()
		XCTAssert(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '明日 19:00' AND label CONTAINS '毎週'")).firstMatch.waitForExistence(timeout: 5))
		try await expectServer(["AB"])
		let text = try await server.text(of: "AB") ?? ""
		XCTAssert(text.contains("RRULE:FREQ=WEEKLY") && text.contains("T190000") && text.contains("BEGIN:VALARM"), text)

		row("AB").tap()
		choose("日付", "なし")
		XCTAssertFalse(app.buttons["時刻"].exists || app.buttons["繰り返し"].exists)
		app.buttons["日付"].firstMatch.tap()
		app.buttons["カスタム"].firstMatch.tap()
		XCTAssert(app.navigationBars["日付と時刻"].waitForExistence(timeout: 5))
		attach("日付と時刻")
		app.buttons["保存"].firstMatch.tap()
		XCTAssert(app.staticTexts["今日"].firstMatch.waitForExistence(timeout: 5))

		// 続けて選び直しても、前に選んだものとの競合にしない。
		row("AB").tap()
		app.buttons["繰り返し"].firstMatch.tap()
		app.buttons["カスタム"].firstMatch.tap()
		XCTAssert(app.navigationBars["カスタム"].waitForExistence(timeout: 5))
		self.choose("毎週", for: "繰り返しの単位")
		self.choose("毎年", for: "繰り返しの単位")
		app.navigationBars["カスタム"].buttons["完了"].tap()
		XCTAssert(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '今日' AND label CONTAINS '毎年'")).firstMatch.waitForExistence(timeout: 5))
		XCTAssertFalse(app.buttons["他の端末と内容が違います"].exists)

		// 題名のない新しい行は、「カスタム」で何も変えずに決めても残す。
		add.tap()
		choose("日付", "明日")
		app.buttons["日付"].firstMatch.tap()
		app.buttons["カスタム"].firstMatch.tap()
		XCTAssert(app.navigationBars["日付と時刻"].waitForExistence(timeout: 5))
		app.buttons["保存"].firstMatch.tap()
		try await expectServer(["AB", "新規"])
	}

	private func attach(_ name: String) {
		let shot = XCTAttachment(screenshot: app.screenshot())
		(shot.name, shot.lifetime) = (name, .keepAlways)
		add(shot)
	}

	func test途中の行で改行するとすぐ下に挟む() async throws {
		write("Alpha", "Charlie")
		row("Alpha").tap()
		app.typeText("\n")
		app.typeText("Bravo")
		done.tap()
		XCTAssertEqual(titles(), ["Alpha", "Bravo", "Charlie"])
		try await expectServer(["Alpha", "Bravo", "Charlie"])
	}

	/// コントロール「新規リマインダー」と同じ処理を、外から動かす。
	func test新規リマインダーのボタンでどの画面からでも書き始める() async throws {
		let create = IntentDefinitions(bundleIdentifier: "dev.gigun.caldav-client").intents["CreateReminder"].makeIntent()
		app.navigationBars["Tasks"].buttons.firstMatch.tap()
		app.show(.calendar)
		try await create.run()
		XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
		app.typeText("A")
		done.tap()
		try await expectServer(["A"])
		app.terminate()
		try await create.run()
		XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 10))
		app.typeText("B")
		done.tap()
		try await expectServer(["A", "B"])
		// 詳細を開いていても、閉じて書き始める。
		openDetails(of: "A")
		try await create.run()
		XCTAssert(app.navigationBars["詳細"].waitForNonExistence(timeout: 5))
		XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
		app.typeText("C")
		done.tap()
		try await expectServer(["A", "B", "C"])
	}

	func test空白をタップすると末尾に書ける() async throws {
		write("Alpha")
		app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
		XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
		app.typeText("Bravo")
		app.navigationBars.buttons.firstMatch.tap()
		try await expectServer(["Alpha", "Bravo"])
	}

	func test完了はすぐ送り行は少し残ってから消え取り消せる() async throws {
		write("Alpha", "Bravo")
		circle(beside: "Alpha").tap()
		XCTAssert(row("Alpha").exists)
		XCTAssert(row("Alpha").waitForNonExistence(timeout: 4))
		try await expectServer(["✓Alpha", "Bravo"])
		app.buttons["取り消す"].firstMatch.tap()
		XCTAssert(row("Alpha").waitForExistence(timeout: 2))
		try await expectServer(["Alpha", "Bravo"])
	}

	func test繰り返しを完了すると次の回になり取り消すと戻る() async throws {
		try await server.addOverdueDaily("Water")
		XCUIDevice.shared.press(.home)
		app.activate()
		XCTAssert(row("Water").waitForExistence(timeout: 5))
		circle(beside: "Water").tap()
		XCTAssert(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '明日'")).firstMatch.waitForExistence(timeout: 3))
		try await expectServer(["Water", "✓Water"].sorted())
		XCTAssert(row("Water").exists)
		app.buttons["取り消す"].firstMatch.tap()
		XCTAssert(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '明日'")).firstMatch.waitForNonExistence(timeout: 3))
		try await expectServer(["Water"])
	}

	func test左へ長くスワイプすると消え取り消せる() async throws {
		write("Alpha", "Bravo")
		try await expectServer(["Alpha", "Bravo"])
		let cell = app.cells.containing(NSPredicate(format: "value == %@", "Alpha")).firstMatch
		cell.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).press(forDuration: 0.05, thenDragTo: cell.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)))
		XCTAssert(row("Alpha").waitForNonExistence(timeout: 3))
		try await expectServer(["Bravo"])
		app.buttons["取り消す"].firstMatch.tap()
		XCTAssert(row("Alpha").waitForExistence(timeout: 3))
		try await expectServer(["Alpha", "Bravo"])
	}

	func test行をつかんで並べ替える() async throws {
		write("Alpha", "Bravo", "Charlie")
		try await expectServer(["Alpha", "Bravo", "Charlie"])
		let from = app.cells.containing(NSPredicate(format: "value == %@", "Charlie")).firstMatch
		let to = app.cells.containing(NSPredicate(format: "value == %@", "Alpha")).firstMatch
		from.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
			.press(forDuration: 1, thenDragTo: to.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.1)), withVelocity: .slow, thenHoldForDuration: 0.5)
		try await expectServer(["Charlie", "Alpha", "Bravo"])
	}

	func test編集中に届いた題名とぶつかったら選び直せる() async throws {
		write("Alpha")
		try await expectServer(["Alpha"])
		row("Alpha").tap()
		app.typeText("X")
		try await server.rename("Alpha", to: "Remote")
		// 画面に戻ったときの同期で受け取る。
		XCUIDevice.shared.press(.home)
		app.activate()
		try await Task.sleep(for: .seconds(1))
		done.tap()
		let warning = app.buttons["他の端末と内容が違います"].firstMatch
		XCTAssert(warning.waitForExistence(timeout: 5))
		XCTAssertFalse(row("Remote").exists)
		warning.tap()
		app.buttons["この内容に替える"].firstMatch.tap()
		XCTAssert(row("Remote").waitForExistence(timeout: 5))
		try await expectServer(["Remote"])
	}

	func test書きかけで終了しても続きから書ける() async throws {
		add.tap()
		XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
		app.typeText("Draft")
		try await Task.sleep(for: .seconds(0.5))
		app.terminate()
		// パスワードも Keychain から読めるので、入れ直さずに送れる。
		app.launchQuietly()
		openList()
		XCTAssert(row("Draft").waitForExistence(timeout: 5))
		XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
		app.typeText("!")
		done.tap()
		try await expectServer(["Draft!"])
	}

	private func openDetails(of title: String) {
		row(title).tap()
		let button = app.buttons["詳細を編集"].firstMatch
		XCTAssert(button.waitForExistence(timeout: 5))
		button.tap()
		XCTAssert(app.navigationBars["詳細"].waitForExistence(timeout: 5))
	}

	/// 値がない行では、切り替えの読み上げの枠が行全体に広がる。つまみは右端にある。
	private func turn(_ title: String) {
		app.switches[title].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
	}

	private func choose(_ option: String, for title: String) {
		app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch.tap()
		app.buttons[option].firstMatch.tap()
	}

	func test詳細で時刻と繰り返しと優先順位を決めて保存する() async throws {
		write("Alpha")
		openDetails(of: "Alpha")
		choose("高", for: "優先順位")
		turn("時刻")
		XCTAssert(app.pickerWheels.firstMatch.waitForExistence(timeout: 3))
		choose("平日", for: "繰り返し")
		app.buttons["保存"].firstMatch.tap()
		XCTAssert(app.staticTexts["優先順位: 高"].waitForExistence(timeout: 5))
		XCTAssert(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '平日'")).firstMatch.exists)
		var text = ""
		for _ in 0 ..< 50 where !text.contains("PRIORITY:1") {
			text = try await server.text(of: "Alpha") ?? ""
			try await Task.sleep(for: .milliseconds(200))
		}
		for part in ["PRIORITY:1", "RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR", "DUE;TZID=", "BEGIN:VTIMEZONE", "BEGIN:VALARM"] { XCTAssert(text.contains(part), part) }
	}

	func test詳細を閉じるときは変更を捨ててよいか確かめる() async throws {
		write("Alpha")
		openDetails(of: "Alpha")
		turn("日付")
		app.buttons["キャンセル"].firstMatch.tap()
		app.buttons["変更内容を破棄"].firstMatch.tap()
		XCTAssert(app.navigationBars["詳細"].waitForNonExistence(timeout: 5))
		XCTAssertFalse(app.staticTexts["今日"].exists)
		// 何も変えていなければ、確かめずに閉じる。
		openDetails(of: "Alpha")
		app.buttons["キャンセル"].firstMatch.tap()
		XCTAssert(app.navigationBars["詳細"].waitForNonExistence(timeout: 5))
	}

	private func waitForText(of title: String, _ parts: [String], line: UInt = #line) async throws {
		var text = ""
		for _ in 0 ..< 50 where !parts.allSatisfy(text.contains) {
			// 長い行の折り返しを戻す(RFC 5545 §3.1)。
			text = try await (server.text(of: title) ?? "").replacingOccurrences(of: "\r\n ", with: "")
			try await Task.sleep(for: .milliseconds(200))
		}
		for part in parts { XCTAssert(text.contains(part), "\(part)\n\(text)", line: line) }
	}

	func test場所の通知を札で見せて詳細で変えられる() async throws {
		try await server.addTaskAtStation("Alpha")
		// 画面に戻ったときの同期で受け取る。
		XCUIDevice.shared.press(.home)
		app.activate()
		XCTAssert(app.staticTexts["到着時: Tokyo Station"].waitForExistence(timeout: 10))
		openDetails(of: "Alpha")
		app.swipeUp()
		XCTAssertEqual(app.switches["場所"].firstMatch.value as? String, "1")
		app.buttons.matching(NSPredicate(format: "label CONTAINS '到着時'")).firstMatch.tap()
		app.buttons["出発時"].firstMatch.tap()
		// 選んだ場所を押すと、範囲を直せる。
		app.buttons["Tokyo Station"].firstMatch.tap()
		let radius = app.descendants(matching: .any)["リマインダーの半径"].firstMatch
		XCTAssert(radius.waitForExistence(timeout: 10))
		XCTAssertEqual(radius.value as? String, "150 m")
		let handle = radius.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
		handle.press(forDuration: 0.1, thenDragTo: handle.withOffset(CGVector(dx: 50, dy: 0)))
		XCTAssertNotEqual(radius.value as? String, "150 m")
		app.navigationBars["場所"].buttons.firstMatch.tap()
		app.buttons["保存"].firstMatch.tap()
		XCTAssert(app.staticTexts["出発時: Tokyo Station"].waitForExistence(timeout: 5))
		try await waitForText(of: "Alpha", ["X-APPLE-PROXIMITY:DEPART", "X-TITLE=Tokyo Station"])

		openDetails(of: "Alpha")
		app.swipeUp()
		turn("場所")
		app.buttons["保存"].firstMatch.tap()
		XCTAssert(app.staticTexts["出発時: Tokyo Station"].waitForNonExistence(timeout: 5))
		var text = "VALARM"
		for _ in 0 ..< 50 where text.contains("VALARM") {
			text = try await server.text(of: "Alpha") ?? "VALARM"
			try await Task.sleep(for: .milliseconds(200))
		}
		XCTAssertFalse(text.contains("VALARM"), text)
	}

	func test登録した自宅を行のボタンと詳細で選べる() async throws {
		// 登録の画面は地図と通信が要るので、登録した後の状態から始める。
		let home = #"{"title":"自宅","address":"東京都千代田区","latitude":35.681236,"longitude":139.767125,"radius":100}"#
		app.terminate()
		app.launchQuietly(["-homePlace", "<" + home.utf8.map { String(format: "%02x", $0) }.joined() + ">"])
		openList()
		write("Alpha")
		row("Alpha").tap()
		app.buttons["場所"].firstMatch.tap()
		XCTAssertFalse(app.buttons["勤務先到着時"].exists)
		app.buttons["自宅到着時"].firstMatch.tap()
		XCTAssertEqual(app.buttons["場所"].firstMatch.value as? String, "自宅")
		done.tap()
		try await waitForText(of: "Alpha", ["X-APPLE-PROXIMITY:ARRIVE", "X-TITLE=自宅:geo:35.681236,139.767125"])
		openDetails(of: "Alpha")
		app.swipeUp()
		// 選んだ場所の行も「自宅」という名前のボタンなので、印の付いたものを探す。
		let marked = app.buttons.matching(NSPredicate(format: "label == %@ AND selected == true", "自宅")).firstMatch
		XCTAssert(marked.waitForExistence(timeout: 5))
		attach("自宅")
		// 「カスタム」を見て戻っても、印は位置で決まる。
		app.buttons["カスタム"].firstMatch.tap()
		XCTAssert(app.navigationBars["場所"].waitForExistence(timeout: 5))
		app.navigationBars["場所"].buttons.firstMatch.tap()
		XCTAssert(marked.waitForExistence(timeout: 5))
	}

	func test乗車時と降車時を選べて用意のしかたを出す() async throws {
		write("Alpha")
		openDetails(of: "Alpha")
		app.swipeUp()
		turn("場所")
		app.buttons["乗車時"].firstMatch.tap()
		app.swipeUp()
		XCTAssert(app.buttons["ショートカットを開く"].firstMatch.waitForExistence(timeout: 5))
		app.buttons["降車時"].firstMatch.tap()
		app.buttons["保存"].firstMatch.tap()
		XCTAssert(app.staticTexts["降車時"].waitForExistence(timeout: 5))
		try await waitForText(of: "Alpha", ["X-APPLE-PROXIMITY:DISCONNECT"])
	}

	func testカスタムの繰り返しを選んで保存する() async throws {
		write("Alpha")
		openDetails(of: "Alpha")
		turn("日付")
		app.swipeUp()
		choose("カスタム", for: "繰り返し")
		app.buttons["毎日"].firstMatch.tap()
		XCTAssert(app.navigationBars["カスタム"].waitForExistence(timeout: 5))
		XCTAssert(app.staticTexts["毎日ある予定です。"].exists)
		choose("毎月", for: "繰り返しの単位")
		// 期日の日にちだけの「毎月」は、選択肢の「毎月」と同じ形。それでも編集の画面は閉じない。
		XCTAssert(app.staticTexts["毎月ある予定です。"].waitForExistence(timeout: 3))
		app.buttons["週と曜日..."].firstMatch.tap()
		app.pickerWheels.element(boundBy: 0).adjust(toPickerWheelValue: "最終")
		app.pickerWheels.element(boundBy: 1).adjust(toPickerWheelValue: "平日")
		let interval = app.textFields["繰り返しの間隔"].firstMatch
		interval.tap()
		XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 3))
		interval.typeText("2")
		XCTAssert(app.staticTexts["2か月ごとの最後の平日にある予定です。"].waitForExistence(timeout: 3))
		app.navigationBars["カスタム"].buttons["完了"].tap()
		XCTAssert(app.buttons["2か月ごとの最後の平日"].waitForExistence(timeout: 5))
		app.buttons["保存"].firstMatch.tap()
		try await waitForText(of: "Alpha", ["RRULE:FREQ=MONTHLY;INTERVAL=2;BYSETPOS=-1;BYDAY=MO,TU,WE,TH,FR\r\n"])
	}

	func test時間帯を変えると時計の数字はそのまま残る() async throws {
		write("Alpha")
		openDetails(of: "Alpha")
		turn("時刻")
		XCTAssert(app.pickerWheels.firstMatch.waitForExistence(timeout: 3))
		let time = app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]+:00'")).firstMatch.label
		app.buttons.matching(NSPredicate(format: "label BEGINSWITH '時間帯'")).firstMatch.tap()
		let field = app.searchFields.firstMatch
		XCTAssert(field.waitForExistence(timeout: 5))
		field.tap()
		field.typeText("honolulu")
		app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'ホノルル'")).firstMatch.tap()
		XCTAssert(app.staticTexts[time + " GMT-10"].waitForExistence(timeout: 5))
		app.buttons["保存"].firstMatch.tap()
		let hour = time.prefix { $0 != ":" }
		try await waitForText(of: "Alpha", ["DUE;TZID=Pacific/Honolulu:", "T\(hour.count == 1 ? "0" : "")\(hour)0000\r\n", "BEGIN:VTIMEZONE"])
	}

	func test詳細で別のリストへ移す() async throws {
		// 途中で止めたテストは後片付けをしないので、始める前にも消す。
		try await server.removeWorkList()
		try await server.addWorkList()
		addTeardownBlock { [server] in try await server.removeWorkList() }
		// リストの一覧は、同期したときに変わる。
		app.terminate()
		app.launchQuietly()
		openList()
		write("Alpha", "Bravo")
		try await expectServer(["Alpha", "Bravo"])
		openDetails(of: "Alpha")
		app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'リスト'")).firstMatch.tap()
		app.buttons["Work"].firstMatch.tap()
		app.buttons["保存"].firstMatch.tap()
		XCTAssert(row("Alpha").waitForNonExistence(timeout: 5))
		try await expectServer(["Bravo"])
		let texts = try await server.workTexts()
		XCTAssertEqual(texts.count, 1)
		XCTAssert(texts.first?.contains("SUMMARY:Alpha\r\n") == true)
	}
}
