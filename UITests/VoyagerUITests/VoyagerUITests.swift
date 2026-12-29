// SPDX-License-Identifier: GPL-3.0-only

import XCTest

final class VoyagerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchSeededApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest", "--uitest-seed"]
        app.launch()
        return app
    }

    func testHomeScreenSectionsAndSearchNavigation() {
        let app = launchSeededApp()
        XCTAssertTrue(app.navigationBars["Voyager"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["home-section-storage"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["home-section-quick-access"].exists)

        // Search shared storage from Home
        let searchField = app.textFields["home-search-field"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        searchField.tap()
        searchField.typeText("readme")
        app.buttons["home-search-submit-button"].tap()
        XCTAssertTrue(app.navigationBars["Search shared storage"].waitForExistence(timeout: 8))
    }

    func testBrowserLocalFileCreationRenameTrashAndRestore() {
        let app = launchSeededApp()
        XCTAssertTrue(app.navigationBars["Voyager"].waitForExistence(timeout: 10))

        // Open Browse tab
        app.tabBars.buttons["Browse"].tap()
        XCTAssertTrue(app.buttons["browser-more-menu"].waitForExistence(timeout: 8))

        // Open seeded Notes folder
        let notesRow = app.otherElements["file-row-Notes"]
        XCTAssertTrue(notesRow.waitForExistence(timeout: 8))
        notesRow.tap()
        XCTAssertTrue(app.otherElements["file-row-readme.txt"].waitForExistence(timeout: 8))

        // Create a new file in Notes via menu
        app.buttons["browser-more-menu"].tap()
        let newFileButton = app.buttons["browser-menu-new-file"]
        XCTAssertTrue(newFileButton.waitForExistence(timeout: 5))
        newFileButton.tap()
        let fileNameField = app.textFields["new-file-name-field"]
        XCTAssertTrue(fileNameField.waitForExistence(timeout: 5))
        fileNameField.typeText("uitest-note.txt")
        app.buttons["new-file-confirm-button"].tap()

        let createdRow = app.otherElements["file-row-uitest-note.txt"]
        XCTAssertTrue(createdRow.waitForExistence(timeout: 8))

        // Select via long press and delete to trash
        createdRow.press(forDuration: 1.2)
        let deleteButton = app.buttons["selection-delete-button"]
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 5))
        deleteButton.tap()

        let trashConfirm = app.buttons["confirm-move-to-trash-button"]
        XCTAssertTrue(trashConfirm.waitForExistence(timeout: 5))
        trashConfirm.tap()

        // Verify removed from Notes
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: createdRow)
        waitForExpectations(timeout: 8)

        // Open Trash tab and restore
        app.tabBars.buttons["Trash"].tap()
        let restoreButton = app.buttons["trash-restore-uitest-note.txt"]
        XCTAssertTrue(restoreButton.waitForExistence(timeout: 8))
        restoreButton.tap()
        XCTAssertTrue(app.staticTexts["Trash is empty"].waitForExistence(timeout: 8))
    }

    func testBrowserSearchFilterAndGridToggle() {
        let app = launchSeededApp()
        XCTAssertTrue(app.navigationBars["Voyager"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Browse"].tap()

        let searchField = app.textFields["browser-search-field"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 8))
        searchField.tap()
        searchField.typeText("Notes")
        XCTAssertTrue(app.otherElements["file-row-Notes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["file-row-Samples"].exists)

        // Toggle Grid view and back to List view
        let gridToggle = app.buttons["browser-grid-toggle-button"]
        XCTAssertTrue(gridToggle.waitForExistence(timeout: 5))
        gridToggle.tap()
        gridToggle.tap()
    }

    func testStorageAnalysisRecentsAndSettings() {
        let app = launchSeededApp()
        XCTAssertTrue(app.navigationBars["Voyager"].waitForExistence(timeout: 10))

        // Storage analysis tab
        app.tabBars.buttons["Storage"].tap()
        XCTAssertTrue(app.navigationBars["Manage storage"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Space overview"].waitForExistence(timeout: 8))

        // Recents tab
        app.tabBars.buttons["Recents"].tap()
        XCTAssertTrue(app.navigationBars["Recent files"].waitForExistence(timeout: 8))

        // Settings tab
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        app.navigationBars["Settings"].buttons.element(boundBy: 0).exists
        let remoteToggle = app.switches["settings-show-hidden-toggle"]
        XCTAssertTrue(remoteToggle.waitForExistence(timeout: 5))
        remoteToggle.tap()

        // Open Remote connections via Settings link
        let remoteLink = app.buttons["settings-remote-connections-link"]
        if remoteLink.waitForExistence(timeout: 3) {
            remoteLink.tap()
            XCTAssertTrue(app.navigationBars["Remote connections"].waitForExistence(timeout: 6))
            app.buttons["connections-add-button"].tap()
            XCTAssertTrue(app.navigationBars["New connection"].waitForExistence(timeout: 6))
            app.buttons["connection-cancel-button"].tap()
        }
    }

    func testConnectionEditorValidationAndSave() {
        let app = launchSeededApp()
        XCTAssertTrue(app.navigationBars["Voyager"].waitForExistence(timeout: 10))
        app.buttons["home-add-connection-button"].tap()
        XCTAssertTrue(app.navigationBars["New connection"].waitForExistence(timeout: 8))

        // Attempt save empty -> validation errors
        app.buttons["connection-save-button"].tap()
        XCTAssertTrue(app.staticTexts["Connection name is required"].waitForExistence(timeout: 5))

        app.textFields["connection-name-field"].tap()
        app.textFields["connection-name-field"].typeText("Home NAS")
        app.textFields["connection-host-field"].tap()
        app.textFields["connection-host-field"].typeText("192.168.1.50")
        app.textFields["connection-username-field"].tap()
        app.textFields["connection-username-field"].typeText("admin")
        app.buttons["connection-save-button"].tap()

        let homeConn = app.buttons["home-connection-Home NAS"]
        XCTAssertTrue(homeConn.waitForExistence(timeout: 8))
    }

    func testSessionsSheetAndDuplicatesScreen() {
        let app = launchSeededApp()
        XCTAssertTrue(app.navigationBars["Voyager"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Browse"].tap()
        XCTAssertTrue(app.buttons["browser-more-menu"].waitForExistence(timeout: 8))
        app.buttons["browser-more-menu"].tap()
        let sessionsButton = app.buttons["browser-menu-sessions"]
        XCTAssertTrue(sessionsButton.waitForExistence(timeout: 5))
        sessionsButton.tap()
        XCTAssertTrue(app.navigationBars["Sessions"].waitForExistence(timeout: 6))
        app.buttons["sessions-sheet-close-button"].tap()

        // Duplicates screen from Home
        app.tabBars.buttons["Home"].tap()
        let dupLink = app.buttons["home-duplicates-link"]
        if dupLink.waitForExistence(timeout: 3) {
            dupLink.tap()
            XCTAssertTrue(app.navigationBars["Duplicate files"].waitForExistence(timeout: 8))
        }
    }
}
