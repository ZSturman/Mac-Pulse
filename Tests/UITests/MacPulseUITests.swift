import XCTest

/// Drives the real Debug app. Storage cleanup runs only against a disposable fixture
/// (`-MacPulseStorageFixture`), whose Trash is a folder inside the fixture.
final class MacPulseUITests: XCTestCase {
    private var fixture: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        fixture = FileManager.default.temporaryDirectory.appendingPathComponent("MacPulseUIFixture-\(UUID().uuidString)")
        // Cleanup is offered only when its suggestion is shown, and the DerivedData suggestion starts at 200 MB.
        let derived = fixture.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        try write(derived.appendingPathComponent("OldProject-abcdefghijklmnopqrstuvwxyz/Index/data.bin"), megabytes: 110, daysOld: 10)
        try write(derived.appendingPathComponent("ActiveProject-abcdefghijklmnopqrstuvwxyz/Index/data.bin"), megabytes: 110, daysOld: 0)
        try write(fixture.appendingPathComponent("Documents/notes.bin"), megabytes: 2, daysOld: 10)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: fixture)
    }

    private func write(_ url: URL, megabytes: Int, daysOld: Double) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 3, count: megabytes << 20).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-daysOld * 86_400)], ofItemAtPath: url.path)
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        // Fixture runs keep settings in a separate test suite that starts empty (see AppSettings), so the Storage page
        // opens on Suggestions. Argument-domain values apply to this run only and can't be changed from the UI,
        // so they are used only for settings a test doesn't change. Notifications stay off so tests post nothing.
        // Ignore saved window state: a restored full-screen window hides the menu bar the tests click.
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-MacPulseStorageFixture", fixture.path, "-alertNotifications", "NO"] + extra
        app.launch()
        return app
    }

    private func openStorage(_ app: XCUIApplication) {
        app.staticTexts["Storage"].firstMatch.click()
        XCTAssertTrue(app.buttons["scanStorage"].waitForExistence(timeout: 5), "Storage page opens from the sidebar")
    }

    func testDashboardCardOpensStorage() {
        let app = launch()
        app.staticTexts["Overview"].firstMatch.click()
        let card = app.buttons["dashboardStorageCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.click()
        XCTAssertTrue(app.buttons["scanStorage"].waitForExistence(timeout: 5), "the dashboard storage card opens Storage")
        // CPU and memory monitoring still render on the overview.
        app.staticTexts["Overview"].firstMatch.click()
        XCTAssertTrue(app.staticTexts["CPU"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Memory"].exists)
    }

    func testURLOpensStorage() {
        let app = launch()
        app.staticTexts["Processes"].firstMatch.click()
        app.open(URL(string: "macpulse://storage")!)
        XCTAssertTrue(app.buttons["scanStorage"].waitForExistence(timeout: 5), "the notification route opens Storage")
    }

    /// The first process row's CPU reading, once there is one.
    private func waitForProcessReadings(_ app: XCUIApplication, _ message: String, timeout: TimeInterval = 8) {
        let row = app.buttons["processRow"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: timeout), message)
        // A dash stands in for CPU until a second reading arrives.
        let hasCPU = NSPredicate { _, _ in row.label.range(of: "[0-9]+[.,][0-9]%", options: .regularExpression) != nil }
        expectation(for: hasCPU, evaluatedWith: nil)
        waitForExpectations(timeout: timeout)
    }

    func testReadingsContinueAfterChangingPagesAndReopeningTheWindow() {
        let app = launch(["-menuBarMode", "always"])
        app.staticTexts["Processes"].firstMatch.click()
        waitForProcessReadings(app, "processes have CPU readings")
        openStorage(app)
        app.staticTexts["Processes"].firstMatch.click()
        waitForProcessReadings(app, "readings are ready again after another page", timeout: 5)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.windows.firstMatch.waitForNonExistence(timeout: 5), "the window closes")
        sleep(3)
        app.statusItems.firstMatch.click()
        let open = app.buttons["Open Dashboard"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()
        waitForProcessReadings(app, "readings resume when the window opens again")
    }

    func testMenuBarPanelUpdatesWhileOpen() {
        let app = launch(["-menuBarMode", "always"])
        app.typeKey("w", modifierFlags: .command)
        let item = app.statusItems.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
        let sampled = app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'Sampled' OR label BEGINSWITH 'Sampled'")).firstMatch
        XCTAssertTrue(sampled.waitForExistence(timeout: 5), "the panel shows a reading as soon as it opens")
        let first = "\(sampled.value ?? "")\(sampled.label)"
        let changed = NSPredicate { _, _ in "\(sampled.value ?? "")\(sampled.label)" != first }
        expectation(for: changed, evaluatedWith: nil)
        waitForExpectations(timeout: 8)
    }

    func testScanReviewAndMoveFixtureToTrash() throws {
        let app = launch()
        openStorage(app)
        app.buttons["scanStorage"].click()
        let review = app.buttons["reviewAllCleanup"]
        XCTAssertTrue(review.waitForExistence(timeout: 60), "a scan of the fixture offers cleanup")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value BEGINSWITH 'Review 2 items ('")).firstMatch.exists,
                      "the banner counts both DerivedData projects")
        review.click()
        let confirm = app.buttons["confirmCleanup"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 30))
        let enabled = NSPredicate(format: "isEnabled == true")
        expectation(for: enabled, evaluatedWith: confirm)
        waitForExpectations(timeout: 30)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value CONTAINS 'may be in use'")).firstMatch.exists,
                      "the recently changed project is shown as protected")
        confirm.click()
        XCTAssertTrue(app.staticTexts["Cleanup finished"].waitForExistence(timeout: 30))

        let derived = fixture.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        XCTAssertFalse(FileManager.default.fileExists(atPath: derived.appendingPathComponent("OldProject-abcdefghijklmnopqrstuvwxyz").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: derived.appendingPathComponent("ActiveProject-abcdefghijklmnopqrstuvwxyz").path),
                      "the active project was protected")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.appendingPathComponent("Documents/notes.bin").path),
                      "personal files are untouched")
        let trashed = try FileManager.default.contentsOfDirectory(atPath: fixture.appendingPathComponent(".FakeTrash").path)
        XCTAssertEqual(trashed.count, 1)
        XCTAssertTrue(trashed[0].hasPrefix("OldProject-"))

        app.buttons["Done"].click()
        // Wait for the sheet to close before using the page behind it.
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: confirm)
        waitForExpectations(timeout: 10)
        let historyTab = app.radioButtons["History"]
        historyTab.click()
        XCTAssertEqual(historyTab.value as? Int, 1, "the History tab is selected")
        XCTAssertTrue(app.staticTexts["Cleanup history"].waitForExistence(timeout: 5))
        // macOS 15 folds the row's text into its disclosure control's label.
        let recorded = NSPredicate(format: "value CONTAINS 'to Trash' OR label CONTAINS 'to Trash'")
        XCTAssertTrue(app.staticTexts.matching(recorded).firstMatch.waitForExistence(timeout: 5)
                      || app.disclosureTriangles.matching(recorded).firstMatch.exists, "the cleanup is recorded in history")
    }

    /// Fixture runs never execute commands (the tool isn't resolved), so confirming is safe here.
    func testPermanentCleanupIsOptInAndNeedsConfirmation() throws {
        let cache = fixture.appendingPathComponent(".cache/uv/archive/data.bin")
        try write(cache, megabytes: 220, daysOld: 10)
        let app = launch()
        openStorage(app)
        app.buttons["scanStorage"].click()
        XCTAssertTrue(app.buttons["reviewAllCleanup"].waitForExistence(timeout: 60))
        app.buttons["reviewAllCleanup"].click()
        let toggle = app.checkBoxes["Include uv cache clean"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 30), "the permanent command is listed")
        XCTAssertEqual(toggle.value as? Int, 0, "permanent commands start unticked")
        XCTAssertTrue(app.staticTexts["Moves to the Trash"].exists)
        XCTAssertTrue(app.staticTexts["Deletes permanently"].exists)
        XCTAssertEqual(app.buttons["confirmCleanup"].label, "Move 1 Item to Trash")
        toggle.click()
        XCTAssertEqual(app.buttons["confirmCleanup"].label, "Trash 1, Delete 1 Permanently…")
        app.buttons["confirmCleanup"].click()
        let delete = app.buttons["Delete Permanently"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "permanent deletion asks again")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value CONTAINS '.cache/uv' AND value CONTAINS 'about'")).firstMatch.exists,
                      "the confirmation names the location and estimate")
        // Cancelling the confirmation, then the review, changes nothing.
        app.typeKey(.escape, modifierFlags: [])
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: delete)
        waitForExpectations(timeout: 5)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.appendingPathComponent("Library/Developer/Xcode/DerivedData/OldProject-abcdefghijklmnopqrstuvwxyz").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.appendingPathComponent(".FakeTrash").path))
    }

    /// A move that fails is reported, leaves the item in place, and works once the cause is fixed.
    /// An item locked in Finder is refused in the review instead.
    func testFailedItemIsReportedAndCanBeRetried() throws {
        let project = fixture.appendingPathComponent("Library/Developer/Xcode/DerivedData/OldProject-abcdefghijklmnopqrstuvwxyz").path
        let locked = fixture.appendingPathComponent("Library/Developer/Xcode/DerivedData/Locked-abcdefghijklmnopqrstuvwxyz")
        try write(locked.appendingPathComponent("data.bin"), megabytes: 5, daysOld: 10)
        XCTAssertEqual(chflags(locked.path, UInt32(UF_IMMUTABLE)), 0)
        // A Trash that can't be written to makes the move itself fail.
        let trash = fixture.appendingPathComponent(".FakeTrash").path
        try FileManager.default.createDirectory(atPath: trash, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o555])
        defer { chflags(locked.path, 0); chmod(trash, 0o755) }
        let app = launch()
        openStorage(app)
        app.buttons["scanStorage"].click()
        func cleanUp() {
            XCTAssertTrue(app.buttons["reviewAllCleanup"].waitForExistence(timeout: 60))
            app.buttons["reviewAllCleanup"].click()
            let confirm = app.buttons["confirmCleanup"]
            XCTAssertTrue(confirm.waitForExistence(timeout: 30))
            expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: confirm)
            waitForExpectations(timeout: 30)
            XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value CONTAINS 'locked in Finder'")).firstMatch.exists)
            confirm.click()
        }
        cleanUp()
        XCTAssertTrue(app.staticTexts["Cleanup finished with 1 item not completed"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Failed"].exists)
        XCTAssertFalse(app.buttons["Show Trash"].exists, "nothing was moved, so no Trash link")
        XCTAssertTrue(FileManager.default.fileExists(atPath: project))
        app.buttons["Done"].click()
        chmod(trash, 0o755)
        cleanUp()
        XCTAssertTrue(app.staticTexts["Cleanup finished"].waitForExistence(timeout: 30), "the same item can be cleaned after the cause is fixed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: project))
        XCTAssertTrue(FileManager.default.fileExists(atPath: locked.path), "the locked folder stays")
    }

    /// A folder holding a release bundle, and build folders inside projects, start unticked and say why.
    func testReleaseFilesAndProjectBuildsStartUnticked() throws {
        let bundle = fixture.appendingPathComponent("Library/Developer/Xcode/DerivedData/Shipped-abcdefghijklmnopqrstuvwxyz/outputs/app-release.aab")
        try write(bundle, megabytes: 60, daysOld: 40)
        let build = fixture.appendingPathComponent("Code/App/DerivedData-mac/data.bin")
        try write(build, megabytes: 520, daysOld: 40)
        let app = launch()
        openStorage(app)
        app.buttons["scanStorage"].click()
        XCTAssertTrue(app.buttons["reviewAllCleanup"].waitForExistence(timeout: 60))
        app.buttons["reviewAllCleanup"].click()
        let old = app.checkBoxes["Include OldProject"]
        XCTAssertTrue(old.waitForExistence(timeout: 30))
        XCTAssertEqual(old.value as? Int, 1)
        XCTAssertEqual(app.checkBoxes["Include Shipped"].value as? Int, 0, "a release bundle keeps its folder unticked")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value CONTAINS 'Contains app-release.aab'")).firstMatch.exists)
        let project = app.checkBoxes["Include App · DerivedData-mac"]
        XCTAssertTrue(project.waitForExistence(timeout: 5), "the project's build folder is offered")
        XCTAssertEqual(project.value as? Int, 0, "build folders inside projects start unticked")
        XCTAssertEqual(app.buttons["confirmCleanup"].label, "Move 1 Item to Trash")
        old.click()
        XCTAssertEqual(app.buttons["confirmCleanup"].label, "Nothing Selected")
        XCTAssertFalse(app.buttons["confirmCleanup"].isEnabled)
        app.buttons["Cancel"].firstMatch.click()
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: build.path))
    }

    func testStorageAlertShowsMenuBarAndOpensStorage() {
        // A threshold above any real disk makes the storage alert active immediately (this run only).
        let app = launch(["-storageAlertThreshold", "100000", "-menuBarMode", "alerts"])
        let item = app.statusItems.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 15), "an active storage alert inserts the menu bar item")
        item.click()
        let review = app.buttons["Review Storage"]
        XCTAssertTrue(review.waitForExistence(timeout: 5), "the menu bar panel offers Review Storage")
        review.click()
        XCTAssertTrue(app.buttons["scanStorage"].waitForExistence(timeout: 5), "Review Storage opens the Storage page")
    }

    func testRunningXcodeBlocksDerivedDataCleanup() {
        // The fixture's simulated process list says xcodebuild is running.
        let app = launch(["-MacPulseFixtureRunning", "xcodebuild"])
        openStorage(app)
        app.buttons["scanStorage"].click()
        let review = app.buttons["reviewAllCleanup"]
        XCTAssertTrue(review.waitForExistence(timeout: 60))
        review.click()
        let blocked = app.staticTexts.containing(NSPredicate(format: "value CONTAINS 'Quit Xcode first'")).firstMatch
        XCTAssertTrue(blocked.waitForExistence(timeout: 30), "the review explains that Xcode must quit first")
        XCTAssertFalse(app.buttons["confirmCleanup"].isEnabled, "nothing can be cleaned while its tool runs")
        app.buttons["Cancel"].click()
        let derived = fixture.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        XCTAssertTrue(FileManager.default.fileExists(atPath: derived.appendingPathComponent("OldProject-abcdefghijklmnopqrstuvwxyz").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.appendingPathComponent(".FakeTrash").path))
    }

    /// Settings in fixture runs go to a separate test suite, so this never changes the installed app's settings.
    func testThresholdSettingUpdatesStoragePageAndPersists() {
        var app = launch()
        openStorage(app)
        XCTAssertTrue(thresholdText(app, "10").waitForExistence(timeout: 5), "a fresh test suite starts at the 10 GB default")

        app.typeKey(",", modifierFlags: .command)
        var picker = app.popUpButtons["storageAlertThreshold"]
        if !picker.waitForExistence(timeout: 5) { print("TREE-SETTINGS\n" + app.debugDescription) }
        XCTAssertTrue(picker.exists, "Settings shows the storage threshold picker")
        XCTAssertEqual(picker.label, "Alert when available storage is below", "VoiceOver hears what the picker controls")
        XCTAssertEqual(picker.value as? String, "10 GB")
        picker.click()
        app.menuItems["20 GB"].click()
        XCTAssertEqual(picker.value as? String, "20 GB")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(thresholdText(app, "20").waitForExistence(timeout: 5), "the Storage page follows the new threshold")

        app.terminate()
        app = launch(["-MacPulseKeepTestSettings", "YES"])
        openStorage(app)
        XCTAssertTrue(thresholdText(app, "20").waitForExistence(timeout: 5), "the threshold persists across launches")
        app.typeKey(",", modifierFlags: .command)
        picker = app.popUpButtons["storageAlertThreshold"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertEqual(picker.value as? String, "20 GB")
    }

    private func thresholdText(_ app: XCUIApplication, _ gigabytes: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "value CONTAINS %@", "below \(gigabytes) GB")).firstMatch
    }
}
