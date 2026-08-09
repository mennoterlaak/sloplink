import XCTest

@MainActor
class SlopLinkUITestCase: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }
}

@MainActor
final class SlopLinkOnboardingUITests: SlopLinkUITestCase {
    func testFirstLaunchShowsEmptyHostsBeforeDirectAddHostForm() throws {
        let app = launchOnboarding()

        XCTAssertTrue(
            app.descendants(matching: .any)["hosts-screen"].firstMatch
                .waitForExistence(timeout: 8)
        )
        XCTAssertTrue(app.staticTexts["No Hosts Connected"].waitForExistence(timeout: 4))
        openAddHostFromEmptyState(in: app)
        XCTAssertTrue(app.navigationBars["Add Host"].waitForExistence(timeout: 8))
        XCTAssertTrue(
            app.descendants(matching: .any)["add-host-introduction"].waitForExistence(timeout: 4)
        )
        XCTAssertTrue(app.textFields["Environment name"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.textFields["Host address"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.textFields["Pairing code"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 4))
    }

    func testAddHostExplainsDirectT3Pairing() throws {
        let app = launchOnboarding()

        openAddHostFromEmptyState(in: app)
        XCTAssertTrue(app.navigationBars["Add Host"].waitForExistence(timeout: 8))
        let directPairing = app.staticTexts["Connect to T3 Code"]
        for _ in 0..<4 where !directPairing.exists {
            app.swipeUp()
        }
        XCTAssertTrue(directPairing.waitForExistence(timeout: 4))
    }

    func testAddHostFormSupportsAccessibilityTextSize() throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .landscapeLeft }

        let app = launchOnboarding(additionalEnvironment: [
            "SLOPLINK_UI_TEST_DYNAMIC_TYPE": "accessibility5"
        ])
        let window = app.windows.firstMatch
        openAddHostFromEmptyState(in: app)

        func scrollUntilHittable(_ element: XCUIElement) {
            for _ in 0..<8 where !element.isHittable {
                app.swipeUp()
            }
        }

        let controls = [
            (
                "Environment name",
                app.descendants(matching: .any)["pairing-environment-name-hit-target"]
            ),
            (
                "Host address",
                app.descendants(matching: .any)["pairing-host-hit-target"]
            ),
            (
                "Pairing code",
                app.descendants(matching: .any)["pairing-code-hit-target"]
            ),
        ]

        for (name, control) in controls {
            XCTAssertTrue(control.waitForExistence(timeout: 8))
            scrollUntilHittable(control)
            XCTAssertTrue(window.frame.intersects(control.frame))
            XCTAssertTrue(control.isHittable)
            XCTAssertGreaterThanOrEqual(
                control.frame.height,
                44,
                "\(name) must keep a 44-point minimum hit target"
            )
        }
    }

}

@MainActor
final class SlopLinkContentUITests: SlopLinkUITestCase {
    func testDemoWorkspaceLaunches() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)
        XCTAssertTrue(
            demoThread("thread-demo-1", in: app)
                .waitForExistence(timeout: 8)
        )
        XCTAssertTrue(app.buttons["sidebar-filter-menu"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["project-project-atlas-app"].exists)
        XCTAssertTrue(app.buttons["workspace-tools-toggle"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["workspace-sidebar-toggle"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["sidebar-settings-button"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["host-profile-menu"].exists)
        XCTAssertTrue(app.buttons["composer-add-menu"].waitForExistence(timeout: 4))
        let permissions = app.buttons["composer-permissions-button"]
        let model = app.buttons["composer-model-button"]
        XCTAssertTrue(permissions.waitForExistence(timeout: 4))
        XCTAssertEqual(permissions.label, "Permissions")
        XCTAssertTrue(model.waitForExistence(timeout: 4))
        XCTAssertEqual(model.label, "Model and reasoning")
        XCTAssertTrue((model.value as? String)?.contains("5.6 Sol") == true)
        XCTAssertTrue((model.value as? String)?.contains("High") == true)
        XCTAssertTrue(app.buttons["composer-microphone-button"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["composer-stop-button"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.descendants(matching: .any)["approval-approval-demo-1"].waitForExistence(timeout: 4))
    }

    func testActiveConversationShowsLocalizedReasoningAndResponseEffects() throws {
        let app = launchDemo(additionalEnvironment: [
            "SLOPLINK_UI_TEST_CHAT_MOTION": "1"
        ])
        closeWorkspaceToolsIfNeeded(in: app)

        let conversation = app.scrollViews["conversation-scroll"]
        let reasoning = app.descendants(matching: .any)[
            "timeline-item-timeline-chat-motion-reasoning"
        ].firstMatch
        let response = app.descendants(matching: .any)[
            "streaming-response-timeline-chat-motion-assistant"
        ].firstMatch
        let working = app.descendants(matching: .any)[
            "conversation-working-indicator"
        ].firstMatch
        let composer = app.descendants(matching: .any)["composer-editor-surface"].firstMatch

        XCTAssertTrue(conversation.waitForExistence(timeout: 8))
        XCTAssertTrue(reasoning.waitForExistence(timeout: 4))
        XCTAssertTrue(response.waitForExistence(timeout: 4))
        XCTAssertEqual(response.label, "Codex is responding")
        XCTAssertTrue(working.waitForExistence(timeout: 4))
        XCTAssertTrue(working.label.contains("Working"))
        XCTAssertTrue(composer.waitForExistence(timeout: 4))
        XCTAssertLessThan(working.frame.maxY, composer.frame.minY)
        XCTAssertLessThan(response.frame.maxY, composer.frame.minY)
        XCTAssertFalse(app.buttons["conversation-new-activity"].exists)

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Active conversation motion"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testActiveConversationHonorsReduceMotion() throws {
        let app = launchDemo(additionalEnvironment: [
            "SLOPLINK_UI_TEST_CHAT_MOTION": "1",
            "SLOPLINK_UI_TEST_REDUCE_MOTION": "1",
        ])
        closeWorkspaceToolsIfNeeded(in: app)

        XCTAssertTrue(app.scrollViews["conversation-scroll"].waitForExistence(timeout: 8))
        XCTAssertTrue(
            app.descendants(matching: .any)[
                "timeline-item-timeline-chat-motion-reasoning"
            ].firstMatch.waitForExistence(timeout: 4)
        )
        XCTAssertTrue(
            app.descendants(matching: .any)[
                "streaming-response-timeline-chat-motion-assistant"
            ].firstMatch.waitForExistence(timeout: 4)
        )
    }

    func testNewActivityNeverTakesScrollControlFromTheReader() throws {
        let app = launchDemo(additionalEnvironment: [
            "SLOPLINK_UI_TEST_PLAN_ACTIONS": "1",
            "SLOPLINK_UI_TEST_COMPOSER_TEXT": "Keep my reading position while this arrives",
            "SLOPLINK_UI_TEST_SCROLL_HISTORY": "1",
        ])
        closeWorkspaceToolsIfNeeded(in: app)

        let conversation = app.scrollViews["conversation-scroll"]
        let send = app.buttons["composer-send-button"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 8))
        XCTAssertTrue(waitUntilEnabled(send, timeout: 4))

        conversation.swipeDown()
        conversation.swipeDown()
        XCTAssertTrue(waitForValue(containing: "Reading earlier activity", of: conversation, timeout: 4))
        let stableItem = app.descendants(matching: .any)[
            "timeline-item-timeline-scroll-history-0"
        ].firstMatch
        XCTAssertTrue(stableItem.waitForExistence(timeout: 4))
        XCTAssertTrue(stableItem.frame.intersects(conversation.frame))
        let stableMidY = stableItem.frame.midY

        send.tap()

        let newActivity = app.buttons["conversation-new-activity"]
        XCTAssertTrue(newActivity.waitForExistence(timeout: 4))
        XCTAssertEqual(stableItem.frame.midY, stableMidY, accuracy: 8)

        newActivity.tap()
        XCTAssertTrue(newActivity.waitForNonExistence(timeout: 4))
        XCTAssertTrue(
            app.staticTexts["Demo mode is offline. Pair a host to run this request."]
                .waitForExistence(timeout: 4)
        )
    }

    func testStreamingResponseFollowsTheReaderAtTheTail() throws {
        let app = launchDemo(additionalEnvironment: [
            "SLOPLINK_UI_TEST_PLAN_ACTIONS": "1",
            "SLOPLINK_UI_TEST_COMPOSER_TEXT": "Keep the live response in view",
            "SLOPLINK_UI_TEST_SCROLL_HISTORY": "1",
            "SLOPLINK_UI_TEST_STREAMING_TAIL_FOLLOW": "1",
        ])
        closeWorkspaceToolsIfNeeded(in: app)

        let conversation = app.scrollViews["conversation-scroll"]
        let composer = app.descendants(matching: .any)["composer-editor-surface"].firstMatch
        let send = app.buttons["composer-send-button"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 8))
        XCTAssertTrue(composer.waitForExistence(timeout: 4))
        XCTAssertTrue(waitUntilEnabled(send, timeout: 4))
        XCTAssertTrue(
            waitForValue(containing: "Following latest activity", of: conversation, timeout: 4)
        )

        send.tap()

        let response = app.descendants(matching: .any)[
            "timeline-item-timeline-tail-follow-assistant"
        ].firstMatch
        XCTAssertTrue(response.waitForExistence(timeout: 4))
        XCTAssertTrue(
            waitForValue(containing: "Streaming follow check complete.", of: response, timeout: 8)
        )
        XCTAssertLessThan(response.frame.maxY, composer.frame.minY)
        XCTAssertTrue(
            waitForValue(containing: "Following latest activity", of: conversation, timeout: 4)
        )
        XCTAssertFalse(app.buttons["conversation-new-activity"].exists)
    }

    func testThreadTitleIsAlwaysLeadingAligned() throws {
        XCUIDevice.shared.orientation = .landscapeLeft

        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let title = "Build the native iPad workspace"
        let navigationBar = app.navigationBars[title]
        let titleLabel = navigationBar.staticTexts[title]
        let sidebarNavigationBar = app.navigationBars["Threads"]
        XCTAssertTrue(navigationBar.waitForExistence(timeout: 8))
        XCTAssertTrue(titleLabel.waitForExistence(timeout: 4))
        XCTAssertTrue(sidebarNavigationBar.waitForExistence(timeout: 4))

        let detailLeadingInset = titleLabel.frame.minX - sidebarNavigationBar.frame.maxX
        XCTAssertGreaterThanOrEqual(
            detailLeadingInset,
            -1,
            "The thread title must not extend left of the detail column"
        )
        XCTAssertLessThanOrEqual(
            detailLeadingInset,
            160,
            "Expected the thread title near the detail column's leading edge; inset was \(detailLeadingInset)"
        )
    }

    func testNewThreadStateIsCenteredAndActionIsStandaloneToolbarButton() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let newThreadButton = app.navigationBars.buttons["sidebar-new-thread"]
        XCTAssertTrue(newThreadButton.waitForExistence(timeout: 8))
        XCTAssertTrue(newThreadButton.isHittable)
        XCTAssertEqual(newThreadButton.label, "New Thread")
        XCTAssertEqual(app.buttons.matching(identifier: "sidebar-new-thread").count, 1)
        XCTAssertEqual(
            app.navigationBars.buttons.matching(identifier: "sidebar-new-thread").count,
            1
        )

        newThreadButton.tap()

        let emptyState = app.descendants(matching: .any)["new-thread-empty-state"].firstMatch
        let conversation = app.scrollViews.firstMatch
        let composer = app.descendants(matching: .any)["composer-editor-surface"].firstMatch
        XCTAssertTrue(emptyState.waitForExistence(timeout: 4))
        XCTAssertTrue(conversation.waitForExistence(timeout: 4))
        XCTAssertTrue(composer.waitForExistence(timeout: 4))

        let availableCenterY = conversation.frame.minY + ((composer.frame.minY - conversation.frame.minY) / 2)
        XCTAssertLessThanOrEqual(abs(emptyState.frame.midY - availableCenterY), 48)
    }

    func testNewThreadToolbarButtonSupportsCommandN() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        XCTAssertTrue(
            app.navigationBars.buttons["sidebar-new-thread"].waitForExistence(timeout: 8)
        )
        let existingThread = demoThread("thread-demo-1", in: app)
        XCTAssertTrue(existingThread.waitForExistence(timeout: 4))
        if !existingThread.isSelected {
            existingThread.tap()
        }
        XCTAssertTrue(waitUntilSelected(existingThread, timeout: 4))
        XCTAssertFalse(app.descendants(matching: .any)["new-thread-empty-state"].firstMatch.exists)

        app.typeKey("n", modifierFlags: .command)

        XCTAssertTrue(
            app.descendants(matching: .any)["new-thread-empty-state"].firstMatch
                .waitForExistence(timeout: 4)
        )
        XCTAssertTrue(app.navigationBars["New Thread"].waitForExistence(timeout: 4))
    }

    func testDetailToolbarHidesAndRestoresThreadSidebar() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let sidebarToggle = app.buttons["workspace-sidebar-toggle"]
        let thread = demoThread("thread-demo-1", in: app)
        let newThread = app.buttons["sidebar-new-thread"]
        XCTAssertTrue(sidebarToggle.waitForExistence(timeout: 8))
        XCTAssertTrue(thread.waitForExistence(timeout: 4))
        XCTAssertTrue(newThread.waitForExistence(timeout: 4))
        XCTAssertEqual(sidebarToggle.label, "Hide Thread Sidebar")

        sidebarToggle.tap()

        XCTAssertTrue(thread.waitForNonExistence(timeout: 4))
        XCTAssertTrue(newThread.waitForExistence(timeout: 4))
        XCTAssertEqual(sidebarToggle.label, "Show Thread Sidebar")

        sidebarToggle.tap()

        XCTAssertTrue(thread.waitForExistence(timeout: 4))
        XCTAssertEqual(sidebarToggle.label, "Hide Thread Sidebar")
    }

    func testAssistantMarkdownRendersInteractiveFormatting() throws {
        let app = launchDemo(additionalEnvironment: ["SLOPLINK_UI_TEST_MARKDOWN": "1"])
        closeWorkspaceToolsIfNeeded(in: app)

        XCTAssertTrue(app.staticTexts["Formatting ready"].waitForExistence(timeout: 4))

        let copy = app.buttons["chat-code-copy"]
        for _ in 0..<4 where !copy.exists { app.swipeUp() }
        XCTAssertTrue(copy.waitForExistence(timeout: 4))
        copy.tap()
        XCTAssertEqual(copy.label, "Copied")

        let readme = app.links["Open README"]
        for _ in 0..<4 where !readme.exists { app.swipeDown() }
        XCTAssertTrue(readme.waitForExistence(timeout: 4))
        readme.tap()
        XCTAssertTrue(app.descendants(matching: .any)["file-preview"].firstMatch.waitForExistence(timeout: 4))
    }

    func testAssistantMarkdownUsesComfortableVerticalRhythm() throws {
        let app = launchDemo(additionalEnvironment: ["SLOPLINK_UI_TEST_MARKDOWN": "1"])
        closeWorkspaceToolsIfNeeded(in: app)

        let firstItem = app.staticTexts["Markdown parsed"]
        let secondItem = app.staticTexts["Visual QA complete"]
        let quote = app.staticTexts["Links and controls stay available to VoiceOver."]
        XCTAssertTrue(firstItem.waitForExistence(timeout: 8))
        XCTAssertTrue(secondItem.waitForExistence(timeout: 4))
        XCTAssertTrue(quote.waitForExistence(timeout: 4))
        XCTAssertGreaterThanOrEqual(secondItem.frame.minY - firstItem.frame.maxY, 6)
        XCTAssertGreaterThanOrEqual(quote.frame.minY - secondItem.frame.maxY, 10)
    }

    func testAssistantMarkdownRendersSpacedTableAndMermaidFlow() throws {
        let app = launchDemo(additionalEnvironment: ["SLOPLINK_UI_TEST_MARKDOWN": "1"])
        closeWorkspaceToolsIfNeeded(in: app)

        let table = app.descendants(matching: .any)["chat-markdown-table"].firstMatch
        for _ in 0..<6 where !table.isHittable { app.swipeDown() }
        XCTAssertTrue(table.waitForExistence(timeout: 8))
        XCTAssertGreaterThanOrEqual(table.frame.height, 132)

        let header = app.staticTexts["Column 1: Surface"]
        let firstRow = app.staticTexts["Row 1, column 1: Tables"]
        XCTAssertTrue(header.waitForExistence(timeout: 4))
        XCTAssertTrue(firstRow.waitForExistence(timeout: 4))
        XCTAssertGreaterThanOrEqual(header.frame.width, 112)
        XCTAssertGreaterThanOrEqual(header.frame.height, 44)
        XCTAssertGreaterThanOrEqual(firstRow.frame.minY - header.frame.minY, 44)

        let mermaid = app.descendants(matching: .any)["chat-mermaid-diagram"].firstMatch
        for _ in 0..<6 where !mermaid.isHittable { app.swipeUp() }
        XCTAssertTrue(mermaid.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForValue(containing: "Rendered", of: mermaid, timeout: 20))
        XCTAssertGreaterThanOrEqual(mermaid.frame.height, 160)
    }
}

@MainActor
final class SlopLinkDocumentsUITests: SlopLinkUITestCase {
    func testPlansRenderMarkdownFormatting() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)
        openWorkspaceToolsIfNeeded(in: app)
        selectWorkspaceTool("Plans", in: app)

        XCTAssertTrue(app.staticTexts["Implementation plan"].waitForExistence(timeout: 4))
        let firstStep = app.staticTexts["Establish the secure host session"]
        let secondStep = app.staticTexts["Build the iPad workspace"]
        let thirdStep = app.staticTexts["Verify reconnect and approval flows"]
        XCTAssertTrue(firstStep.waitForExistence(timeout: 4))
        XCTAssertTrue(secondStep.waitForExistence(timeout: 4))
        XCTAssertTrue(thirdStep.waitForExistence(timeout: 4))
        XCTAssertGreaterThanOrEqual(secondStep.frame.minY - firstStep.frame.maxY, 6)
        XCTAssertGreaterThanOrEqual(thirdStep.frame.minY - secondStep.frame.maxY, 6)
    }

    func testPlanOpensFullScreenFromChatAndPlansSidebar() throws {
        let app = launchDemo(additionalEnvironment: ["SLOPLINK_UI_TEST_PLAN_ACTIONS": "1"])
        closeWorkspaceToolsIfNeeded(in: app)

        let chatExpand = app.buttons["chat-plan-full-screen-timeline-2"]
        for _ in 0..<8 where !chatExpand.isHittable { app.swipeDown() }
        XCTAssertTrue(chatExpand.waitForExistence(timeout: 8))
        XCTAssertTrue(chatExpand.isHittable)
        XCTAssertEqual(chatExpand.label, "Open plan full screen")
        let chatImplement = app.buttons["chat-plan-timeline-2-implement"]
        let chatRefinement = app.textFields["chat-plan-timeline-2-refinement-field"]
        XCTAssertTrue(chatImplement.exists)
        XCTAssertTrue(chatRefinement.exists)
        XCTAssertGreaterThan(chatImplement.frame.minY, chatRefinement.frame.maxY)
        XCTAssertLessThanOrEqual(chatExpand.frame.width, 52)
        XCTAssertGreaterThanOrEqual(chatExpand.frame.height, 44)
        XCTAssertGreaterThan(chatExpand.frame.minX, app.staticTexts["Proposed plan"].frame.maxX)
        chatExpand.tap()
        XCTAssertTrue(app.descendants(matching: .any)["plan-reader-content"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["plan-implement"].exists)
        XCTAssertFalse(app.textFields["plan-refinement-field"].exists)
        let chatReaderClose = assertFullScreenLayout(
            title: "Implementation plan",
            exitIdentifier: "plan-reader-close",
            in: app
        )
        chatReaderClose.tap()

        openWorkspaceToolsIfNeeded(in: app)
        selectWorkspaceTool("Plans", in: app)
        let sidebarExpand = app.buttons["sidebar-plan-full-screen-timeline-2"]
        XCTAssertTrue(sidebarExpand.waitForExistence(timeout: 4))
        XCTAssertTrue(sidebarExpand.isHittable)
        XCTAssertEqual(sidebarExpand.label, "Open plan full screen")
        XCTAssertLessThanOrEqual(sidebarExpand.frame.width, 52)
        XCTAssertGreaterThanOrEqual(sidebarExpand.frame.height, 44)
        sidebarExpand.tap()
        XCTAssertTrue(app.descendants(matching: .any)["plan-reader-content"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["plan-implement"].exists)
        XCTAssertFalse(app.textFields["plan-refinement-field"].exists)
        assertFullScreenLayout(
            title: "Implementation plan",
            exitIdentifier: "plan-reader-close",
            in: app
        ).tap()
    }

    func testPlanOpensFullScreenFromAccessibilityInspectorSheet() throws {
        let app = launchDemo(additionalEnvironment: [
            "SLOPLINK_UI_TEST_DYNAMIC_TYPE": "accessibility5",
            "SLOPLINK_UI_TEST_PLAN_ACTIONS": "1",
        ])
        closeWorkspaceToolsIfNeeded(in: app)
        openWorkspaceToolsIfNeeded(in: app)
        selectWorkspaceTool("Plans", in: app)

        let sidebarExpand = app.buttons["sidebar-plan-full-screen-timeline-2"]
        XCTAssertTrue(sidebarExpand.waitForExistence(timeout: 4))
        sidebarExpand.tap()
        XCTAssertTrue(app.descendants(matching: .any)["plan-reader-content"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["plan-implement"].exists)
        XCTAssertFalse(app.textFields["plan-refinement-field"].exists)
        assertFullScreenLayout(
            title: "Implementation plan",
            exitIdentifier: "plan-reader-close",
            in: app
        ).tap()
    }

    func testPlanCardCanContinueWithCustomMessage() throws {
        let app = launchDemo(additionalEnvironment: ["SLOPLINK_UI_TEST_PLAN_ACTIONS": "1"])
        closeWorkspaceToolsIfNeeded(in: app)

        let refinement = "Add rollback verification to the plan."
        let field = app.textFields["chat-plan-timeline-2-refinement-field"]
        for _ in 0..<8 where !field.isHittable { app.swipeDown() }
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertTrue(field.isHittable)
        field.tap()
        field.typeText(refinement)
        let sendRefinement = app.buttons["chat-plan-timeline-2-refinement-send"]
        XCTAssertTrue(waitUntilEnabled(sendRefinement, timeout: 4))
        sendRefinement.tap()

        let refinementMessage = app.staticTexts[refinement]
        for _ in 0..<8 where !refinementMessage.isHittable { app.swipeUp() }
        XCTAssertTrue(refinementMessage.waitForExistence(timeout: 4))
    }

    func testReviewsAndFilesUseTheSharedFullScreenLayout() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)
        openWorkspaceToolsIfNeeded(in: app)

        selectWorkspaceTool("Changes", in: app)
        let reviewPopout = app.buttons["changes-popout-button"]
        XCTAssertTrue(reviewPopout.waitForExistence(timeout: 4))
        XCTAssertEqual(reviewPopout.label, "Open review full screen")
        XCTAssertLessThanOrEqual(reviewPopout.frame.width, 52)
        XCTAssertGreaterThanOrEqual(reviewPopout.frame.height, 44)
        let changesTitle = app.descendants(matching: .any)["workspace-tool-title"].firstMatch
        XCTAssertGreaterThan(reviewPopout.frame.minX, changesTitle.frame.maxX)
        XCTAssertLessThan(abs(reviewPopout.frame.midY - changesTitle.frame.midY), 8)
        reviewPopout.tap()
        assertFullScreenLayout(
            title: "Review changes",
            exitIdentifier: "changes-popout-close",
            in: app
        ).tap()

        selectWorkspaceTool("Files", in: app)
        let filesPopout = app.buttons["files-popout-button"]
        XCTAssertTrue(filesPopout.waitForExistence(timeout: 4))
        XCTAssertEqual(filesPopout.label, "Open files full screen")
        XCTAssertLessThanOrEqual(filesPopout.frame.width, 52)
        XCTAssertGreaterThanOrEqual(filesPopout.frame.height, 44)
        let filesTitle = app.descendants(matching: .any)["workspace-tool-title"].firstMatch
        XCTAssertGreaterThan(filesPopout.frame.minX, filesTitle.frame.maxX)
        XCTAssertLessThan(abs(filesPopout.frame.midY - filesTitle.frame.midY), 8)
        filesPopout.tap()
        let filesClose = assertFullScreenLayout(
            title: "Files",
            exitIdentifier: "files-popout-close",
            in: app
        )
        XCTAssertGreaterThan(filesClose.frame.midX, app.frame.width * 0.75)
        let fileTree = app.descendants(matching: .any)["file-tree-sidebar"].firstMatch
        let fileContent = app.descendants(matching: .any)["file-content-pane"].firstMatch
        let sidebarToggle = app.buttons["files-sidebar-toggle"]
        XCTAssertTrue(fileTree.waitForExistence(timeout: 4))
        XCTAssertTrue(fileContent.waitForExistence(timeout: 4))
        XCTAssertTrue(sidebarToggle.waitForExistence(timeout: 4))
        XCTAssertEqual(sidebarToggle.label, "Hide file tree")
        let fullScreenTitle = app.descendants(matching: .any)["full-screen-title"].firstMatch
        XCTAssertLessThan(sidebarToggle.frame.maxX, fullScreenTitle.frame.minX)
        XCTAssertLessThanOrEqual(fileTree.frame.maxX, fileContent.frame.minX + 1)
        XCTAssertGreaterThan(fileContent.frame.width, fileTree.frame.width)
        let splitContentWidth = fileContent.frame.width
        sidebarToggle.tap()
        XCTAssertTrue(fileTree.waitForNonExistence(timeout: 4))
        XCTAssertEqual(sidebarToggle.label, "Show file tree")
        XCTAssertGreaterThan(fileContent.frame.width, splitContentWidth)
        sidebarToggle.tap()
        XCTAssertTrue(fileTree.waitForExistence(timeout: 4))
        filesClose.tap()
        XCTAssertTrue(filesClose.waitForNonExistence(timeout: 4))
    }
}

@MainActor
final class SlopLinkSidebarUITests: SlopLinkUITestCase {
    func testSidebarV2ShowsFlatThreadsAndFiltersByProject() throws {
        let app = launchDemo(additionalArguments: ["-threadListV2Enabled", "YES"])
        closeWorkspaceToolsIfNeeded(in: app)

        let filter = app.buttons["sidebar-filter-menu"]
        let primaryThread = demoThread("thread-demo-1", in: app)
        let secondaryThread = demoThread("thread-demo-4", in: app)

        XCTAssertTrue(filter.waitForExistence(timeout: 8))
        XCTAssertTrue(primaryThread.waitForExistence(timeout: 4))
        XCTAssertTrue(secondaryThread.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["project-project-atlas-app"].exists)
        XCTAssertFalse(app.buttons["project-project-docs-site"].exists)
        XCTAssertTrue(primaryThread.isSelected)
        XCTAssertEqual(
            secondaryThread.label,
            "Polish every documentation workflow before the public preview"
        )
        XCTAssertTrue((secondaryThread.value as? String)?.contains("docs-site") == true)
        XCTAssertGreaterThanOrEqual(secondaryThread.frame.height, 44)

        filter.tap()
        let projectMenu = app.buttons["Project"]
        XCTAssertTrue(projectMenu.waitForExistence(timeout: 4))
        projectMenu.tap()
        let docsSite = app.buttons["docs-site"]
        XCTAssertTrue(docsSite.waitForExistence(timeout: 4))
        docsSite.tap()

        XCTAssertTrue(primaryThread.waitForNonExistence(timeout: 4))
        XCTAssertTrue(secondaryThread.waitForExistence(timeout: 4))

        filter.tap()
        XCTAssertTrue(projectMenu.waitForExistence(timeout: 4))
        projectMenu.tap()
        let allProjects = app.buttons["All projects"]
        XCTAssertTrue(allProjects.waitForExistence(timeout: 4))
        allProjects.tap()
        XCTAssertTrue(primaryThread.waitForExistence(timeout: 4))
    }

    func testSidebarV2UsesNativeCardsAndToolbarSettings() throws {
        let app = launchDemo(additionalArguments: ["-threadListV2Enabled", "YES"])
        closeWorkspaceToolsIfNeeded(in: app)

        let worktree = demoThread("thread-demo-2", in: app)
        let manual = demoThread("thread-demo-3", in: app)
        let selected = demoThread("thread-demo-1", in: app)
        let settings = app.buttons["sidebar-settings-button"]

        for element in [worktree, manual, selected] {
            XCTAssertTrue(element.waitForExistence(timeout: 8))
            XCTAssertTrue(element.isHittable)
            XCTAssertGreaterThanOrEqual(element.frame.height, 44)
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        XCTAssertTrue(settings.isHittable)
        XCTAssertFalse(app.buttons["host-profile-menu"].exists)
        XCTAssertTrue((worktree.value as? String)?.contains("atlas-app") == true)
        XCTAssertTrue(selected.isSelected)
        XCTAssertGreaterThan(selected.frame.height, 56)
    }

    func testHostAndAppSettingsUseContextualPlacement() throws {
        let app = launchDemo(additionalEnvironment: ["SLOPLINK_UI_TEST_HOSTS": "1"])

        XCTAssertTrue(app.descendants(matching: .any)["hosts-screen"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Local Demo Host"].firstMatch.waitForExistence(timeout: 4))
        let selectedHostRow = app.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "host-"))
            .firstMatch
        XCTAssertTrue(selectedHostRow.waitForExistence(timeout: 4))

        XCTAssertFalse(app.buttons["hosts-actions-menu"].exists)
        let pairAgain = app.buttons["hosts-pair-again-button"]
        let removeHost = app.buttons["hosts-remove-button"]
        XCTAssertTrue(pairAgain.waitForExistence(timeout: 4))
        XCTAssertTrue(removeHost.waitForExistence(timeout: 4))
        XCTAssertGreaterThanOrEqual(pairAgain.frame.width, 44)
        XCTAssertGreaterThanOrEqual(pairAgain.frame.height, 44)
        XCTAssertGreaterThanOrEqual(removeHost.frame.width, 44)
        XCTAssertGreaterThanOrEqual(removeHost.frame.height, 44)

        let appSettings = app.buttons["hosts-app-settings-button"]
        XCTAssertTrue(appSettings.waitForExistence(timeout: 4))
        XCTAssertEqual(appSettings.label, "App Settings")
        XCTAssertFalse(app.buttons["hosts-settings-button"].exists)

        let addHost = app.buttons["hosts-add-button"]
        XCTAssertTrue(addHost.waitForExistence(timeout: 4))
        XCTAssertLessThan(addHost.frame.maxY, selectedHostRow.frame.minY)
        XCTAssertGreaterThan(appSettings.frame.minY, selectedHostRow.frame.maxY)

        appSettings.tap()
        XCTAssertTrue(app.navigationBars["App Settings"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["Selected Host"].exists)
        XCTAssertFalse(app.staticTexts["Capabilities"].exists)
        let environments = app.buttons["settings-environments"]
        XCTAssertTrue(environments.waitForExistence(timeout: 4))
        XCTAssertTrue(app.switches["settings-marketing-effects"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.switches["settings-show-context-usage"].exists)
        let returnBehavior = app.descendants(matching: .any)[
            "settings-composer-return-behavior"
        ].firstMatch
        XCTAssertTrue(returnBehavior.waitForExistence(timeout: 4))

        environments.tap()
        XCTAssertTrue(app.navigationBars["Environments"].waitForExistence(timeout: 4))
        let localEnvironment = app.descendants(matching: .any)[
            "settings-environment-676639d7-ac81-4c9c-b7d0-1f7eaa1c52b8"
        ].firstMatch
        XCTAssertTrue(localEnvironment.waitForExistence(timeout: 4))
        localEnvironment.tap()

        XCTAssertTrue(app.navigationBars["Local Demo Host"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["Protocol"].exists)
        XCTAssertFalse(app.staticTexts["Coding Agents"].exists)
        XCTAssertTrue(
            app.descendants(matching: .any)[
                "settings-environment-configuration-676639d7-ac81-4c9c-b7d0-1f7eaa1c52b8"
            ].firstMatch.waitForExistence(timeout: 4)
        )
        app.navigationBars["Local Demo Host"].buttons["Environments"].tap()
        app.navigationBars["Environments"].buttons["App Settings"].tap()
        app.buttons["Close"].tap()

        XCTAssertEqual(pairAgain.label, "Pair Again")
        XCTAssertEqual(removeHost.label, "Remove Host")
    }

    func testWorkspaceToolbarOpensAppSettings() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let settings = app.buttons["sidebar-settings-button"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        XCTAssertEqual(settings.label, "Open settings")
        XCTAssertTrue(settings.isHittable)
        XCTAssertFalse(app.buttons["host-profile-menu"].exists)

        settings.tap()
        XCTAssertTrue(app.navigationBars["App Settings"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["settings-environments"].waitForExistence(timeout: 4))
    }

}

@MainActor
final class SlopLinkLiveLifecycleUITests: SlopLinkUITestCase {
    func testLiveExistingHostSendsPromptWithoutReconnect() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["SLOPLINK_E2E_EXISTING_HOST_SEND"] == "1" else {
            throw XCTSkip("Set SLOPLINK_E2E_EXISTING_HOST_SEND=1 on an already paired iPad or simulator")
        }
        let marker =
            environment["SLOPLINK_E2E_EXPECTED_REPLY"]
            ?? "SLOPLINK_SEND_\(UUID().uuidString.prefix(8))"
        let prompt =
            environment["SLOPLINK_E2E_PROMPT"]
            ?? "Reply with exactly \(marker) and nothing else."

        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["SLOPLINK_UI_TEST_UNLOCK"] = "1"
        app.launchArguments += [
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-composerReturnBehavior", "send",
        ]
        app.launch()
        closeWorkspaceToolsIfNeeded(in: app)

        let newThread = app.buttons["sidebar-new-thread"]
        XCTAssertTrue(newThread.waitForExistence(timeout: 20))
        XCTAssertTrue(waitUntilEnabled(newThread, timeout: 45))
        newThread.tap()

        let editor = app.textFields["composer-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        editor.typeText(prompt)
        editor.typeText(XCUIKeyboardKey.return.rawValue)

        let completion = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Codex' AND value CONTAINS %@", marker))
            .firstMatch
        XCTAssertTrue(completion.waitForExistence(timeout: 120))
        XCTAssertTrue(newThread.exists)
    }

    func testLiveNewThreadSelectionSurvivesPhysicalBackgroundAndForeground() throws {
        guard ProcessInfo.processInfo.environment["SLOPLINK_E2E_LIFECYCLE"] == "1" else {
            throw XCTSkip("Set SLOPLINK_E2E_LIFECYCLE=1 on a paired physical iPad")
        }

        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let newThreadButton = app.buttons["sidebar-new-thread"]
        XCTAssertTrue(newThreadButton.waitForExistence(timeout: 45))
        XCTAssertTrue(waitUntilEnabled(newThreadButton, timeout: 45))
        newThreadButton.tap()

        let newThread = app.descendants(matching: .any)["new-thread-empty-state"].firstMatch
        XCTAssertTrue(newThread.waitForExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["New Thread"].exists)

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))

        XCTAssertTrue(
            newThread.waitForExistence(timeout: 45),
            "Expected the explicit New Thread screen to survive a real iPadOS background/foreground cycle"
        )
        XCTAssertTrue(app.navigationBars["New Thread"].exists)
        let selectedTasks = app.descendants(matching: .any)
            .matching(
                NSPredicate(
                    format: "identifier BEGINSWITH 'task-' AND value CONTAINS[c] 'Selected'"
                ))
        XCTAssertEqual(selectedTasks.count, 0)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["sidebar-new-thread"].waitForExistence(timeout: 45))
        XCTAssertTrue(
            newThread.waitForExistence(timeout: 45),
            "Expected an explicitly empty thread selection to survive an iPadOS process relaunch"
        )
        XCTAssertTrue(app.navigationBars["New Thread"].exists)

        let task = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'task-'"))
            .firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 20))
        let taskIdentifier = task.identifier
        let taskTitle = task.label
        task.tap()

        let selectedTask = app.descendants(matching: .any)[taskIdentifier].firstMatch
        XCTAssertTrue(selectedTask.waitForExistence(timeout: 20))
        XCTAssertTrue(selectedTask.isSelected)
        XCTAssertTrue(app.navigationBars[taskTitle].waitForExistence(timeout: 20))

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))

        XCTAssertTrue(
            selectedTask.waitForExistence(timeout: 45),
            "Expected the open thread to remain visible in the sidebar after returning from iPadOS"
        )
        XCTAssertTrue(
            selectedTask.isSelected,
            "Expected the conversation’s thread row to remain visibly selected after returning from iPadOS"
        )
        XCTAssertTrue(
            app.navigationBars[taskTitle].waitForExistence(timeout: 45),
            "Expected the open conversation to retain its thread title after returning from iPadOS"
        )

        app.terminate()
        app.launch()
        let relaunchedTask = app.descendants(matching: .any)[taskIdentifier].firstMatch
        XCTAssertTrue(
            relaunchedTask.waitForExistence(timeout: 45),
            "Expected the open thread to remain visible after an iPadOS process relaunch"
        )
        XCTAssertTrue(
            relaunchedTask.isSelected,
            "Expected the open thread to remain selected after an iPadOS process relaunch"
        )
        XCTAssertTrue(
            app.navigationBars[taskTitle].waitForExistence(timeout: 45),
            "Expected the open conversation to retain its title after an iPadOS process relaunch"
        )
    }

    func testComposerUsesOneAdaptiveMessageSurface() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let editor = app.descendants(matching: .any)["composer-editor"].firstMatch
        let editorSurface = app.descendants(matching: .any)["composer-editor-surface"].firstMatch
        let controls = [
            app.buttons["composer-add-menu"],
            app.buttons["composer-permissions-button"],
            app.buttons["composer-model-button"],
            app.buttons["composer-microphone-button"],
            app.buttons["composer-stop-button"],
        ]

        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertTrue(editorSurface.waitForExistence(timeout: 4))
        XCTAssertGreaterThanOrEqual(editorSurface.frame.height, 44)
        let conversation = app.scrollViews.firstMatch
        let approval = app.descendants(matching: .any)["approval-approval-demo-1"].firstMatch
        XCTAssertTrue(conversation.waitForExistence(timeout: 4))
        XCTAssertTrue(approval.waitForExistence(timeout: 4))
        XCTAssertTrue(conversation.frame.intersects(editor.frame))
        XCTAssertFalse(approval.frame.intersects(editor.frame))
        for control in controls {
            XCTAssertTrue(control.waitForExistence(timeout: 4))
            XCTAssertGreaterThanOrEqual(control.frame.width, 44)
            XCTAssertGreaterThanOrEqual(control.frame.height, 44)
        }
        XCTAssertLessThan(editor.frame.midY, controls[0].frame.midY)
        XCTAssertLessThanOrEqual(abs(editor.frame.minX - controls[0].frame.minX), 8)
        XCTAssertLessThanOrEqual(abs(editor.frame.maxX - controls[4].frame.maxX), 8)
        XCTAssertGreaterThan(
            controls[2].frame.minX - controls[1].frame.maxX,
            controls[3].frame.minX - controls[2].frame.maxX
        )
        for index in 0..<(controls.count - 1) {
            XCTAssertLessThan(controls[index].frame.maxX, controls[index + 1].frame.minX)
        }
    }

    func testNewThreadOffersCurrentBranchAndWorktreeBranches() throws {
        let app = launchDemo()
        openWorkspaceToolsIfNeeded(in: app)

        let newThread = app.buttons["sidebar-new-thread"]
        XCTAssertTrue(newThread.waitForExistence(timeout: 8))
        XCTAssertTrue(newThread.isHittable)
        newThread.tap()

        let project = app.buttons["new-thread-project-menu"]
        let workspace = app.buttons["new-thread-workspace-menu"]
        let configurationRow = app.scrollViews["new-thread-configuration-row"]
        let editorSurface = app.descendants(matching: .any)["composer-editor-surface"].firstMatch
        let add = app.buttons["composer-add-menu"]
        XCTAssertTrue(project.waitForExistence(timeout: 4))
        XCTAssertTrue(workspace.waitForExistence(timeout: 4))
        XCTAssertTrue(configurationRow.waitForExistence(timeout: 4))
        XCTAssertTrue(editorSurface.waitForExistence(timeout: 4))
        XCTAssertTrue(add.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["composer-harness-menu"].exists)
        XCTAssertEqual(project.value as? String, "atlas-app")
        XCTAssertGreaterThan(project.frame.width, 80)
        XCTAssertGreaterThanOrEqual(workspace.frame.width, 44)
        XCTAssertGreaterThanOrEqual(workspace.frame.height, 44)
        XCTAssertEqual(workspace.frame.midY, project.frame.midY, accuracy: 2)
        XCTAssertLessThan(configurationRow.frame.maxY, editorSurface.frame.minY)
        XCTAssertGreaterThanOrEqual(editorSurface.frame.minY - configurationRow.frame.maxY, 20)
        XCTAssertEqual(configurationRow.frame.minX, editorSurface.frame.minX - 10, accuracy: 2)
        let configurationBadgesMidX = (project.frame.minX + workspace.frame.maxX) / 2
        XCTAssertEqual(configurationBadgesMidX, configurationRow.frame.midX, accuracy: 2)
        XCTAssertLessThan(editorSurface.frame.midY, add.frame.midY)
        XCTAssertGreaterThan(app.frame.maxY - project.frame.maxY, 100)
        XCTAssertGreaterThanOrEqual(app.frame.maxY - add.frame.maxY, 20)
        XCTAssertEqual(workspace.value as? String, "Current Branch · main")

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "New thread configuration with both sidebars"
        screenshot.lifetime = .keepAlways
        self.add(screenshot)

        closeWorkspaceToolsIfNeeded(in: app)
        project.tap()
        let docsSite = app.buttons["docs-site"]
        XCTAssertTrue(docsSite.waitForExistence(timeout: 4))
        docsSite.tap()
        XCTAssertEqual(project.value as? String, "docs-site")

        project.tap()
        let atlas = app.buttons["atlas-app"]
        XCTAssertTrue(atlas.waitForExistence(timeout: 4))
        atlas.tap()
        XCTAssertEqual(project.value as? String, "atlas-app")

        workspace.tap()

        let develop = app.buttons["develop"]
        XCTAssertTrue(develop.waitForExistence(timeout: 4))
        develop.tap()
        XCTAssertEqual(workspace.value as? String, "New Worktree · develop")
    }

    func testThreadRowsUseWorktreeStateAndSwipeToArchive() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let worktree = demoThread("thread-demo-2", in: app)
        XCTAssertTrue(worktree.waitForExistence(timeout: 8))
        XCTAssertTrue((worktree.value as? String)?.contains("Worktree") == true)

        let archived = demoThread("thread-demo-3", in: app)
        XCTAssertTrue(archived.waitForExistence(timeout: 4))
        archived.swipeLeft()
        let archiveAction = app.buttons["Archive"]
        if archiveAction.waitForExistence(timeout: 1) {
            archiveAction.tap()
        }
        XCTAssertFalse(archived.waitForExistence(timeout: 4))
    }

    func testTerminalUsesItsOutputSurfaceForInput() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        openWorkspaceToolsIfNeeded(in: app)
        selectWorkspaceTool("Terminal", in: app)

        let terminalSurface = app.descendants(matching: .any)["terminal-surface"].firstMatch
        XCTAssertTrue(terminalSurface.waitForExistence(timeout: 4))
        XCTAssertTrue(terminalSurface.isHittable)
        XCTAssertFalse(app.textFields["terminal-input"].isHittable)
        XCTAssertFalse(app.buttons["terminal-send"].exists)
    }

    func testTerminalPopOutUsesTheAvailableScreen() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        openWorkspaceToolsIfNeeded(in: app)
        selectWorkspaceTool("Terminal", in: app)

        let inspectorSurface = app.descendants(matching: .any)["terminal-surface"].firstMatch
        XCTAssertTrue(inspectorSurface.waitForExistence(timeout: 4))
        XCTAssertTrue(waitForValue(containing: "columns by", of: inspectorSurface, timeout: 4))
        let inspectorFrame = inspectorSurface.frame
        let inspectorGridValue = inspectorSurface.value as? String

        let popOut = app.buttons["terminal-popout-button"]
        XCTAssertTrue(popOut.waitForExistence(timeout: 4))
        XCTAssertEqual(popOut.label, "Open terminal full screen")
        XCTAssertLessThanOrEqual(popOut.frame.width, 52)
        XCTAssertGreaterThanOrEqual(popOut.frame.height, 44)
        popOut.tap()

        let poppedOutSurface = app.descendants(matching: .any)["terminal-popout-surface"].firstMatch
        XCTAssertTrue(poppedOutSurface.waitForExistence(timeout: 4))
        XCTAssertTrue(waitForValue(containing: "columns by", of: poppedOutSurface, timeout: 4))
        XCTAssertGreaterThan(poppedOutSurface.frame.width, inspectorFrame.width)
        XCTAssertGreaterThan(
            poppedOutSurface.frame.width * poppedOutSurface.frame.height,
            inspectorFrame.width * inspectorFrame.height
        )
        XCTAssertGreaterThan(poppedOutSurface.frame.width, app.windows.firstMatch.frame.width * 0.9)
        XCTAssertNotEqual(poppedOutSurface.value as? String, inspectorGridValue)
        XCTAssertFalse(app.buttons["terminal-popout-button"].isHittable)
        XCTAssertTrue(app.descendants(matching: .any)["terminal-tab-bar"].firstMatch.waitForExistence(timeout: 4))
        let selectedTab = app.buttons["terminal-tab-terminal-demo-1"]
        XCTAssertTrue(selectedTab.waitForExistence(timeout: 4))
        XCTAssertEqual(selectedTab.value as? String, "Selected")
        XCTAssertFalse(app.buttons["terminal-menu"].isHittable)
        XCTAssertFalse(app.buttons["terminal-actions-menu"].exists)
        let newTerminal = app.buttons["terminal-new-button"]
        let closeTerminal = app.buttons["terminal-tab-close-terminal-demo-1"]
        XCTAssertTrue(newTerminal.waitForExistence(timeout: 4))
        XCTAssertTrue(closeTerminal.waitForExistence(timeout: 4))
        XCTAssertTrue(newTerminal.isHittable)
        XCTAssertTrue(closeTerminal.isHittable)
        XCTAssertFalse(app.buttons["terminal-option-meta-toggle"].exists)
        XCTAssertFalse(app.buttons["terminal-close-button"].exists)

        let close = assertFullScreenLayout(
            title: "Terminal",
            exitIdentifier: "terminal-popout-close",
            in: app
        )
        XCTAssertLessThan(closeTerminal.frame.maxX, close.frame.minX)
        closeTerminal.tap()
        XCTAssertTrue(selectedTab.waitForNonExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Cancel"].exists)
        close.tap()
        XCTAssertTrue(app.buttons["terminal-open"].waitForExistence(timeout: 4))
    }
}

@MainActor
final class SlopLinkInspectorUITests: SlopLinkUITestCase {
    func testSingleChangedFileUsesStaticFullWidthSummary() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        openWorkspaceToolsIfNeeded(in: app)
        selectWorkspaceTool("Changes", in: app)

        XCTAssertFalse(app.buttons["changed-file-menu"].exists)
        let identifiedSummary = app.descendants(matching: .any)["changed-file-summary"].firstMatch
        let labeledSummary = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Changed file"))
            .firstMatch
        let changedFileSummary: XCUIElement
        if identifiedSummary.waitForExistence(timeout: 1) {
            changedFileSummary = identifiedSummary
        } else if labeledSummary.waitForExistence(timeout: 1) {
            changedFileSummary = labeledSummary
        } else {
            changedFileSummary =
                app.staticTexts
                .matching(NSPredicate(format: "label CONTAINS %@", "AppShell.swift"))
                .firstMatch
        }
        XCTAssertTrue(changedFileSummary.waitForExistence(timeout: 4))
        XCTAssertGreaterThan(changedFileSummary.frame.width, app.windows.firstMatch.frame.width * 0.25)
        XCTAssertEqual(
            changedFileSummary.frame.maxX,
            app.windows.firstMatch.frame.maxX - 16,
            accuracy: 4
        )
    }

    func testSelectingFileOpensReadOnlyPreview() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        openWorkspaceToolsIfNeeded(in: app)
        selectWorkspaceTool("Files", in: app)

        let file = app.buttons["file-entry-Sources/AppShell.swift"]
        XCTAssertTrue(file.waitForExistence(timeout: 4))
        file.tap()

        let preview = app.descendants(matching: .any)["file-preview"].firstMatch
        let previewContent = app.descendants(matching: .any)["file-preview-content"].firstMatch
        let close = app.buttons["file-preview-close"]
        XCTAssertTrue(preview.waitForExistence(timeout: 4))
        XCTAssertTrue(previewContent.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["SWIFT"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["chat-code-copy"].isHittable)
        XCTAssertTrue(close.isHittable)
        XCTAssertFalse(app.buttons["Save"].exists)
        XCTAssertFalse(app.buttons["Discard"].exists)

        close.tap()
        XCTAssertTrue(file.waitForExistence(timeout: 4))
    }

    func testTaskDetailToolsShowRemoteTaskContext() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        openWorkspaceToolsIfNeeded(in: app)

        XCTAssertFalse(app.buttons["workspace-tool-picker"].exists)
        let close = app.buttons["workspace-tools-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 4))
        XCTAssertTrue(close.isHittable)
        XCTAssertEqual(app.buttons.matching(identifier: "workspace-tools-close").count, 1)

        selectWorkspaceTool("Subagents", in: app)
        XCTAssertTrue(app.staticTexts["Active"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Done"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Ramanujan"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Cicero"].waitForExistence(timeout: 4))

        let activeSubagent = app.buttons["subagent-thread-demo-agent-active"]
        XCTAssertTrue(activeSubagent.waitForExistence(timeout: 4))
        XCTAssertTrue(activeSubagent.isHittable)
        activeSubagent.tap()

        let closeSubagentOutput = app.buttons["subagent-output-exit"]
        XCTAssertTrue(closeSubagentOutput.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Ramanujan"].waitForExistence(timeout: 4))
        let subagentSummary = app.descendants(matching: .any)["subagent-output-summary"].firstMatch
        XCTAssertTrue(subagentSummary.waitForExistence(timeout: 4))
        XCTAssertTrue(subagentSummary.label.contains("UI review"))
        XCTAssertTrue(subagentSummary.label.contains("Running"))
        XCTAssertTrue(app.staticTexts["Inspector findings"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.descendants(matching: .any)["subagent-output-timeline"].exists)
        XCTAssertTrue(closeSubagentOutput.isHittable)
        closeSubagentOutput.tap()
        XCTAssertTrue(app.staticTexts["Active"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Done"].exists)

        selectWorkspaceTool("Sources", in: app)
        XCTAssertTrue(app.staticTexts["requirements.md"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Apple Human Interface Guidelines"].waitForExistence(timeout: 4))

        XCTAssertFalse(app.buttons["Side tasks"].exists)
        selectWorkspaceTool("Plans", in: app)
        XCTAssertTrue(app.staticTexts["Implementation plan"].waitForExistence(timeout: 4))
    }

    func testApprovalShowsDecisionContext() throws {
        let app = launchDemo()

        XCTAssertTrue(app.descendants(matching: .any)["approval-approval-demo-1"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Run the release verification suite"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["swift test --parallel"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["/srv/projects/atlas-app"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Medium risk"].waitForExistence(timeout: 4))
        let approval = app.descendants(matching: .any)["approval-approval-demo-1"].firstMatch
        let title = app.staticTexts["Run the release verification suite"]
        let kind = app.staticTexts["Command"]
        let allow = app.buttons["Allow once"]
        let deny = app.buttons["Deny"]
        let session = app.buttons["Allow for this session"]
        XCTAssertTrue(approval.waitForExistence(timeout: 4))
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        XCTAssertTrue(kind.waitForExistence(timeout: 4))
        XCTAssertTrue(allow.waitForExistence(timeout: 4))
        XCTAssertTrue(deny.waitForExistence(timeout: 4))
        XCTAssertTrue(session.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["More approval options"].exists)
        XCTAssertLessThan(title.frame.minY, kind.frame.minY)
        XCTAssertEqual(deny.frame.height, allow.frame.height, accuracy: 1)
        XCTAssertEqual(session.frame.height, allow.frame.height, accuracy: 1)
        XCTAssertGreaterThanOrEqual(allow.frame.height, 44)
        XCTAssertGreaterThanOrEqual(session.frame.width, 44)
        XCTAssertLessThan(kind.frame.maxY, allow.frame.minY)
        let actionsAreInline =
            abs(deny.frame.midY - allow.frame.midY) < 2 && abs(session.frame.midY - allow.frame.midY) < 2
        if actionsAreInline {
            XCTAssertLessThan(deny.frame.maxX, session.frame.minX)
            XCTAssertLessThan(session.frame.maxX, allow.frame.minX)
        } else {
            XCTAssertLessThan(allow.frame.maxY, session.frame.minY)
            XCTAssertLessThan(session.frame.maxY, deny.frame.minY)
            XCTAssertEqual(session.frame.minX, allow.frame.minX, accuracy: 1)
            XCTAssertEqual(deny.frame.minX, allow.frame.minX, accuracy: 1)
            XCTAssertEqual(session.frame.width, allow.frame.width, accuracy: 1)
            XCTAssertEqual(deny.frame.width, allow.frame.width, accuracy: 1)
        }
        XCTAssertFalse(deny.frame.intersects(session.frame))
        XCTAssertFalse(session.frame.intersects(allow.frame))
    }

    func testTransientFeedbackDoesNotCoverComposer() throws {
        let app = launchDemo()

        let allow = app.buttons["Allow once"]
        let composerEditor = app.textFields["composer-editor"]
        let composerControl = app.buttons["composer-add-menu"]
        XCTAssertTrue(allow.waitForExistence(timeout: 8))
        XCTAssertTrue(composerEditor.waitForExistence(timeout: 4))
        XCTAssertTrue(composerControl.waitForExistence(timeout: 4))
        XCTAssertTrue(allow.isHittable)
        XCTAssertFalse(allow.frame.intersects(composerEditor.frame))
        XCTAssertFalse(allow.frame.intersects(composerControl.frame))
        allow.tap()

        let feedback = app.descendants(matching: .any)["transient-feedback-banner"].firstMatch
        XCTAssertTrue(feedback.waitForExistence(timeout: 4))
        XCTAssertFalse(feedback.frame.intersects(composerControl.frame))
    }
}

@MainActor
final class SlopLinkComposerAndLayoutUITests: SlopLinkUITestCase {
    func testSettingsExposeComposerReturnBehavior() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let appSettings = app.buttons["sidebar-settings-button"]
        XCTAssertTrue(appSettings.waitForExistence(timeout: 8))
        appSettings.tap()

        XCTAssertTrue(app.navigationBars["App Settings"].waitForExistence(timeout: 4))
        XCTAssertTrue(
            app.descendants(matching: .any)["settings-composer-return-behavior"]
                .firstMatch
                .waitForExistence(timeout: 4)
        )
        XCTAssertTrue(app.switches["settings-marketing-effects"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.switches["settings-show-context-usage"].exists)
    }

    func testMarketingEffectsCanUseStandardModelControls() throws {
        let app = launchDemo(additionalArguments: [
            "-marketingEffectsEnabled", "NO",
            "-showComposerContextUsage", "YES",
        ])
        closeWorkspaceToolsIfNeeded(in: app)

        let appSettings = app.buttons["sidebar-settings-button"]
        XCTAssertTrue(appSettings.waitForExistence(timeout: 8))
        appSettings.tap()

        let marketingEffects = app.switches["settings-marketing-effects"]
        XCTAssertTrue(marketingEffects.waitForExistence(timeout: 4))
        XCTAssertEqual(marketingEffects.value as? String, "0")
        XCTAssertFalse(app.switches["settings-show-context-usage"].exists)
        app.buttons["Close"].tap()

        let modelButton = app.buttons["composer-model-button"]
        XCTAssertTrue(modelButton.waitForExistence(timeout: 4))
        modelButton.tap()

        let presentation = app.scrollViews["composer-model-presentation"]
        XCTAssertTrue(presentation.waitForExistence(timeout: 4))
        XCTAssertFalse(app.descendants(matching: .any)["composer-reasoning-bar"].exists)
        XCTAssertFalse(app.buttons["composer-advanced-settings-button"].exists)
        XCTAssertTrue(app.buttons["composer-model-menu"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["composer-reasoning-menu"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.descendants(matching: .any)["composer-context-usage"].exists)
    }

    func testModelSettingsMatchAdvancedModelIntelligenceAndSpeedHierarchy() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let model = app.buttons["composer-model-button"]
        XCTAssertTrue(model.waitForExistence(timeout: 8))
        model.tap()

        let reasoningBar = app.descendants(matching: .any)["composer-reasoning-bar"]
        XCTAssertTrue(reasoningBar.waitForExistence(timeout: 4))
        XCTAssertFalse(app.scrollViews["composer-model-presentation"].exists)
        XCTAssertFalse(app.buttons["composer-model-menu"].exists)
        XCTAssertFalse(app.buttons["composer-reasoning-menu"].exists)
        XCTAssertFalse(app.buttons["composer-speed-menu"].exists)

        let ultraEffort = app.buttons["composer-reasoning-effort-ultra"]
        XCTAssertTrue(ultraEffort.waitForExistence(timeout: 4))
        XCTAssertTrue(ultraEffort.isHittable)
        ultraEffort.tap()
        XCTAssertTrue((model.value as? String)?.contains("Ultra") == true)

        let advancedSettings = app.buttons["composer-advanced-settings-button"]
        XCTAssertTrue(advancedSettings.waitForExistence(timeout: 4))
        XCTAssertTrue(advancedSettings.isHittable)
        advancedSettings.tap()

        let presentation = app.scrollViews["composer-model-presentation"]
        XCTAssertTrue(presentation.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Advanced"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.descendants(matching: .any)["composer-context-summary"].exists)
        let modelMenu = app.buttons["composer-model-menu"]
        let reasoningMenu = app.buttons["composer-reasoning-menu"]
        let speedMenu = app.buttons["composer-speed-menu"]
        XCTAssertTrue(modelMenu.waitForExistence(timeout: 4))
        XCTAssertTrue(reasoningMenu.waitForExistence(timeout: 4))
        XCTAssertTrue(speedMenu.waitForExistence(timeout: 4))
        XCTAssertTrue(modelMenu.isHittable)
        XCTAssertEqual(modelMenu.value as? String, "5.6 Sol")
        XCTAssertEqual(reasoningMenu.value as? String, "Ultra")
        XCTAssertEqual(speedMenu.value as? String, "Standard")
        XCTAssertTrue(presentation.frame.contains(modelMenu.frame))

        reasoningMenu.tap()
        XCTAssertFalse(app.buttons["Inherited"].exists)
        let high = app.buttons["High"]
        XCTAssertTrue(high.waitForExistence(timeout: 4))
        high.tap()
        XCTAssertEqual(reasoningMenu.value as? String, "High")

        speedMenu.tap()
        let fast = app.buttons["Fast"]
        XCTAssertTrue(fast.waitForExistence(timeout: 4))
        fast.tap()
        XCTAssertEqual(speedMenu.value as? String, "Fast")
        XCTAssertTrue((model.value as? String)?.contains("Fast mode on") == true)

        let backToSlider = app.buttons["composer-advanced-back-button"]
        XCTAssertTrue(backToSlider.waitForExistence(timeout: 4))
        XCTAssertTrue(backToSlider.isHittable)
        backToSlider.tap()
        XCTAssertTrue(reasoningBar.waitForExistence(timeout: 4))
        XCTAssertTrue(presentation.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["composer-advanced-settings-button"].exists)
    }

    func testReasoningBarSelectsAllFiveLevelsAndCapturesSettledVisualStates() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let model = app.buttons["composer-model-button"]
        XCTAssertTrue(model.waitForExistence(timeout: 8))
        model.tap()

        let reasoningBar = app.descendants(matching: .any)["composer-reasoning-bar"]
        XCTAssertTrue(reasoningBar.waitForExistence(timeout: 4))

        let levels: [(identifier: String, title: String)] = [
            ("low", "Light"),
            ("medium", "Medium"),
            ("high", "High"),
            ("xhigh", "Extra High"),
            ("ultra", "Ultra"),
        ]

        for level in levels {
            let option = app.buttons["composer-reasoning-effort-\(level.identifier)"]
            XCTAssertTrue(option.waitForExistence(timeout: 4))
            XCTAssertTrue(option.isHittable)
            XCTAssertEqual(option.label, level.title)
        }

        for selectedLevel in levels {
            let selectedOption = app.buttons[
                "composer-reasoning-effort-\(selectedLevel.identifier)"
            ]
            selectedOption.tap()

            XCTAssertTrue(
                waitUntilAccessibilityValue(
                    selectedLevel.title,
                    on: reasoningBar,
                    timeout: 4
                )
            )
            XCTAssertTrue(
                waitForValue(containing: selectedLevel.title, of: model, timeout: 4)
            )

            for level in levels {
                let option = app.buttons["composer-reasoning-effort-\(level.identifier)"]
                let expectedValue =
                    level.identifier == selectedLevel.identifier
                    ? "Selected"
                    : "Not selected"
                XCTAssertTrue(
                    waitUntilAccessibilityValue(expectedValue, on: option, timeout: 4),
                    "Expected \(level.title) to be \(expectedValue.lowercased())"
                )
            }

            let screenshot = XCTAttachment(screenshot: reasoningBar.screenshot())
            screenshot.name = "Reasoning bar - \(selectedLevel.title)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
    }

    func testReasoningBarDragsUpAndDownBeforeOpeningAdvancedSettings() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let model = app.buttons["composer-model-button"]
        XCTAssertTrue(model.waitForExistence(timeout: 8))
        model.tap()

        let reasoningBar = app.descendants(matching: .any)["composer-reasoning-bar"]
        XCTAssertTrue(reasoningBar.waitForExistence(timeout: 4))
        XCTAssertTrue(reasoningBar.isHittable)

        let lowCoordinate = reasoningBar.coordinate(
            withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)
        )
        let ultraCoordinate = reasoningBar.coordinate(
            withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)
        )

        lowCoordinate.press(forDuration: 0.1, thenDragTo: ultraCoordinate)
        XCTAssertTrue(waitForValue(containing: "Ultra", of: model, timeout: 4))
        XCTAssertTrue(waitUntilAccessibilityValue("Ultra", on: reasoningBar, timeout: 4))
        let ultraScreenshot = XCTAttachment(screenshot: app.screenshot())
        ultraScreenshot.name = "Ultra reasoning selector"
        ultraScreenshot.lifetime = .keepAlways
        add(ultraScreenshot)

        ultraCoordinate.press(forDuration: 0.1, thenDragTo: lowCoordinate)
        XCTAssertTrue(waitForValue(containing: "Light", of: model, timeout: 4))
        XCTAssertTrue(waitUntilAccessibilityValue("Light", on: reasoningBar, timeout: 4))

        let advancedSettings = app.buttons["composer-advanced-settings-button"]
        XCTAssertTrue(advancedSettings.waitForExistence(timeout: 4))
        XCTAssertTrue(advancedSettings.isHittable)
        advancedSettings.tap()

        let presentation = app.scrollViews["composer-model-presentation"]
        let reasoningMenu = app.buttons["composer-reasoning-menu"]
        XCTAssertTrue(presentation.waitForExistence(timeout: 4))
        XCTAssertTrue(reasoningMenu.waitForExistence(timeout: 4))
        XCTAssertEqual(reasoningMenu.value as? String, "Light")
    }

    func testModelMenuChangesTheActiveModel() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let modelButton = app.buttons["composer-model-button"]
        XCTAssertTrue(modelButton.waitForExistence(timeout: 8))
        XCTAssertTrue((modelButton.value as? String)?.contains("5.6 Sol") == true)
        modelButton.tap()

        let reasoningBar = app.descendants(matching: .any)["composer-reasoning-bar"]
        XCTAssertTrue(reasoningBar.waitForExistence(timeout: 4))
        XCTAssertFalse(app.scrollViews["composer-model-presentation"].exists)
        XCTAssertFalse(app.buttons["composer-model-menu"].exists)
        let advancedSettings = app.buttons["composer-advanced-settings-button"]
        XCTAssertTrue(advancedSettings.waitForExistence(timeout: 4))
        advancedSettings.tap()

        let modelMenu = app.buttons["composer-model-menu"]
        XCTAssertTrue(modelMenu.waitForExistence(timeout: 4))
        modelMenu.tap()

        let terra = app.buttons["5.6 Terra"]
        XCTAssertTrue(terra.waitForExistence(timeout: 4))
        terra.tap()

        XCTAssertTrue((modelButton.value as? String)?.contains("5.6 Terra") == true)

        modelMenu.tap()
        XCTAssertFalse(app.buttons["Inherited"].exists)
        let sol = app.buttons["5.6 Sol"]
        XCTAssertTrue(sol.waitForExistence(timeout: 4))
        sol.tap()

        XCTAssertTrue((modelButton.value as? String)?.contains("5.6 Sol") == true)
    }

    func testSwitchingHarnessesKeepsModelsAndThinkingControlsProviderScoped() throws {
        let app = launchDemo(additionalEnvironment: [
            "SLOPLINK_UI_TEST_MULTI_HARNESS": "1"
        ])
        closeWorkspaceToolsIfNeeded(in: app)

        let newThread = app.buttons["sidebar-new-thread"]
        XCTAssertTrue(newThread.waitForExistence(timeout: 8))
        newThread.tap()

        let harnessMenu = app.buttons["composer-harness-menu"]
        let modelButton = app.buttons["composer-model-button"]
        XCTAssertTrue(harnessMenu.waitForExistence(timeout: 4))
        XCTAssertTrue(modelButton.waitForExistence(timeout: 4))

        let allModels = [
            "5.6 Sol", "5.6 Terra", "5.6 Luna", "Claude Sonnet", "Cursor Auto",
            "Grok Code Fast", "OpenCode Auto",
        ]

        func inspectModelMenu(
            harness: String,
            expectedModels: [String],
            expectedSummaryParts: [String] = [],
            verifiesCursorOptions: Bool = false
        ) {
            if (harnessMenu.value as? String) != harness {
                harnessMenu.tap()
                let harnessOption = app.buttons[harness]
                XCTAssertTrue(harnessOption.waitForExistence(timeout: 4))
                harnessOption.tap()
            }
            XCTAssertEqual(harnessMenu.value as? String, harness)
            for summaryPart in expectedSummaryParts {
                XCTAssertTrue(
                    (modelButton.value as? String)?.contains(summaryPart) == true,
                    "Expected the model summary to expose \(summaryPart) for \(harness)"
                )
            }

            modelButton.tap()
            let presentation = app.scrollViews["composer-model-presentation"]
            if !presentation.waitForExistence(timeout: 1) {
                let advanced = app.buttons["composer-advanced-settings-button"]
                XCTAssertTrue(advanced.waitForExistence(timeout: 4))
                advanced.tap()
            }
            XCTAssertTrue(presentation.waitForExistence(timeout: 4))

            let modelMenu = app.buttons["composer-model-menu"]
            XCTAssertTrue(modelMenu.waitForExistence(timeout: 4))
            modelMenu.tap()
            for expectedModel in expectedModels {
                XCTAssertTrue(app.buttons[expectedModel].waitForExistence(timeout: 4))
            }
            for unexpectedModel in allModels where !expectedModels.contains(unexpectedModel) {
                XCTAssertFalse(
                    app.buttons[unexpectedModel].exists,
                    "\(unexpectedModel) leaked into the \(harness) model menu"
                )
            }
            app.buttons[expectedModels[0]].tap()
            XCTAssertEqual(
                harnessMenu.value as? String,
                harness,
                "Selecting \(harness)'s default model must not switch coding agents"
            )

            if verifiesCursorOptions {
                let reasoning = app.descendants(matching: .any)
                    .matching(NSPredicate(format: "label == %@", "Reasoning"))
                    .firstMatch
                let thinking = app.switches
                    .matching(NSPredicate(format: "label == %@", "Thinking"))
                    .firstMatch
                XCTAssertTrue(reasoning.waitForExistence(timeout: 4))
                XCTAssertTrue(thinking.waitForExistence(timeout: 4))
                XCTAssertEqual(reasoning.value as? String, "High")
                XCTAssertEqual(thinking.value as? String, "1")
            }

            app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.08)).tap()
            XCTAssertTrue(presentation.waitForNonExistence(timeout: 4))
        }

        inspectModelMenu(
            harness: "Codex",
            expectedModels: ["5.6 Sol", "5.6 Terra", "5.6 Luna"]
        )
        inspectModelMenu(
            harness: "Claude",
            expectedModels: ["Claude Sonnet"],
            expectedSummaryParts: ["Ultrathink", "Thinking"]
        )
        inspectModelMenu(
            harness: "Cursor",
            expectedModels: ["Cursor Auto"],
            expectedSummaryParts: ["High", "Thinking"],
            verifiesCursorOptions: true
        )
        inspectModelMenu(harness: "Grok", expectedModels: ["Grok Code Fast"])
        inspectModelMenu(harness: "OpenCode", expectedModels: ["OpenCode Auto"])
    }

    func testModelFamiliesRenderTheirOwnReasoningGradients() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let modelButton = app.buttons["composer-model-button"]
        let reasoningBar = app.descendants(matching: .any)["composer-reasoning-bar"]
        XCTAssertTrue(modelButton.waitForExistence(timeout: 8))

        func captureGradient(named name: String, finalEffortID: String) {
            let finalEffort = app.buttons[finalEffortID]
            XCTAssertTrue(finalEffort.waitForExistence(timeout: 4))
            finalEffort.tap()
            XCTAssertTrue(reasoningBar.waitForExistence(timeout: 4))
            let screenshot = XCTAttachment(screenshot: reasoningBar.screenshot())
            screenshot.name = "Model gradient - \(name)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }

        func selectModel(named name: String) {
            let advancedSettings = app.buttons["composer-advanced-settings-button"]
            XCTAssertTrue(advancedSettings.waitForExistence(timeout: 4))
            advancedSettings.tap()

            let presentation = app.scrollViews["composer-model-presentation"]
            let modelMenu = app.buttons["composer-model-menu"]
            XCTAssertTrue(presentation.waitForExistence(timeout: 4))
            XCTAssertTrue(modelMenu.waitForExistence(timeout: 4))
            modelMenu.tap()

            let option = app.buttons[name]
            XCTAssertTrue(option.waitForExistence(timeout: 4))
            option.tap()
            XCTAssertTrue(waitForValue(containing: name, of: modelButton, timeout: 4))

            app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.08)).tap()
            XCTAssertTrue(presentation.waitForNonExistence(timeout: 4))
            modelButton.tap()
            XCTAssertTrue(reasoningBar.waitForExistence(timeout: 4))
        }

        modelButton.tap()
        XCTAssertTrue(reasoningBar.waitForExistence(timeout: 4))
        captureGradient(
            named: "Sol",
            finalEffortID: "composer-reasoning-effort-ultra"
        )

        selectModel(named: "5.6 Terra")
        captureGradient(
            named: "Terra",
            finalEffortID: "composer-reasoning-effort-xhigh"
        )

        selectModel(named: "5.6 Luna")
        captureGradient(
            named: "Luna",
            finalEffortID: "composer-reasoning-effort-ultra"
        )
    }

    func testFullAccessAppliesWithoutConfirmation() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let permissions = app.buttons["composer-permissions-button"]
        XCTAssertTrue(permissions.waitForExistence(timeout: 8))
        permissions.tap()

        let fullAccess = app.buttons["composer-permission-fullAccess"]
        XCTAssertTrue(fullAccess.waitForExistence(timeout: 4))
        fullAccess.tap()

        XCTAssertTrue(fullAccess.waitForExistence(timeout: 4))
        XCTAssertEqual(fullAccess.value as? String, "Selected")
        XCTAssertTrue((permissions.value as? String)?.contains("Full access") == true)
        XCTAssertFalse(app.descendants(matching: .any)["full-access-confirmation"].exists)
        XCTAssertFalse(app.buttons["Use once"].exists)
    }

    func testPermissionsOfferTheFourT3RuntimeModes() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let permissions = app.buttons["composer-permissions-button"]
        XCTAssertTrue(permissions.waitForExistence(timeout: 8))
        permissions.tap()

        let supervised = app.buttons["composer-permission-supervised"]
        let autoAccept = app.buttons["composer-permission-autoAcceptEdits"]
        let automatic = app.buttons["composer-permission-automatic"]
        let full = app.buttons["composer-permission-fullAccess"]
        let custom = app.buttons["composer-permission-custom"]
        for option in [supervised, autoAccept, automatic, full] {
            XCTAssertTrue(option.waitForExistence(timeout: 4))
        }
        XCTAssertEqual(autoAccept.value as? String, "Selected")
        XCTAssertTrue(app.staticTexts["Let the coding agent work automatically within its project sandbox."].exists)
        XCTAssertFalse(custom.exists)
        XCTAssertFalse(app.staticTexts["Use the permissions defined in config.toml."].exists)
    }

    func testModelPickerStaysContainedInPortrait() throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .landscapeLeft }

        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        let model = app.buttons["composer-model-button"]
        XCTAssertTrue(model.waitForExistence(timeout: 8))
        model.tap()

        let reasoningBar = app.descendants(matching: .any)["composer-reasoning-bar"]
        XCTAssertTrue(reasoningBar.waitForExistence(timeout: 4))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(reasoningBar.frame))
        XCTAssertFalse(app.scrollViews["composer-model-presentation"].exists)
        XCTAssertFalse(app.buttons["composer-model-menu"].exists)
        let advancedSettings = app.buttons["composer-advanced-settings-button"]
        XCTAssertTrue(advancedSettings.waitForExistence(timeout: 4))
        advancedSettings.tap()

        let presentation = app.scrollViews["composer-model-presentation"]
        XCTAssertTrue(presentation.waitForExistence(timeout: 4))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(presentation.frame))
        let modelMenu = app.buttons["composer-model-menu"]
        XCTAssertTrue(modelMenu.waitForExistence(timeout: 4))
        XCTAssertTrue(presentation.frame.contains(modelMenu.frame))
    }

    func testComposerToolsUseSheetInCompactWidth() throws {
        let app = launchDemo(additionalEnvironment: [
            "SLOPLINK_UI_TEST_COMPACT_COMPOSER_TOOLS": "1"
        ])
        closeWorkspaceToolsIfNeeded(in: app)

        let model = app.buttons["composer-model-button"]
        XCTAssertTrue(model.waitForExistence(timeout: 8))
        model.tap()

        let reasoningBar = app.descendants(matching: .any)["composer-reasoning-bar"]
        XCTAssertTrue(reasoningBar.waitForExistence(timeout: 4))
        XCTAssertFalse(app.scrollViews["composer-model-presentation"].exists)
        XCTAssertFalse(app.buttons["composer-model-menu"].exists)
        XCTAssertTrue(app.buttons["Sheet Grabber"].waitForExistence(timeout: 4))
        let advancedSettings = app.buttons["composer-advanced-settings-button"]
        XCTAssertTrue(advancedSettings.waitForExistence(timeout: 4))
        advancedSettings.tap()

        let presentation = app.scrollViews["composer-model-presentation"]
        XCTAssertTrue(presentation.waitForExistence(timeout: 4))
        XCTAssertGreaterThan(presentation.frame.width, 500)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(presentation.frame))
        XCTAssertTrue(app.buttons["composer-model-menu"].isHittable)
    }

    func testWorkspaceAdaptsInPortraitWidth() throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .landscapeLeft }

        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)
        let composer = app.descendants(matching: .any)["composer-editor-surface"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 8))

        openWorkspaceToolsIfNeeded(in: app)
        selectWorkspaceTool("Sources", in: app)

        let activeToolTitle = workspaceToolTitle("Sources", in: app)
        XCTAssertTrue(activeToolTitle.waitForExistence(timeout: 4))
        XCTAssertEqual(activeToolTitle.label, "Sources")
        let closeTools = app.buttons["workspace-tools-close"]
        XCTAssertTrue(closeTools.isHittable)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(activeToolTitle.frame))
        XCTAssertFalse(activeToolTitle.frame.intersects(closeTools.frame))
    }

}

@MainActor
final class SlopLinkAccessibilityUITests: SlopLinkUITestCase {
    func testAccessibilityTextSizeKeepsPrimaryControlsUsable() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launchDemo(additionalEnvironment: [
            "SLOPLINK_UI_TEST_DYNAMIC_TYPE": "accessibility5"
        ])

        let composerControls = [
            "composer-add-menu",
            "composer-permissions-button",
            "composer-model-button",
            "composer-microphone-button",
            "composer-stop-button",
        ].map { app.buttons[$0] }
        for control in composerControls {
            XCTAssertTrue(control.waitForExistence(timeout: 8))
            XCTAssertTrue(control.isHittable)
            XCTAssertGreaterThanOrEqual(control.frame.height, 44)
        }
        for firstIndex in composerControls.indices {
            for secondIndex in composerControls.indices where secondIndex > firstIndex {
                XCTAssertFalse(composerControls[firstIndex].frame.intersects(composerControls[secondIndex].frame))
            }
        }

        let approvalControls = [
            app.buttons["Allow once"],
            app.buttons["Deny"],
            app.buttons["Allow for this session"],
        ]
        for control in approvalControls {
            XCTAssertTrue(control.waitForExistence(timeout: 8))
            XCTAssertTrue(control.isHittable)
            XCTAssertGreaterThanOrEqual(control.frame.height, 44)
        }
        for firstIndex in approvalControls.indices {
            for secondIndex in approvalControls.indices where secondIndex > firstIndex {
                XCTAssertFalse(approvalControls[firstIndex].frame.intersects(approvalControls[secondIndex].frame))
            }
        }

        app.buttons["composer-permissions-button"].tap()
        let supervised = app.buttons["composer-permission-supervised"]
        let autoAccept = app.buttons["composer-permission-autoAcceptEdits"]
        XCTAssertTrue(supervised.waitForExistence(timeout: 4))
        XCTAssertTrue(autoAccept.waitForExistence(timeout: 4))
        XCTAssertTrue(supervised.isHittable)
        XCTAssertEqual(autoAccept.value as? String, "Selected")
        XCTAssertFalse(supervised.frame.intersects(autoAccept.frame))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(app.scrollViews["composer-permissions-presentation"].frame))
        try app.performAccessibilityAudit(for: [.textClipped])
    }

    func testSidebarLongTitlesWrapAtAccessibilityTextSize() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launchDemo(additionalEnvironment: [
            "SLOPLINK_UI_TEST_DYNAMIC_TYPE": "accessibility5"
        ])

        let filter = app.buttons["sidebar-filter-menu"]
        XCTAssertTrue(
            filter.waitForExistence(timeout: 8),
            "A wide iPad should keep its sidebar discoverable when accessibility text is enabled"
        )
        XCTAssertFalse(
            app.buttons["Show Sidebar"].exists,
            "Accessibility text alone should not force the sidebar closed"
        )

        let sidebar = app.collectionViews["Sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 4))

        let longThread = demoThread("thread-demo-4", in: app)
        for _ in 0..<4 where !longThread.exists {
            sidebar.swipeUp()
        }
        XCTAssertTrue(longThread.waitForExistence(timeout: 4))
        XCTAssertEqual(
            longThread.label,
            "Polish every documentation workflow before the public preview"
        )
        XCTAssertGreaterThan(longThread.frame.height, 56)
        let sidebarSearch = app.searchFields["Search"]
        XCTAssertTrue(sidebarSearch.exists)
        XCTAssertGreaterThanOrEqual(sidebarSearch.frame.height, 44)
        XCTAssertTrue(sidebar.frame.contains(sidebarSearch.frame))
        try app.performAccessibilityAudit(for: [.textClipped]) { issue in
            // Xcode 27 reports this warning for SwiftUI's native searchable
            // field even when the prompt is fully visible and its control has
            // an accessibility-sized hit region. Keep auditing the rest of the
            // screen, including the long task title this test exercises.
            issue.element?.debugDescription.contains("UISearchBarTextField") == true
        }
    }

    func testPrimaryWorkspaceAccessibilityAudit() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)

        // Compact task titles intentionally truncate at regular sizes. Their real
        // accessibility-size layout is covered by testSidebarLongTitlesWrapAtAccessibilityTextSize.
        try app.performAccessibilityAudit(for: [
            .hitRegion,
            .sufficientElementDescription,
        ]) { issue in
            let details = [
                issue.compactDescription,
                issue.detailedDescription,
                issue.element?.debugDescription ?? "No associated element",
            ].joined(separator: "\n\n")
            let attachment = XCTAttachment(string: details)
            attachment.name = "Accessibility audit issue"
            attachment.lifetime = .keepAlways
            self.add(attachment)
            return false
        }
    }

    func testWorkspaceToolbarAccessibilityAudit() throws {
        let app = launchDemo()
        closeWorkspaceToolsIfNeeded(in: app)
        openWorkspaceToolsIfNeeded(in: app)

        XCTAssertFalse(app.buttons["workspace-tool-picker"].exists)
        for title in [
            "Changes",
            "Files",
            "Terminal",
            "Subagents",
            "Sources",
            "Plans",
        ] {
            selectWorkspaceTool(title, in: app)
            let activeToolTitle = workspaceToolTitle(title, in: app)
            XCTAssertTrue(activeToolTitle.waitForExistence(timeout: 4))
            XCTAssertEqual(activeToolTitle.label, title)
        }

        try app.performAccessibilityAudit(for: [
            .hitRegion,
            .sufficientElementDescription,
        ]) { issue in
            let details = [
                issue.compactDescription,
                issue.detailedDescription,
                issue.element?.debugDescription ?? "No associated element",
            ].joined(separator: "\n\n")
            let attachment = XCTAttachment(string: details)
            attachment.name = "Expanded workspace accessibility audit issue"
            attachment.lifetime = .keepAlways
            self.add(attachment)
            return false
        }
    }

    func testLiveAddsEnvironmentWithoutReplacingExistingHost() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let code = environment["SLOPLINK_E2E_ADD_CODE"],
            let host = environment["SLOPLINK_E2E_ADD_HOST"],
            let existingEnvironmentName = environment["SLOPLINK_E2E_EXISTING_NAME"]
        else {
            throw XCTSkip(
                "Set SLOPLINK_E2E_ADD_HOST, SLOPLINK_E2E_ADD_CODE, and SLOPLINK_E2E_EXISTING_NAME"
            )
        }
        let environmentName = environment["SLOPLINK_E2E_ADD_NAME"] ?? "Studio"

        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["SLOPLINK_UI_TEST_UNLOCK"] = "1"
        app.launchEnvironment["SLOPLINK_UI_TEST_PAIR_HOST"] = host
        app.launchEnvironment["SLOPLINK_UI_TEST_PAIR_CODE"] = code
        app.launchEnvironment["SLOPLINK_UI_TEST_PAIR_NAME"] = environmentName
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        if !app.navigationBars["Add Host"].exists {
            let emptyAddHost = app.buttons["hosts-empty-add-button"]
            if emptyAddHost.waitForExistence(timeout: 3) {
                emptyAddHost.tap()
            } else {
                openAddEnvironmentFromWorkspace(in: app)
            }
        }

        let pairingNavigation = app.navigationBars["Add Host"]
        XCTAssertTrue(pairingNavigation.waitForExistence(timeout: 8))
        XCTAssertEqual(app.textFields["Host address"].value as? String, host)
        XCTAssertEqual(app.textFields["Pairing code"].value as? String, code)
        XCTAssertEqual(app.textFields["Environment name"].value as? String, environmentName)

        let pairButton = pairingNavigation.buttons["Pair"]
        XCTAssertTrue(pairButton.waitForExistence(timeout: 4))
        XCTAssertTrue(pairButton.isEnabled)
        pairButton.tap()

        XCTAssertTrue(pairingNavigation.waitForNonExistence(timeout: 30))
        closeWorkspaceToolsIfNeeded(in: app)
        XCTAssertTrue(app.buttons["sidebar-new-thread"].waitForExistence(timeout: 45))
        openEnvironmentSettings(in: app)
        XCTAssertTrue(app.buttons[environmentName].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons[existingEnvironmentName].waitForExistence(timeout: 4))
    }

    func testLivePairingPersistsOnPasscodeFreeDevelopmentDevice() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let code = environment["SLOPLINK_E2E_CODE"],
            let host = environment["SLOPLINK_E2E_HOST"]
        else {
            throw XCTSkip("Set SLOPLINK_E2E_HOST and SLOPLINK_E2E_CODE for a development host")
        }
        let projectIdentifier = environment["SLOPLINK_E2E_PROJECT_ID"].map { "project-\($0)" }

        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["SLOPLINK_UI_TEST_UNLOCK"] = "1"
        app.launchEnvironment["SLOPLINK_UI_TEST_PAIR_HOST"] = host
        app.launchEnvironment["SLOPLINK_UI_TEST_PAIR_CODE"] = code
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        openDirectPairingIfNeeded(in: app)

        let pairingNavigation = app.navigationBars["Add Host"]
        XCTAssertTrue(pairingNavigation.waitForExistence(timeout: 8))
        XCTAssertEqual(app.textFields["Host address"].value as? String, host)
        XCTAssertEqual(app.textFields["Pairing code"].value as? String, code)
        XCTAssertFalse(app.textFields["Pairing invitation"].exists)
        XCTAssertFalse(app.staticTexts["Kind"].exists)

        let pairButton = pairingNavigation.buttons["Pair"]
        XCTAssertTrue(pairButton.waitForExistence(timeout: 4))
        XCTAssertTrue(pairButton.isEnabled)
        pairButton.tap()

        XCTAssertTrue(liveProject(in: app, identifier: projectIdentifier).waitForExistence(timeout: 45))
        closeWorkspaceToolsIfNeeded(in: app)

        app.terminate()
        app.launch()

        XCTAssertTrue(liveProject(in: app, identifier: projectIdentifier).waitForExistence(timeout: 45))
        closeWorkspaceToolsIfNeeded(in: app)
        XCTAssertTrue(app.buttons["sidebar-new-thread"].waitForExistence(timeout: 8))
    }

    func testLiveCodexVerticalSlice() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let host = environment["SLOPLINK_E2E_HOST"],
            let code = environment["SLOPLINK_E2E_CODE"],
            let expectedReply = environment["SLOPLINK_E2E_EXPECTED_REPLY"],
            let prompt = environment["SLOPLINK_E2E_PROMPT"]
        else {
            throw XCTSkip("Set the SLOPLINK_E2E_* environment variables in the xctestrun file")
        }
        let cancelledReply =
            environment["SLOPLINK_E2E_CANCEL_UNEXPECTED_REPLY"]
            ?? "SLOPLINK_CANCEL_SHOULD_NOT_COMPLETE"
        let cancellationPrompt =
            environment["SLOPLINK_E2E_CANCEL_PROMPT"]
            ?? "Use the shell tool to run sleep 45. Do not reply until it finishes. Then reply exactly \(cancelledReply)."
        let followUpReply =
            environment["SLOPLINK_E2E_FOLLOW_UP_EXPECTED_REPLY"]
            ?? "\(expectedReply)_AFTER_CANCEL"
        let followUpPrompt =
            environment["SLOPLINK_E2E_FOLLOW_UP_PROMPT"]
            ?? "Reply with exactly \(followUpReply) and nothing else."
        let projectIdentifier = environment["SLOPLINK_E2E_PROJECT_ID"].map { "project-\($0)" }

        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["SLOPLINK_UI_TEST_UNLOCK"] = "1"
        app.launchEnvironment["SLOPLINK_UI_TEST_PAIR_HOST"] = host
        app.launchEnvironment["SLOPLINK_UI_TEST_PAIR_CODE"] = code
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        XCTAssertFalse(app.buttons["project-project-atlas-app"].exists)
        let addHostNavigation = app.navigationBars["Add Host"]
        if !addHostNavigation.waitForExistence(timeout: 3) {
            let hostsAdd = app.buttons["hosts-add-button"]
            if hostsAdd.waitForExistence(timeout: 3) {
                hostsAdd.tap()
            } else {
                // Preserve every saved host. A live acceptance run always adds
                // a new environment instead of pairing over the selected one.
                openAddEnvironmentFromWorkspace(in: app)
            }
        }
        openDirectPairingIfNeeded(in: app)
        XCTAssertTrue(addHostNavigation.waitForExistence(timeout: 6))

        let hostField = app.textFields["Host address"]
        XCTAssertTrue(hostField.waitForExistence(timeout: 4))
        XCTAssertEqual(hostField.value as? String, host)

        let codeField = app.textFields["Pairing code"]
        XCTAssertTrue(codeField.waitForExistence(timeout: 4))
        XCTAssertEqual(codeField.value as? String, code)
        XCTAssertFalse(app.textFields["Pairing invitation"].exists)

        let pairButton = addHostNavigation.buttons["Pair"]
        XCTAssertTrue(pairButton.waitForExistence(timeout: 4))
        XCTAssertTrue(pairButton.isEnabled)
        XCTAssertTrue(pairButton.isHittable)
        pairButton.tap()

        let project = liveProject(in: app, identifier: projectIdentifier)
        XCTAssertTrue(project.waitForExistence(timeout: 45))
        XCTAssertFalse(app.buttons["project-project-atlas-app"].exists)
        closeWorkspaceToolsIfNeeded(in: app)

        let newThread = app.buttons["sidebar-new-thread"]
        XCTAssertTrue(newThread.waitForExistence(timeout: 4))
        let existingTaskIdentifiers = taskIdentifiers(in: app)
        newThread.tap()

        let editor = app.textFields["composer-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        editor.typeText(prompt)

        let send = app.buttons["composer-send-button"]
        XCTAssertTrue(send.isEnabled)
        send.tap()

        let assistant = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Codex'"))
            .firstMatch
        XCTAssertTrue(assistant.waitForExistence(timeout: 30))

        let completedReply = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Codex' AND value CONTAINS %@", expectedReply))
            .firstMatch
        // Exact-marker turns can finish before XCUI samples the transient Stop button.
        // The cancellation leg below still requires and exercises that control.
        XCTAssertTrue(completedReply.waitForExistence(timeout: 120))
        XCTAssertTrue(app.buttons["composer-send-button"].waitForExistence(timeout: 20))

        let taskRows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'task-'"))
        XCTAssertTrue(taskRows.firstMatch.waitForExistence(timeout: 10))
        let createdTaskRows = taskRows.allElementsBoundByIndex.filter {
            !existingTaskIdentifiers.contains($0.identifier)
        }
        let liveTaskIdentifier = try XCTUnwrap(
            createdTaskRows.first(where: \.isSelected)?.identifier
                ?? (createdTaskRows.count == 1 ? createdTaskRows[0].identifier : nil),
            "Expected exactly one newly created task, with the live task selected"
        )

        app.terminate()
        app.launch()

        XCTAssertTrue(liveProject(in: app, identifier: projectIdentifier).waitForExistence(timeout: 45))
        closeWorkspaceToolsIfNeeded(in: app)

        let restoredTask = app.descendants(matching: .any)[liveTaskIdentifier].firstMatch
        XCTAssertTrue(restoredTask.waitForExistence(timeout: 20))
        if !restoredTask.isSelected {
            restoredTask.tap()
        }
        let restoredReply = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Codex' AND value CONTAINS %@", expectedReply))
            .firstMatch
        XCTAssertTrue(
            restoredReply.waitForExistence(timeout: 60),
            "Expected the completed reply to remain available after relaunch"
        )

        let relaunchedEditor = app.textFields["composer-editor"]
        XCTAssertTrue(relaunchedEditor.waitForExistence(timeout: 8))
        relaunchedEditor.tap()
        relaunchedEditor.typeText(cancellationPrompt)

        let relaunchedSend = app.buttons["composer-send-button"]
        XCTAssertTrue(waitUntilEnabled(relaunchedSend, timeout: 5))
        relaunchedSend.tap()

        let stop = app.buttons["composer-stop-button"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        stop.tap()
        XCTAssertTrue(relaunchedSend.waitForExistence(timeout: 20))

        let cancelledCompletion = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Codex' AND value CONTAINS %@", cancelledReply))
            .firstMatch
        XCTAssertFalse(
            cancelledCompletion.waitForExistence(timeout: 2),
            "The cancelled turn unexpectedly reached its requested terminal reply"
        )

        relaunchedEditor.tap()
        relaunchedEditor.typeText(followUpPrompt)
        XCTAssertTrue(waitUntilEnabled(relaunchedSend, timeout: 5))
        relaunchedSend.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 10))

        let followUpCompletion = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Codex' AND value CONTAINS %@", followUpReply))
            .firstMatch
        XCTAssertTrue(
            followUpCompletion.waitForExistence(timeout: 120),
            "Expected a new turn to complete after cancelling the previous turn"
        )
        XCTAssertFalse(
            cancelledCompletion.exists,
            "The cancelled turn completed while the follow-up turn was running"
        )
        XCTAssertTrue(relaunchedSend.waitForExistence(timeout: 20))
    }

    func testLiveTerminalUsesDirectKeyboardInput() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["SLOPLINK_E2E_TERMINAL_DIRECT"] == "1" else {
            throw XCTSkip("Set SLOPLINK_E2E_TERMINAL_DIRECT=1 after completing live pairing")
        }
        guard let projectID = environment["SLOPLINK_E2E_PROJECT_ID"] else {
            throw XCTSkip("Set SLOPLINK_E2E_PROJECT_ID for the paired development host")
        }
        let projectIdentifier = "project-\(projectID)"
        let markerSuffix = "DIRECT_\(UUID().uuidString.prefix(8))"
        let expectedOutput = "SLOPLINK_\(markerSuffix)"
        let focusedMarkerSuffix = "FOCUS_\(UUID().uuidString.prefix(8))"
        let focusedExpectedOutput = "SLOPLINK_\(focusedMarkerSuffix)"
        let colorMarkerSuffix = "COLOR_\(UUID().uuidString.prefix(8))"
        let colorExpectedOutput = "SLOPLINK_\(colorMarkerSuffix)"
        let vtMarkerSuffix = "VT_\(UUID().uuidString.prefix(8))"
        let vtExpectedOutput = "SLOPLINK_\(vtMarkerSuffix)"
        let vtDoneExpectedOutput = "SLOPLINK_VT_DONE_\(vtMarkerSuffix)"

        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["SLOPLINK_UI_TEST_UNLOCK"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let project = app.buttons[projectIdentifier]
        XCTAssertTrue(project.waitForExistence(timeout: 45))
        if !project.isSelected { project.tap() }
        closeWorkspaceToolsIfNeeded(in: app)

        let taskRows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'task-'"))
        XCTAssertTrue(taskRows.firstMatch.waitForExistence(timeout: 10))
        let preferredTaskIdentifier = environment["SLOPLINK_E2E_TASK_ID"].map { "task-\($0)" }
        let taskIdentifier = try XCTUnwrap(
            preferredTaskIdentifier
                ?? taskRows.allElementsBoundByIndex.first(where: \.isSelected)?.identifier
                ?? taskRows.firstMatch.identifier,
            "Expected a real task before opening the terminal"
        )
        let task = app.descendants(matching: .any)[taskIdentifier].firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 10))
        task.tap()

        openWorkspaceToolsIfNeeded(in: app)
        selectWorkspaceTool("Terminal", in: app)

        let terminalOpen = app.buttons["terminal-open"]
        if terminalOpen.waitForExistence(timeout: 5) {
            terminalOpen.tap()
        } else {
            app.buttons["terminal-menu"].tap()
            let newTerminal = app.buttons["New Terminal"]
            XCTAssertTrue(newTerminal.waitForExistence(timeout: 4))
            newTerminal.tap()
        }
        let terminalSurface = app.descendants(matching: .any)["terminal-surface"].firstMatch
        XCTAssertTrue(terminalSurface.waitForExistence(timeout: 20))
        XCTAssertTrue(waitUntilEnabled(terminalSurface, timeout: 20))
        XCTAssertTrue(waitForValue(containing: "columns by", of: terminalSurface, timeout: 4))
        XCTAssertFalse(app.buttons["terminal-send"].exists)
        let inspectorFrame = terminalSurface.frame
        let inspectorGridValue = terminalSurface.value as? String

        let popOut = app.buttons["terminal-popout-button"]
        XCTAssertTrue(popOut.waitForExistence(timeout: 4))
        XCTAssertEqual(popOut.label, "Open terminal full screen")
        XCTAssertLessThanOrEqual(popOut.frame.width, 52)
        XCTAssertGreaterThanOrEqual(popOut.frame.height, 44)
        popOut.tap()

        let poppedOutSurface = app.descendants(matching: .any)["terminal-popout-surface"].firstMatch
        XCTAssertTrue(poppedOutSurface.waitForExistence(timeout: 4))
        XCTAssertTrue(waitUntilEnabled(poppedOutSurface, timeout: 4))
        XCTAssertTrue(waitForValue(containing: "columns by", of: poppedOutSurface, timeout: 4))
        XCTAssertGreaterThan(poppedOutSurface.frame.width, inspectorFrame.width)
        XCTAssertNotEqual(poppedOutSurface.value as? String, inspectorGridValue)

        poppedOutSurface.tap()
        poppedOutSurface.typeText("x")
        poppedOutSurface.typeText(XCUIKeyboardKey.delete.rawValue)
        poppedOutSurface.typeText("printf 'SLOPLINK_%s\\n' '\(markerSuffix)'")
        poppedOutSurface.typeText(XCUIKeyboardKey.return.rawValue)

        let terminalOutput = poppedOutSurface
        XCTAssertTrue(
            waitForValue(containing: expectedOutput, of: terminalOutput, timeout: 20),
            "Expected executed terminal output \(expectedOutput); received \(String(describing: terminalOutput.value))"
        )

        // Return must leave the terminal as first responder. Send a second
        // command without tapping the terminal surface again to prove it.
        poppedOutSurface.typeText("printf 'SLOPLINK_%s\\n' '\(focusedMarkerSuffix)'")
        poppedOutSurface.typeText(XCUIKeyboardKey.return.rawValue)
        XCTAssertTrue(
            waitForValue(containing: focusedExpectedOutput, of: terminalOutput, timeout: 20),
            "Expected focused terminal output \(focusedExpectedOutput); received \(String(describing: terminalOutput.value))"
        )

        poppedOutSurface.typeText(
            "printf '\\033[31mSLOPLINK_%s\\033[0m "
                + "\\033[38;2;64;156;255mTRUECOLOR\\033[0m\\n' "
                + "'\(colorMarkerSuffix)'"
        )
        poppedOutSurface.typeText(XCUIKeyboardKey.return.rawValue)
        XCTAssertTrue(
            waitForValue(containing: colorExpectedOutput, of: terminalOutput, timeout: 20),
            "Expected ANSI terminal output \(colorExpectedOutput); received \(String(describing: terminalOutput.value))"
        )
        XCTAssertTrue(waitForValue(containing: "TRUECOLOR", of: terminalOutput, timeout: 4))
        XCTAssertFalse((terminalOutput.value as? String)?.contains("\u{1B}") == true)
        let colorScreenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        colorScreenshot.name = "ANSI terminal colors"
        colorScreenshot.lifetime = .keepAlways
        add(colorScreenshot)

        poppedOutSurface.typeText(
            "printf '\\033[?1049h\\033[2J\\033[HSLOPLINK_%s\\n' "
                + "'\(vtMarkerSuffix)'; "
                + "IFS= read -r -n 1 key; "
                + "printf '\\033[?1049l'; "
                + "printf 'SLOPLINK_VT_DONE_%s\\n' '\(vtMarkerSuffix)'"
        )
        poppedOutSurface.typeText(XCUIKeyboardKey.return.rawValue)
        XCTAssertTrue(
            waitForValue(containing: vtExpectedOutput, of: terminalOutput, timeout: 20),
            "Expected alternate-screen output \(vtExpectedOutput); received \(String(describing: terminalOutput.value))"
        )
        let vtScreenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        vtScreenshot.name = "VT alternate screen"
        vtScreenshot.lifetime = .keepAlways
        add(vtScreenshot)

        // Input remains attached to the emulator while an alternate-screen
        // application is active, without a second tap or a separate send box.
        poppedOutSurface.typeText("q")
        XCTAssertTrue(
            waitForValue(containing: vtDoneExpectedOutput, of: terminalOutput, timeout: 20),
            "Expected alternate-screen completion \(vtDoneExpectedOutput); received \(String(describing: terminalOutput.value))"
        )

        let closePopOut = app.buttons["terminal-popout-close"]
        XCTAssertTrue(closePopOut.waitForExistence(timeout: 4))
        closePopOut.tap()
        XCTAssertTrue(terminalSurface.waitForExistence(timeout: 4))

        app.buttons["terminal-menu"].tap()
        XCTAssertTrue(app.buttons["Close Terminal"].waitForExistence(timeout: 4))
        app.buttons["Close Terminal"].tap()
        XCTAssertTrue(app.buttons["Close Terminal"].waitForExistence(timeout: 4))
        app.buttons["Close Terminal"].tap()
    }

    func testLiveWorkspaceToolsSurface() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["SLOPLINK_E2E_WORKSPACE_SURFACE"] == "1" else {
            throw XCTSkip("Set SLOPLINK_E2E_WORKSPACE_SURFACE=1 after completing live pairing")
        }
        guard let projectID = environment["SLOPLINK_E2E_PROJECT_ID"] else {
            throw XCTSkip("Set SLOPLINK_E2E_PROJECT_ID for the paired development host")
        }
        let filePath = environment["SLOPLINK_E2E_FILE_PATH"] ?? "README.md"
        let projectIdentifier = "project-\(projectID)"

        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["SLOPLINK_UI_TEST_UNLOCK"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let project = app.buttons[projectIdentifier]
        XCTAssertTrue(project.waitForExistence(timeout: 45))
        if !project.isSelected { project.tap() }
        closeWorkspaceToolsIfNeeded(in: app)

        let taskRows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'task-'"))
        XCTAssertTrue(taskRows.firstMatch.waitForExistence(timeout: 10))
        let availableTaskRows = taskRows.allElementsBoundByIndex
        let preferredTaskIdentifier = environment["SLOPLINK_E2E_TASK_ID"].map { "task-\($0)" }
        if let preferredTaskIdentifier {
            XCTAssertTrue(
                app.descendants(matching: .any)[preferredTaskIdentifier].firstMatch
                    .waitForExistence(timeout: 10)
            )
        }
        let workspaceTaskIdentifier = try XCTUnwrap(
            preferredTaskIdentifier
                ?? availableTaskRows.first(where: \.isSelected)?.identifier
                ?? availableTaskRows.first?.identifier,
            "Expected a task for exercising the workspace tools"
        )

        let workspaceTask = app.descendants(matching: .any)[workspaceTaskIdentifier].firstMatch
        XCTAssertTrue(workspaceTask.waitForExistence(timeout: 10))
        workspaceTask.tap()
        openWorkspaceToolsIfNeeded(in: app)

        selectWorkspaceTool("Files", in: app)
        let file = app.buttons["file-entry-\(filePath)"]
        XCTAssertTrue(file.waitForExistence(timeout: 15))
        file.tap()
        XCTAssertTrue(app.descendants(matching: .any)["file-preview-content"].firstMatch.waitForExistence(timeout: 15))
        app.buttons["file-preview-close"].tap()

        selectWorkspaceTool("Terminal", in: app)
        let terminalOpen = app.buttons["terminal-open"]
        if terminalOpen.waitForExistence(timeout: 5) { terminalOpen.tap() }
        let terminalSurface = app.descendants(matching: .any)["terminal-surface"].firstMatch
        XCTAssertTrue(terminalSurface.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["terminal-send"].exists)
        if !waitUntilEnabled(terminalSurface, timeout: 3) {
            app.buttons["terminal-menu"].tap()
            let newTerminal = app.buttons["New Terminal"]
            XCTAssertTrue(newTerminal.waitForExistence(timeout: 4))
            newTerminal.tap()
        }
        XCTAssertTrue(terminalSurface.waitForExistence(timeout: 20))
        XCTAssertTrue(waitUntilEnabled(terminalSurface, timeout: 20))
        terminalSurface.tap()
        terminalSurface.typeText("printf SLOPLINK_TERMINAL_OK")
        terminalSurface.typeText(XCUIKeyboardKey.return.rawValue)
        let terminalOutput = terminalSurface
        XCTAssertTrue(waitForValue(containing: "SLOPLINK_TERMINAL_OK", of: terminalOutput, timeout: 20))
        app.buttons["terminal-menu"].tap()
        XCTAssertTrue(app.buttons["Close Terminal"].waitForExistence(timeout: 4))
        app.buttons["Close Terminal"].tap()
        XCTAssertTrue(app.buttons["Close Terminal"].waitForExistence(timeout: 4))
        app.buttons["Close Terminal"].tap()
        if !app.buttons["terminal-open"].waitForExistence(timeout: 5) {
            XCTAssertTrue(terminalSurface.waitForExistence(timeout: 5))
            XCTAssertFalse(terminalSurface.isEnabled)
        }

        for tool in ["Changes", "Subagents", "Sources", "Plans"] {
            selectWorkspaceTool(tool, in: app)
        }

        app.buttons["workspace-tools-close"].tap()
        openEnvironmentSettings(in: app)
        let environmentRow = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'settings-environment-'")
        ).firstMatch
        XCTAssertTrue(environmentRow.waitForExistence(timeout: 5))
        environmentRow.tap()
        let reconnect = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'settings-environment-reconnect-'")
        ).firstMatch
        XCTAssertTrue(reconnect.waitForExistence(timeout: 5))
        reconnect.tap()
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons[projectIdentifier].waitForExistence(timeout: 45))
    }

}

@MainActor
extension SlopLinkUITestCase {
    func launchOnboarding(
        additionalEnvironment: [String: String] = [:]
    ) -> XCUIApplication {
        var environment = additionalEnvironment
        environment["SLOPLINK_UI_TEST_UNLOCK"] = "1"
        environment["SLOPLINK_UI_TEST_ONBOARDING"] = "1"
        return launchApp(additionalEnvironment: environment)
    }

    func launchDemo(
        additionalArguments: [String] = [],
        additionalEnvironment: [String: String] = [:]
    ) -> XCUIApplication {
        var environment = additionalEnvironment
        environment["SLOPLINK_UI_TEST_DEMO"] = "1"
        return launchApp(
            additionalArguments: additionalArguments,
            additionalEnvironment: environment
        )
    }

    func openAddHostFromEmptyState(in app: XCUIApplication) {
        let addHost = app.buttons["hosts-empty-add-button"]
        XCTAssertTrue(addHost.waitForExistence(timeout: 8))
        addHost.tap()
    }

    func openAppSettings(in app: XCUIApplication) {
        let settings = app.buttons["sidebar-settings-button"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        XCTAssertTrue(app.navigationBars["App Settings"].waitForExistence(timeout: 5))
    }

    func openEnvironmentSettings(in app: XCUIApplication) {
        openAppSettings(in: app)
        let environments = app.buttons["settings-environments"]
        XCTAssertTrue(environments.waitForExistence(timeout: 5))
        environments.tap()
        XCTAssertTrue(app.navigationBars["Environments"].waitForExistence(timeout: 5))
    }

    func openAddEnvironmentFromWorkspace(in app: XCUIApplication) {
        openEnvironmentSettings(in: app)
        let add = app.buttons["settings-environment-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        XCTAssertTrue(app.navigationBars["Add Host"].waitForExistence(timeout: 5))
    }

    func launchApp(
        additionalArguments: [String] = [],
        additionalEnvironment: [String: String] = [:]
    ) -> XCUIApplication {
        let app = XCUIApplication()
        for (key, value) in additionalEnvironment {
            app.launchEnvironment[key] = value
        }
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchArguments += additionalArguments
        app.launch()
        return app
    }

    func openDirectPairingIfNeeded(in app: XCUIApplication) {
        if app.navigationBars["Add Host"].exists { return }
        let addHost = app.buttons["hosts-empty-add-button"]
        if addHost.waitForExistence(timeout: 2) {
            addHost.tap()
        }
    }

    func closeWorkspaceToolsIfNeeded(in app: XCUIApplication) {
        let close = app.buttons["workspace-tools-close"]
        if close.waitForExistence(timeout: 1) {
            close.tap()
        }
    }

    func openWorkspaceToolsIfNeeded(in app: XCUIApplication) {
        let close = app.buttons["workspace-tools-close"]
        let anyDirectTool = app.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH 'workspace-tool-'"))
            .firstMatch
        if close.waitForExistence(timeout: 1) || anyDirectTool.exists { return }

        let showTools = app.buttons["workspace-tools-toggle"]
        XCTAssertTrue(showTools.waitForExistence(timeout: 8))
        showTools.tap()
        XCTAssertTrue(
            close.waitForExistence(timeout: 5) || anyDirectTool.waitForExistence(timeout: 1),
            "Expected the native workspace toolbar after showing Workspace Tools"
        )
    }

    func selectWorkspaceTool(_ title: String, in app: XCUIApplication) {
        openWorkspaceToolsIfNeeded(in: app)

        let identifier = "workspace-tool-\(title.lowercased())"
        let directOption = app.buttons[identifier].firstMatch
        if directOption.waitForExistence(timeout: 1), directOption.isHittable {
            directOption.tap()
        } else {
            let overflow = workspaceToolsOverflowButton(in: app)
            XCTAssertTrue(
                overflow.waitForExistence(timeout: 5),
                "Expected a native toolbar overflow containing \(title)"
            )
            XCTAssertTrue(overflow.isHittable)
            overflow.tap()

            let identifiedAction = app.buttons[identifier].firstMatch
            let labeledAction = app.buttons
                .matching(NSPredicate(format: "label == %@", title))
                .firstMatch
            let overflowAction: XCUIElement
            if identifiedAction.waitForExistence(timeout: 1), identifiedAction.isHittable {
                overflowAction = identifiedAction
            } else {
                overflowAction = labeledAction
            }
            XCTAssertTrue(
                overflowAction.waitForExistence(timeout: 4),
                "Expected the flat \(title) action in the native toolbar overflow"
            )
            XCTAssertTrue(overflowAction.isHittable)
            overflowAction.tap()
        }

        let selectedOption = app.buttons[identifier].firstMatch
        if selectedOption.waitForExistence(timeout: 2), selectedOption.isHittable {
            XCTAssertTrue(
                waitUntilAccessibilityValue("Selected", on: selectedOption, timeout: 2),
                "Expected \(title) to identify itself as the selected workspace tool"
            )
        }
    }

    func workspaceToolTitle(_ title: String, in app: XCUIApplication) -> XCUIElement {
        // iPadOS 27 beta can omit the custom identifier on this SwiftUI header,
        // while preserving its visible and accessible semantic label.
        return app.staticTexts[title].firstMatch
    }

    func workspaceToolsOverflowButton(in app: XCUIApplication) -> XCUIElement {
        let semanticMore = app.navigationBars.buttons
            .matching(
                NSPredicate(
                    format: "label ==[c] 'More' OR label ==[c] 'More Actions'"
                )
            )
            .firstMatch
        if semanticMore.waitForExistence(timeout: 2) {
            return semanticMore
        }
        let navigationOverflow = app.navigationBars.buttons["OverflowBarButtonItem"].firstMatch
        if navigationOverflow.waitForExistence(timeout: 1) {
            return navigationOverflow
        }
        return app.buttons["OverflowBarButtonItem"].firstMatch
    }

    @discardableResult
    func assertFullScreenLayout(
        title expectedTitle: String,
        exitIdentifier: String,
        in app: XCUIApplication
    ) -> XCUIElement {
        let title = app.descendants(matching: .any)["full-screen-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        XCTAssertEqual(title.label, expectedTitle)

        let exit = app.buttons[exitIdentifier]
        XCTAssertTrue(exit.waitForExistence(timeout: 4))
        XCTAssertEqual(exit.label, "Exit full screen")
        XCTAssertLessThanOrEqual(exit.frame.width, 52)
        XCTAssertGreaterThanOrEqual(exit.frame.height, 44)
        XCTAssertGreaterThan(exit.frame.minX, title.frame.maxX)
        XCTAssertLessThan(abs(exit.frame.midY - title.frame.midY), 8)
        return exit
    }

    func waitUntilAccessibilityValue(
        _ value: String,
        on element: XCUIElement,
        timeout: TimeInterval
    ) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND value == %@", value),
            object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    func waitUntilSelected(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND selected == true"),
            object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    func taskIdentifiers(in app: XCUIApplication) -> Set<String> {
        let taskRows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'task-'"))
        return Set(taskRows.allElementsBoundByIndex.map(\.identifier))
    }

    func demoThread(_ threadID: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'task-' AND identifier ENDSWITH %@",
                "-\(threadID)"
            )
        ).firstMatch
    }

    func waitForValue(
        containing expectedValue: String,
        of element: XCUIElement,
        timeout: TimeInterval
    ) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", expectedValue),
            object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    func liveProject(in app: XCUIApplication, identifier: String?) -> XCUIElement {
        if let identifier {
            return app.buttons[identifier]
        }
        return app.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "project-"))
            .firstMatch
    }

    func waitUntilEnabled(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true"),
            object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
