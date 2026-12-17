import XCTest

final class ArchiveFlowTests: XCTestCase {
    @MainActor
    func testSignInSearchAndSendToSharedArchive() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-archive-server", "http://127.0.0.1:3414"]
        app.launch()
        let settings = app.buttons["Archive settings"]
        if settings.waitForExistence(timeout: 3) {
            settings.tap()
            app.buttons["Sign out"].tap()
        }
        let password = app.secureTextFields["password"]
        XCTAssertTrue(password.waitForExistence(timeout: 12))
        password.tap()
        password.typeText("ArchiveSimulatorFixture")
        app.buttons["Open archive"].tap()

        let search = app.textFields["search"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        let composer = app.descendants(matching: .any).matching(identifier: "composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10))

        app.buttons["Add attachment or category"].tap()
        app.buttons["Photo library"].tap()
        let cancelPicker = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancelPicker.waitForExistence(timeout: 10))
        cancelPicker.tap()
        app.buttons["Choose photos"].tap()
        XCTAssertTrue(cancelPicker.waitForExistence(timeout: 10))
        let libraryPhoto = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", "Photo,")).firstMatch
        XCTAssertTrue(libraryPhoto.waitForExistence(timeout: 10))
        libraryPhoto.tap()
        let addPhoto = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "Add"])).firstMatch
        XCTAssertTrue(addPhoto.waitForExistence(timeout: 5))
        XCTAssertTrue(addPhoto.isEnabled)
        addPhoto.tap()
        let draftPhoto = app.buttons["Remove photo 1"]
        XCTAssertTrue(draftPhoto.waitForExistence(timeout: 10))
        draftPhoto.tap()

        let clipboardPhoto = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        let photoCaption = "Pasted image verification"
        composer.tap()
        composer.typeText(photoCaption)
        UIPasteboard.general.image = clipboardPhoto
        pasteIntoComposer(composer, in: app)
        XCTAssertTrue(draftPhoto.waitForExistence(timeout: 10))
        XCTAssertEqual(composer.value as? String, photoCaption)
        app.buttons["Send message"].tap()
        XCTAssertTrue(app.staticTexts[photoCaption].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["Unsorted"].exists)

        composer.tap()
        let note = "iOS shared archive verification"
        UIPasteboard.general.string = note
        pasteIntoComposer(composer, in: app)
        XCTAssertEqual(composer.value as? String, note)
        app.buttons["Send message"].tap()
        let lastMessage = app.staticTexts[note]
        XCTAssertTrue(lastMessage.waitForExistence(timeout: 15))
        search.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 6))
        XCTAssertGreaterThan(keyboard.frame.height, 100, "Use the software keyboard for the layout check")
        XCTAssertLessThanOrEqual(lastMessage.frame.maxY, keyboard.frame.minY,
                                 "The newest message should stay above the search keyboard")
        search.typeText(note)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "result-")).firstMatch.waitForExistence(timeout: 12))
        XCTAssertLessThanOrEqual(app.staticTexts[note].frame.maxY, keyboard.frame.minY)

        app.buttons["Clear search"].tap()
        search.tap()
        search.typeText("WK-001")
        let match = app.buttons["result-WK-001"]
        XCTAssertTrue(match.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["1 match"].exists)
        match.tap()
        let photo = app.buttons["Open photo WK-001"]
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["WK-001"].exists, "The chat should hide message IDs")
        XCTAssertTrue(app.staticTexts["Work & Projects"].firstMatch.exists)
        photo.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()

        let latest = app.buttons["Jump to latest"]
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        XCTAssertEqual(latest.frame.midX, app.frame.midX, accuracy: 2)
        latest.tap()
        XCTAssertTrue(lastMessage.waitForExistence(timeout: 10))
        XCTAssertTrue(lastMessage.isHittable)

        let timeline = app.scrollViews.firstMatch
        timeline.swipeDown(velocity: .fast)
        if !latest.exists { timeline.swipeDown(velocity: .fast) }
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        latest.tap()
        XCTAssertTrue(lastMessage.waitForExistence(timeout: 10))
        XCTAssertTrue(lastMessage.isHittable)

        app.terminate()
        app.launch()
        XCTAssertTrue(search.waitForExistence(timeout: 15), "A saved session should survive relaunch")
        search.tap()
        search.typeText(note)
        XCTAssertTrue(app.staticTexts["1 match"].waitForExistence(timeout: 15))
    }

    @MainActor
    private func pasteIntoComposer(_ composer: XCUIElement, in app: XCUIApplication) {
        composer.press(forDuration: 1)
        let paste = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Paste")).firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        let allowPaste = app.alerts.buttons["Allow Paste"]
        if allowPaste.exists { allowPaste.tap() }
    }
}
