import XCTest

@MainActor
final class SlopLinkMultiEnvironmentUITests: SlopLinkUITestCase {
    private let studioProfileID = "9b0c77b2-34fd-48b8-9357-ae028e360101"
    private let labProfileID = "9b0c77b2-34fd-48b8-9357-ae028e360102"
    private let sharedThreadID = "thread-shared"

    func testEnvironmentFilterChangesVisibilityWithoutChangingActiveThread() throws {
        let app = launchDemo(
            additionalArguments: ["-threadListV2Enabled", "YES"],
            additionalEnvironment: [
                "SLOPLINK_UI_TEST_MULTI_ENVIRONMENTS": "1"
            ]
        )
        closeWorkspaceToolsIfNeeded(in: app)

        let studioThread = threadRow(profileID: studioProfileID, in: app)
        let labThread = threadRow(profileID: labProfileID, in: app)
        let studioDetail = app.navigationBars["Prepare the Studio release"]

        XCTAssertTrue(studioThread.waitForExistence(timeout: 8))
        XCTAssertTrue(labThread.waitForExistence(timeout: 4))
        XCTAssertTrue(studioDetail.waitForExistence(timeout: 4))
        XCTAssertTrue(studioThread.isSelected)
        XCTAssertEqual(studioThread.label, "Prepare the Studio release")
        XCTAssertEqual(labThread.label, "Build the Lab prototype")

        let filterMenu = app.buttons["sidebar-filter-menu"]
        XCTAssertTrue(filterMenu.waitForExistence(timeout: 4))
        filterMenu.tap()

        let environmentMenu = app.buttons["Environment"]
        XCTAssertTrue(environmentMenu.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Project"].waitForExistence(timeout: 4))
        environmentMenu.tap()

        let labFilter = app.buttons["Lab"]
        XCTAssertTrue(labFilter.waitForExistence(timeout: 4))
        labFilter.tap()

        XCTAssertTrue(studioThread.waitForNonExistence(timeout: 4))
        XCTAssertTrue(labThread.waitForExistence(timeout: 4))
        XCTAssertTrue(
            studioDetail.waitForExistence(timeout: 4),
            "Filtering the sidebar must not switch the active Studio thread"
        )
        XCTAssertFalse(labThread.isSelected)

        filterMenu.tap()
        XCTAssertTrue(environmentMenu.waitForExistence(timeout: 4))
        environmentMenu.tap()
        let allEnvironments = app.buttons["All environments"]
        XCTAssertTrue(allEnvironments.waitForExistence(timeout: 4))
        allEnvironments.tap()

        XCTAssertTrue(studioThread.waitForExistence(timeout: 4))
        XCTAssertTrue(labThread.waitForExistence(timeout: 4))
        XCTAssertTrue(studioDetail.waitForExistence(timeout: 4))
        XCTAssertTrue(studioThread.isSelected)

        filterMenu.tap()
        let projectMenu = app.buttons["Project"]
        XCTAssertTrue(projectMenu.waitForExistence(timeout: 4))
        projectMenu.tap()
        XCTAssertTrue(app.buttons["client-app"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["side-project"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["client-app — Studio"].exists)
        XCTAssertFalse(app.buttons["side-project — Lab"].exists)
        app.buttons["side-project"].tap()

        XCTAssertTrue(studioThread.waitForNonExistence(timeout: 4))
        XCTAssertTrue(labThread.waitForExistence(timeout: 4))
        XCTAssertTrue(studioDetail.waitForExistence(timeout: 4))

        filterMenu.tap()
        XCTAssertTrue(projectMenu.waitForExistence(timeout: 4))
        projectMenu.tap()
        let allProjects = app.buttons["All projects"]
        XCTAssertTrue(allProjects.waitForExistence(timeout: 4))
        allProjects.tap()
        XCTAssertTrue(studioThread.waitForExistence(timeout: 4))
    }

    private func threadRow(
        profileID: String,
        in app: XCUIApplication
    ) -> XCUIElement {
        app.descendants(matching: .any)[
            "task-\(profileID)-\(sharedThreadID)"
        ].firstMatch
    }
}
