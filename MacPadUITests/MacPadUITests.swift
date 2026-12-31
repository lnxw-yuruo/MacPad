import XCTest

final class MacPadUITests: XCTestCase {
    var app: XCUIApplication!
    var storage: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        storage = FileManager.default.temporaryDirectory.appendingPathComponent("MacPad-UITests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        app = XCUIApplication()
        app.launchEnvironment["MACPAD_TEST_ROOT"] = storage.path
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
    }
    override func tearDownWithError() throws { app.terminate() }
    var editor: XCUIElement { app.textViews["editor"] }

    func testPrivacyCommandOpensPanelWithoutPurchaseMenu() {
        let applicationMenu = app.menuBars.menuBarItems["MacPad"]
        applicationMenu.click()
        XCTAssertFalse(app.menuItems["Purchase and Restore…"].exists)
        let privacy = app.menuItems["Privacy and Recovery Data…"]
        XCTAssertTrue(privacy.waitForExistence(timeout: 3))
        privacy.click()
        XCTAssertTrue(app.staticTexts["Privacy and Recovery Data"].waitForExistence(timeout: 3))
    }

    func testCancelCloseKeepsContentAndIndependentTabs() {
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.click()
        editor.typeText("draft alpha")
        app.typeKey("w", modifierFlags: .command)
        app.dialogs.buttons["Cancel"].click()
        XCTAssertEqual(editor.value as? String, "draft alpha")
        app.typeKey("n", modifierFlags: .command)
        XCTAssertEqual(editor.value as? String, "")
        editor.typeText("second")
        app.staticTexts["new 1"].click()
        XCTAssertEqual(editor.value as? String, "draft alpha")
    }

    func testFindAndTheme() {
        editor.click()
        editor.typeText("hello world\nhello Swift")
        XCTAssertEqual(editor.value as? String, "hello world\nhello Swift")
        app.menuBars.menuBarItems["Search"].click()
        app.menuItems["Find, Replace and Count…"].click()
        let query = app.textFields["findQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 3))
        query.click()
        query.typeText("hello")
        app.buttons["findNext"].click()
        let feedback = app.staticTexts["searchFeedback"]
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard feedback.exists else { return false }
            return [feedback.label, feedback.value as? String ?? "", feedback.title].contains("2 matches")
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 5), .completed, feedback.debugDescription)
        app.typeKey(",", modifierFlags: .command)
        let appearance = app.popUpButtons["appearance"]
        XCTAssertTrue(appearance.waitForExistence(timeout: 3))
        appearance.click()
        appearance.menuItems["Dark"].click()
        XCTAssertEqual(appearance.value as? String, "Dark")
    }

    func testNewSaveAndReopen() {
        editor.click()
        editor.typeText("saved content\n")
        app.typeKey("s", modifierFlags: .command)
        let dialog = app.dialogs.firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 3))
        app.typeKey("g", modifierFlags: [.command, .shift])
        let location = app.sheets.textFields.firstMatch
        if location.waitForExistence(timeout: 2) {
            location.typeText(storage.path + "/sample.txt")
            app.typeKey(.return, modifierFlags: [])
        }
        dialog.buttons["Save"].click()
        XCTAssertTrue(app.staticTexts["sample.txt"].waitForExistence(timeout: 3))
        XCTAssertEqual(try? String(contentsOf: storage.appendingPathComponent("sample.txt"), encoding: .utf8), "saved content\n")
    }

    func testDraftRecoveryAfterTermination() {
        editor.click()
        editor.typeText("recover draft")
        // Poll snapshot creation using XCTest expectations without sending a normal Quit command.
        let snapshot = storage.appendingPathComponent("session.journal")
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: snapshot.path) else { return false }
            return (attributes[.size] as? NSNumber)?.intValue ?? 0 > 0
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed)
        app.terminate()
        app.launch()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "recover draft")
    }
}
