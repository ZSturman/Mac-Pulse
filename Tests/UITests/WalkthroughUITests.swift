import XCTest

/// Walks through the main workflows like a user and captures screenshots of the real app.
/// Takes about seven minutes (the charts need five to fill), so it runs only when asked: ./scripts/capture-screenshots.sh
/// Storage uses generated sample folders; CPU, memory, and process readings are this Mac's own. Review before publishing.
final class WalkthroughUITests: XCTestCase {
    private var fixture: URL!

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MACPULSE_WALKTHROUGH"] == "1", "run scripts/capture-screenshots.sh")
        continueAfterFailure = true
        fixture = FileManager.default.temporaryDirectory.appendingPathComponent("MacPulseWalkthrough-\(UUID().uuidString)")
        let samples: [(String, Int, Double)] = [
            ("Library/Developer/Xcode/DerivedData/WeatherApp-abcdefghijklmnopqrstuvwxyz/Index/data.bin", 420, 21),
            ("Library/Developer/Xcode/DerivedData/RecipeBook-abcdefghijklmnopqrstuvwxyz/Index/data.bin", 310, 34),
            ("Library/Developer/Xcode/DerivedData/TrailMap-abcdefghijklmnopqrstuvwxyz/Index/data.bin", 180, 0),
            (".cache/uv/archive/data.bin", 240, 12), ("Library/Caches/Yarn/v6/data.bin", 160, 40),
            ("Movies/Holiday.mov", 130, 500), ("Documents/notes.bin", 2, 10),
        ]
        for (path, megabytes, days) in samples {
            let url = fixture.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: UInt8(megabytes % 251), count: megabytes << 20).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: url.path)
        }
    }

    override func tearDownWithError() throws { if let fixture { try? FileManager.default.removeItem(at: fixture) } }

    private func keep(_ element: XCUIElement, _ name: String) {
        let attachment = XCTAttachment(screenshot: element.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func text(_ app: XCUIApplication, contains value: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "value CONTAINS[c] %@ OR label CONTAINS[c] %@", value, value)).firstMatch
    }

    func testWalkthrough() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-MacPulseStorageFixture", fixture.path,
                               "-alertNotifications", "NO", "-menuBarMode", "always"]
        app.launch()
        let window = app.windows.firstMatch
        func go(_ page: String) { app.staticTexts[page].firstMatch.click() }

        // Processes: search for the known CPU load the script started, open its details, and sort by memory.
        go("Processes")
        let search = app.descendants(matching: .searchField).firstMatch.exists
            ? app.searchFields.firstMatch : app.textFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.click()
        search.typeText("mpburn")
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS 'mpburn'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the known busy process is found by name")
        sleep(5)
        print("WALK burner row: \(row.label)")
        row.click()
        sleep(1)
        XCTAssertTrue(text(app, contains: "PID").exists, "details show the PID")
        keep(window, "process-details")
        app.typeKey(.escape, modifierFlags: [])

        go("Background Tasks")
        sleep(5)
        XCTAssertTrue(app.buttons["Refresh"].firstMatch.exists)
        keep(window, "background-tasks")
        go("How to read your Mac")
        sleep(1)
        XCTAssertTrue(text(app, contains: "after you review and confirm").exists, "the guide describes confirmed cleanup")
        keep(window, "guide")

        // Pause and resume.
        go("Overview")
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["Resume Monitoring"].firstMatch.waitForExistence(timeout: 5), "monitoring pauses")
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["Pause Monitoring"].firstMatch.waitForExistence(timeout: 5), "monitoring resumes")

        // Settings.
        app.typeKey(",", modifierFlags: .command)
        sleep(2)
        let settings = app.windows.matching(NSPredicate(format: "identifier CONTAINS 'Settings'")).firstMatch
        if settings.exists { keep(settings, "settings") }
        app.typeKey("w", modifierFlags: .command)

        // Storage: scan, suggestions, review, cancel.
        go("Storage")
        app.buttons["scanStorage"].click()
        let review = app.buttons["reviewAllCleanup"]
        XCTAssertTrue(review.waitForExistence(timeout: 90))
        sleep(3)
        keep(window, "storage")
        review.click()
        XCTAssertTrue(app.staticTexts["Deletes permanently"].waitForExistence(timeout: 30))
        XCTAssertEqual(app.checkBoxes["Include uv cache clean"].value as? Int, 0)
        sleep(1)
        keep(window, "cleanup-review")
        app.buttons["Cancel"].firstMatch.click()
        // The page behind the sheet is rebuilt as it closes; wait before using it.
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.staticTexts["Deletes permanently"])
        waitForExpectations(timeout: 10)
        sleep(1)
        for tab in ["Breakdown", "Large & Old", "Duplicates", "History"] {
            let button = app.radioButtons[tab]
            XCTAssertTrue(button.exists, "\(tab) tab")
            button.click()
            sleep(1)
        }

        // Overview with full five-minute charts.
        go("Overview")
        sleep(305)
        window.hover()
        keep(window, "overview")

        // Menu bar panel, then reopen a closed dashboard from it.
        app.typeKey("w", modifierFlags: .command)
        sleep(2)
        let item = app.statusItems.firstMatch
        XCTAssertTrue(item.exists, "Always keeps the menu bar item after the window closes")
        item.click()
        let open = app.buttons["Open Dashboard"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        let panel = app.windows.containing(.button, identifier: "Open Dashboard").firstMatch
        let dialog = app.dialogs.firstMatch
        keep(panel.exists ? panel : dialog.exists ? dialog : open, "menu-bar")
        open.click()
        XCTAssertTrue(app.staticTexts["Overview"].firstMatch.waitForExistence(timeout: 5), "the menu bar reopens the dashboard")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.appendingPathComponent(".cache/uv/archive/data.bin").path))
    }
}
