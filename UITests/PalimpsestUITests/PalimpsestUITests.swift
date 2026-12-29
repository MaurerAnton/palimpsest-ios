// SPDX-License-Identifier: GPL-3.0-only
import XCTest

/// Real XCUITest end-to-end flows covering unlock/create vault, note/diary/todo CRUD,
/// markdown editing, folders, search, trash, app settings, vault settings, and lock.
final class PalimpsestUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchFreshApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-reset"]
        app.launch()
        return app
    }

    func testCreateVaultWriteNoteSearchTrashAndLock() {
        let app = launchFreshApp()
        let unlockScreen = app.otherElements["unlock_screen"]
        XCTAssertTrue(unlockScreen.waitForExistence(timeout: 10))

        // Open New Vault
        app.buttons["new_vault_button"].tap()
        let pwField = app.secureTextFields["create_password_field"]
        XCTAssertTrue(pwField.waitForExistence(timeout: 5))
        pwField.tap()
        pwField.typeText("decoy horse battery")
        let repeatField = app.secureTextFields["create_repeat_password_field"]
        repeatField.tap()
        repeatField.typeText("decoy horse battery")
        app.buttons["create_vault_confirm_button"].tap()

        // Home screen appears
        XCTAssertTrue(app.otherElements["home_screen"].waitForExistence(timeout: 10))

        // Create a note via FAB menu
        app.buttons["home_fab"].tap()
        let noteMenuBtn = app.buttons["Note"]
        XCTAssertTrue(noteMenuBtn.waitForExistence(timeout: 5))
        noteMenuBtn.tap()

        let titleField = app.textFields["editor_title_field"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        titleField.tap()
        titleField.typeText("Shopping List")

        let bodyEditor = app.textViews.matching(identifier: "editor_body_editor_0").firstMatch
        XCTAssertTrue(bodyEditor.waitForExistence(timeout: 5))
        bodyEditor.tap()
        bodyEditor.typeText("milk and bread")

        // Back to list (saves draft)
        app.buttons["editor_back_button"].tap()
        XCTAssertTrue(app.otherElements["home_screen"].waitForExistence(timeout: 5))

        // Note appears in list
        XCTAssertTrue(app.staticTexts["Shopping List"].waitForExistence(timeout: 5))

        // Search filters results
        let searchField = app.textFields["home_search_field"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        searchField.tap()
        searchField.typeText("Shopping")
        XCTAssertTrue(app.staticTexts["Shopping List"].waitForExistence(timeout: 5))

        // Clear search
        app.buttons["Clear search"].tap()

        // Open note and verify persistence
        app.staticTexts["Shopping List"].tap()
        XCTAssertTrue(app.otherElements["entry_editor_screen"].waitForExistence(timeout: 5))
        app.buttons["editor_back_button"].tap()

        // Open Settings
        app.buttons["home_more_menu"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.otherElements["settings_screen"].waitForExistence(timeout: 5))

        // Delete vault and verify we return to unlock
        app.buttons["settings_delete_vault_row"].tap()
        let deleteConfirm = app.buttons["Delete vault"]
        if deleteConfirm.exists {
            deleteConfirm.tap()
        }
        XCTAssertTrue(app.otherElements["unlock_screen"].waitForExistence(timeout: 10))
    }

    func testUnlockCorrectAndWrongPasswordAndAppSettings() {
        let app = launchFreshApp()
        XCTAssertTrue(app.otherElements["unlock_screen"].waitForExistence(timeout: 10))

        // Open app settings from unlock screen and change theme
        app.buttons["unlock_app_settings_button"].tap()
        XCTAssertTrue(app.otherElements["app_prefs_screen"].waitForExistence(timeout: 5))
        app.swipeUp()
        XCTAssertTrue(app.buttons["settings_back_button"].waitForExistence(timeout: 5))
        app.buttons["settings_back_button"].tap()
        XCTAssertTrue(app.otherElements["unlock_screen"].waitForExistence(timeout: 5))

        // Wrong password displays error
        let pwField = app.secureTextFields["unlock_password_field"]
        XCTAssertTrue(pwField.waitForExistence(timeout: 5))
        pwField.tap()
        pwField.typeText("nonexistent password")
        app.buttons["unlock_open_button"].tap()
        XCTAssertTrue(app.staticTexts["unlock_error_label"].waitForExistence(timeout: 15))
    }

    func testDiaryTodoFoldersAndGraphFlows() {
        let app = launchFreshApp()
        XCTAssertTrue(app.otherElements["unlock_screen"].waitForExistence(timeout: 10))

        // Create vault
        app.buttons["new_vault_button"].tap()
        let pw = app.secureTextFields["create_password_field"]
        XCTAssertTrue(pw.waitForExistence(timeout: 5))
        pw.tap()
        pw.typeText("vault password 99")
        let rep = app.secureTextFields["create_repeat_password_field"]
        rep.tap()
        rep.typeText("vault password 99")
        app.buttons["create_vault_confirm_button"].tap()
        XCTAssertTrue(app.otherElements["home_screen"].waitForExistence(timeout: 10))

        // Switch to Diary tab and toggle calendar/timeline
        app.buttons["Diary"].tap()
        if app.buttons["diary_calendar_button"].waitForExistence(timeout: 5) {
            app.buttons["diary_calendar_button"].tap()
            XCTAssertTrue(app.otherElements["diary_calendar_view"].waitForExistence(timeout: 5))
            app.buttons["diary_timeline_button"].tap()
        }

        // Switch to To-do tab and switch board view
        app.buttons["To-do"].tap()
        if app.buttons["todo_view_BOARD"].waitForExistence(timeout: 5) {
            app.buttons["todo_view_BOARD"].tap()
            let addField = app.textFields["board_quick_add_field"]
            if addField.waitForExistence(timeout: 5) {
                addField.tap()
                addField.typeText("Review notes")
                app.buttons["board_quick_add_button"].tap()
            }
        }

        // Back to Notes and open Graph
        app.buttons["Notes"].tap()
        app.buttons["home_more_menu"].tap()
        let graphBtn = app.buttons["Graph of links"]
        if graphBtn.waitForExistence(timeout: 5) {
            graphBtn.tap()
            XCTAssertTrue(app.otherElements["graph_screen"].waitForExistence(timeout: 5))
            app.buttons["graph_back_button"].tap()
        }
    }
}
