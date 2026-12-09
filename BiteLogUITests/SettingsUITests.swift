import XCTest

/// First-run setup, then logging with the connected model. Set
/// TEST_RUNNER_BITELOG_SHOTS=<dir> to save screenshots there;
/// TEST_RUNNER_BITELOG_LIVE=http://<server>:<port>/v1 connects to that server and
/// goes on to log an entry, change it, and build a recipe.
final class SettingsUITests: XCTestCase {
    let env = ProcessInfo.processInfo.environment

    @MainActor
    func testSetupThenLog() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest"]
        app.launch()
        // no model yet: setup is the only screen
        XCTAssertTrue(app.staticTexts["Bring your own AI model"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.buttons["Today"].exists)
        shot(app, "0-intro")
        app.buttons["Connect a model"].tap()
        shot(app, "1-setup")

        // a navigation row's label is "title, subtitle"
        let qwen = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Your own computer'")).firstMatch
        if let dir = env["BITELOG_SHOTS"], !qwen.waitForExistence(timeout: 5) {
            try? app.debugDescription.write(toFile: dir + "/tree.txt", atomically: true, encoding: .utf8)
        }
        qwen.tap()
        let address = app.textFields["Server address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Connect"].isEnabled, "Connect needs a model id first")
        shot(app, "2-connect")

        // the step-by-step guide, with the memory each model needs
        app.buttons["Step-by-step guide"].tap()
        XCTAssertTrue(app.staticTexts["Gemma 4 26B-A4B (recommended)"].waitForExistence(timeout: 5))
        shot(app, "2-guide")
        app.swipeUp()
        shot(app, "2-guide-more")
        app.swipeUp()
        shot(app, "2-guide-agent")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(address.waitForExistence(timeout: 5))

        guard let live = env["BITELOG_LIVE"] else { return }
        connect(app, to: live)
        shot(app, "3-connected")

        // log an entry with that model
        app.tabBars.buttons["Today"].tap()
        app.buttons["Type instead"].tap()  // the Simulator has no speech model
        let box = app.textFields["What did you eat?"]
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        box.tap()
        box.typeText("150 grams of plain greek yogurt and a banana")
        app.buttons["Log it"].tap()
        shot(app, "6-thinking")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'greek yogurt'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let done = NSPredicate(format: "label MATCHES '.*[0-9]+$'")  // done rows end with their kcal
        XCTAssertTrue(app.buttons.matching(done).firstMatch.waitForExistence(timeout: 300), "entry never finished")
        shot(app, "7-logged")
        app.buttons.matching(done).firstMatch.tap()  // opens in place
        let changeButton = app.buttons["Change"].firstMatch
        XCTAssertTrue(changeButton.waitForExistence(timeout: 5))
        shot(app, "8-entry")

        // change it by text
        changeButton.tap()
        let change = app.textFields.firstMatch
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        change.tap()
        change.typeText("the yogurt was 200 grams")
        shot(app, "9-change")
        app.buttons["Change it"].tap()
        let changed = app.staticTexts["Changed: “the yogurt was 200 grams”"]
        XCTAssertTrue(changed.waitForExistence(timeout: 300), "the change was never applied")
        shot(app, "10-changed")

        // leave the app right after logging: the entry still finishes, no error
        if app.buttons["Type instead"].exists { app.buttons["Type instead"].tap() }
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        box.tap()
        box.typeText("a medium apple")
        app.buttons["Log it"].tap()
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 20)
        app.activate()
        let apple = NSPredicate(format: "label CONTAINS 'apple' AND label MATCHES '.*[0-9]+$'")
        XCTAssertTrue(app.buttons.matching(apple).firstMatch.waitForExistence(timeout: 300), "the apple never finished")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'apple' AND label CONTAINS[c] 'error'")).firstMatch.exists)
        shot(app, "10b-after-leaving")

        // a meal forgotten yesterday, logged from yesterday's page, stays there
        app.buttons["Previous day"].tap()
        if app.buttons["Type instead"].exists { app.buttons["Type instead"].tap() }
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        box.tap()
        box.typeText("two slices of whole wheat toast")
        app.buttons["Log it"].tap()
        let toast = NSPredicate(format: "label CONTAINS[c] 'toast' AND label MATCHES '.*[0-9]+$'")
        XCTAssertTrue(app.buttons.matching(toast).firstMatch.waitForExistence(timeout: 300), "the toast never finished")
        XCTAssertTrue(app.staticTexts["Yesterday"].exists, "left yesterday's page")
        shot(app, "10c-yesterday")
        app.buttons["Next day"].tap()
        XCTAssertFalse(app.buttons.matching(toast).firstMatch.waitForExistence(timeout: 2), "the toast went on today")

        // a recipe, broken down by the model
        app.tabBars.buttons["Settings"].tap()
        let foods = app.buttons["My foods and recipes"]
        XCTAssertTrue(foods.waitForExistence(timeout: 5))
        foods.tap()
        app.buttons["Add a recipe"].tap()
        let name = app.textFields["Name, e.g. My miso soup"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Breakfast oats")
        let ingredients = app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH '1 tbsp'")).firstMatch
        ingredients.tap()
        ingredients.typeText("40 g rolled oats, 200 g whole milk, 1 banana")
        shot(app, "11-recipe")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Breakfast oats"].waitForExistence(timeout: 300), "not saved")
        shot(app, "13-foods")
    }

    /// A number pad has no return key: the Done button above it is the only way
    /// to close it, and on Settings (a tab's top screen) the only way to leave.
    @MainActor
    func testNumberPadCloses() throws {
        guard let live = env["BITELOG_LIVE"] else { throw XCTSkip("set TEST_RUNNER_BITELOG_LIVE to a model server") }
        let app = XCUIApplication()
        app.launchArguments = ["-uitest"]
        app.launch()
        app.buttons["Connect a model"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Your own computer'")).firstMatch.tap()
        connect(app, to: live)

        app.tabBars.buttons["Settings"].tap()
        let protein = app.textFields.matching(NSPredicate(format: "placeholderValue == 'none'")).element(boundBy: 1)
        XCTAssertTrue(protein.waitForExistence(timeout: 5))
        protein.tap()
        protein.typeText("120")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        shot(app, "20-number-pad")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the number pad stayed up")
        XCTAssertTrue(app.tabBars.buttons["Today"].isHittable, "the tab bar is still covered")
        app.tabBars.buttons["Today"].tap()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertEqual(protein.value as? String, "120")
    }

    /// Fills in the server on the connect screen and connects.
    @MainActor
    private func connect(_ app: XCUIApplication, to live: String) {
        let address = app.textFields["Server address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.press(forDuration: 1.2)
        if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
        address.typeText(live + "\n")  // return closes the keyboard
        let model = app.textFields["Model id"]
        model.tap()
        model.typeText((env["BITELOG_MODEL"] ?? "qwen38") + "\n")
        app.buttons["Connect"].tap()
        XCTAssertTrue(app.tabBars.buttons["Today"].waitForExistence(timeout: 120), "never connected to \(live)")
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        guard let dir = env["BITELOG_SHOTS"] else { return }
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }
}
