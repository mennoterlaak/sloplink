import Foundation
import UIKit

enum DemoContent {
    static var usesGalleryFixture: Bool {
        ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_GALLERY"] == "1"
    }

    static var usesT3CapabilityFixture: Bool {
        ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_T3_CAPABILITIES"] == "1"
    }

    static var usesMultiHarnessFixture: Bool {
        ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_MULTI_HARNESS"] == "1"
    }

    static let profileID = UUID(uuidString: "A6A6D809-89F2-4A16-A0DE-74AF0D9AC101")!
    static let profile = HostProfile(
        id: profileID,
        name: "Demo Host",
        baseURL: URL(string: "https://demo.sloplink.test")!,
        projectRoots: [
            "/srv/projects/atlas-app",
            "/srv/projects/docs-site",
        ],
        capabilities: HostCapabilities(
            supportsThreadSettlement: usesT3CapabilityFixture ? true : nil,
            supportsThreadSnooze: usesT3CapabilityFixture ? true : nil
        ),
        isDemo: true
    )

    /// In-memory profiles used only by the deterministic Hosts visual-QA launch.
    /// They deliberately include a port and base path so the management screen
    /// verifies that distinct endpoints remain identifiable.
    static let hostManagementProfiles = [
        HostProfile(
            id: UUID(uuidString: "676639D7-AC81-4C9C-B7D0-1F7EAA1C52B8")!,
            name: "Local Demo Host",
            baseURL: URL(string: "https://local.demo.sloplink.test:8443/host")!,
            lastConnectedAt: Date(timeIntervalSince1970: 1_782_902_400)
        ),
        HostProfile(
            id: UUID(uuidString: "64BE8B99-641E-4A28-99F1-7DBB833B483C")!,
            name: "Remote Demo Host With a Long Name",
            baseURL: URL(string: "https://remote.demo.sloplink.test/team")!,
            lastConnectedAt: Date(timeIntervalSince1970: 1_782_816_000)
        ),
    ]

    static let studioProfileID = UUID(uuidString: "9B0C77B2-34FD-48B8-9357-AE028E360101")!
    static let labProfileID = UUID(uuidString: "9B0C77B2-34FD-48B8-9357-AE028E360102")!
    static let multiEnvironmentProfiles = [
        HostProfile(
            id: studioProfileID,
            name: "Studio",
            baseURL: URL(string: "https://studio.demo.sloplink.test")!,
            capabilities: HostCapabilities(
                supportsThreadSettlement: true,
                supportsThreadSnooze: true
            ),
            isDemo: true
        ),
        HostProfile(
            id: labProfileID,
            name: "Lab",
            baseURL: URL(string: "https://lab.demo.sloplink.test")!,
            capabilities: HostCapabilities(
                supportsThreadSettlement: false,
                supportsThreadSnooze: false
            ),
            isDemo: true
        ),
    ]

    static func multiEnvironmentWorkspaces(
        now: Date = .now
    ) -> [UUID: EnvironmentWorkspaceSummary] {
        Dictionary(
            uniqueKeysWithValues: multiEnvironmentProfiles.map { profile in
                let project = CodexProject(
                    id: "project-shared",
                    profileID: profile.id,
                    name: profile.id == studioProfileID ? "client-app" : "side-project",
                    rootPath: profile.id == studioProfileID
                        ? "/srv/studio/client-app"
                        : "/srv/lab/side-project",
                    taskCount: 1,
                    isFavorite: true
                )
                let task = CodexTask(
                    id: "thread-shared",
                    projectID: project.id,
                    title: profile.id == studioProfileID
                        ? "Prepare the Studio release"
                        : "Build the Lab prototype",
                    preview: "Environment-scoped duplicate thread fixture.",
                    status: profile.id == studioProfileID ? .waitingForApproval : .idle,
                    updatedAt: now.addingTimeInterval(
                        profile.id == studioProfileID ? -40 : -80
                    ),
                    createdAt: now.addingTimeInterval(
                        profile.id == studioProfileID ? -600 : -900
                    ),
                    model: "gpt-5.6-sol",
                    workingDirectory: project.rootPath,
                    unreadCount: profile.id == studioProfileID ? 1 : 0,
                    isPinned: false,
                    providerInstanceID: profile.id == studioProfileID ? "codex" : "claudeAgent"
                )
                let summary = EnvironmentWorkspaceSummary(
                    profileID: profile.id,
                    projects: [project],
                    tasks: [task],
                    codingHarnesses: codingHarnesses,
                    capabilities: profile.capabilities,
                    connectionPhase: .connected,
                    updatedAt: now,
                    errorMessage: nil
                )
                return (profile.id, summary)
            }
        )
    }

    static let project = CodexProject(
        id: "project-atlas-app",
        profileID: profileID,
        name: "atlas-app",
        rootPath: "/srv/projects/atlas-app",
        taskCount: 3,
        isFavorite: true
    )

    static let secondaryProject = CodexProject(
        id: "project-docs-site",
        profileID: profileID,
        name: "docs-site",
        rootPath: "/srv/projects/docs-site",
        taskCount: 1,
        isFavorite: false
    )

    static let projects = [project, secondaryProject]

    static let gitContext = ProjectGitContext(
        projectID: project.id,
        currentBranch: "main",
        branches: ["main", "develop", "feature/navigation"],
        supportsWorktrees: true
    )

    static var codingHarnesses: [CodingHarness] {
        let codex = CodingHarness(
            instanceID: "codex",
            driver: .codex,
            configuredDisplayName: "Codex",
            accentColor: nil,
            badgeLabel: nil,
            continuationGroupKey: nil,
            showInteractionModeToggle: false,
            requiresNewThreadForModelChange: false,
            enabled: true,
            installed: true,
            version: nil,
            status: .ready,
            authentication: CodingHarnessAuthentication(status: .authenticated),
            checkedAt: nil,
            message: nil,
            availability: .available,
            unavailableReason: nil,
            models: []
        )
        guard usesMultiHarnessFixture else { return [codex] }
        return [
            codex,
            demoHarness(instanceID: "claudeAgent", driver: .claudeAgent, model: "claude-sonnet"),
            demoHarness(instanceID: "cursor", driver: .cursor, model: "cursor-auto"),
            demoHarness(instanceID: "grok", driver: .grok, model: "grok-code-fast-1"),
            demoHarness(instanceID: "opencode", driver: .openCode, model: "opencode-auto"),
        ]
    }

    static var modelOptions: [CodexModelOption] {
        var options = [
            CodexModelOption(
                model: "gpt-5.6-sol",
                displayName: "5.6 Sol",
                description: "Fast, capable coding model",
                isDefault: true,
                defaultReasoningEffort: .high,
                supportedReasoningEfforts: [.low, .medium, .high, .xhigh, .ultra],
                defaultServiceTier: nil,
                serviceTiers: [
                    CodexServiceTierOption(
                        id: "priority",
                        name: "Fast",
                        description: "1.5x speed, increased usage"
                    )
                ],
                providerInstanceID: "codex",
                providerDriver: .codex,
                providerDisplayName: "Codex"
            )
        ]
        options += [
            CodexModelOption(
                model: "gpt-5.6-terra",
                displayName: "5.6 Terra",
                description: "Deep reasoning for complex work",
                isDefault: false,
                defaultReasoningEffort: .high,
                supportedReasoningEfforts: [.low, .medium, .high, .xhigh],
                defaultServiceTier: nil,
                serviceTiers: [
                    CodexServiceTierOption(
                        id: "priority",
                        name: "Fast",
                        description: "1.5x speed, increased usage"
                    )
                ],
                providerInstanceID: "codex",
                providerDriver: .codex,
                providerDisplayName: "Codex"
            ),
            CodexModelOption(
                model: "gpt-5.6-luna",
                displayName: "5.6 Luna",
                description: "Measured reasoning with quiet precision",
                isDefault: false,
                defaultReasoningEffort: .high,
                supportedReasoningEfforts: [.low, .medium, .high, .xhigh, .ultra],
                defaultServiceTier: nil,
                serviceTiers: [
                    CodexServiceTierOption(
                        id: "priority",
                        name: "Fast",
                        description: "1.5x speed, increased usage"
                    )
                ],
                providerInstanceID: "codex",
                providerDriver: .codex,
                providerDisplayName: "Codex"
            ),
        ]
        guard usesMultiHarnessFixture else { return options }
        options += [
            providerModel(
                model: "claude-sonnet",
                displayName: "Claude Sonnet",
                instanceID: "claudeAgent",
                driver: .claudeAgent,
                descriptors: [
                    selectDescriptor(
                        id: "effort",
                        label: "Effort",
                        values: [("low", "Low"), ("ultrathink", "Ultrathink")],
                        current: "ultrathink"
                    ),
                    booleanDescriptor(id: "thinking", label: "Thinking", current: true),
                ]
            ),
            providerModel(
                model: "cursor-auto",
                displayName: "Cursor Auto",
                instanceID: "cursor",
                driver: .cursor,
                descriptors: [
                    selectDescriptor(
                        id: "reasoning",
                        label: "Reasoning",
                        values: [("low", "Low"), ("high", "High")],
                        current: "high"
                    ),
                    booleanDescriptor(id: "thinking", label: "Thinking", current: true),
                ]
            ),
            providerModel(
                model: "grok-code-fast-1",
                displayName: "Grok Code Fast",
                instanceID: "grok",
                driver: .grok
            ),
            providerModel(
                model: "opencode-auto",
                displayName: "OpenCode Auto",
                instanceID: "opencode",
                driver: .openCode
            ),
        ]
        return options
    }

    private static func demoHarness(
        instanceID: String,
        driver: CodingHarnessDriver,
        model: String
    ) -> CodingHarness {
        CodingHarness(
            instanceID: instanceID,
            driver: driver,
            configuredDisplayName: driver.presentation.displayName,
            accentColor: nil,
            badgeLabel: nil,
            continuationGroupKey: nil,
            showInteractionModeToggle: false,
            requiresNewThreadForModelChange: false,
            enabled: true,
            installed: true,
            version: "test",
            status: .ready,
            authentication: CodingHarnessAuthentication(status: .authenticated),
            checkedAt: nil,
            message: nil,
            availability: .available,
            unavailableReason: nil,
            models: [
                CodingHarnessModel(
                    slug: model,
                    name: model,
                    isCustom: false,
                    isDefault: true
                )
            ]
        )
    }

    private static func providerModel(
        model: String,
        displayName: String,
        instanceID: String,
        driver: CodingHarnessDriver,
        descriptors: [CodingHarnessOptionDescriptor] = []
    ) -> CodexModelOption {
        CodexModelOption(
            model: model,
            displayName: displayName,
            description: "Provider-scoped UI test model",
            isDefault: true,
            defaultReasoningEffort: .none,
            supportedReasoningEfforts: [],
            providerInstanceID: instanceID,
            providerDriver: driver,
            providerDisplayName: driver.presentation.displayName,
            optionDescriptors: descriptors
        )
    }

    private static func selectDescriptor(
        id: String,
        label: String,
        values: [(String, String)],
        current: String
    ) -> CodingHarnessOptionDescriptor {
        CodingHarnessOptionDescriptor(
            id: id,
            label: label,
            type: .select,
            options: values.map { value, label in
                CodingHarnessOptionChoice(
                    id: value,
                    label: label,
                    isDefault: value == current
                )
            },
            currentValue: .string(current)
        )
    }

    private static func booleanDescriptor(
        id: String,
        label: String,
        current: Bool
    ) -> CodingHarnessOptionDescriptor {
        CodingHarnessOptionDescriptor(
            id: id,
            label: label,
            type: .boolean,
            currentValue: .boolean(current)
        )
    }

    static let tokenUsage = ThreadTokenUsage(
        threadID: "thread-demo-1",
        turnID: "turn-demo-1",
        usedTokens: 42_000,
        contextWindow: 256_000
    )

    static func tasks(now: Date = Date()) -> [CodexTask] {
        let usesPlanActionsFixture = ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_PLAN_ACTIONS"] == "1"
        let usesChatMotionFixture = ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_CHAT_MOTION"] == "1"
        return [
            CodexTask(
                id: "thread-demo-1",
                projectID: project.id,
                title: "Build the native iPad workspace",
                preview: "The project shell and T3 session are ready for review.",
                status: usesPlanActionsFixture
                    ? .idle
                    : (usesChatMotionFixture ? .running : .waitingForApproval),
                updatedAt: now.addingTimeInterval(-70),
                createdAt: now.addingTimeInterval(-3_800),
                model: "gpt-5.6-sol",
                workingDirectory: project.rootPath,
                unreadCount: 1,
                isPinned: true,
                currentTurnID: usesPlanActionsFixture ? nil : "turn-demo-1"
            ),
            CodexTask(
                id: "thread-demo-2",
                projectID: project.id,
                title: "Review the host deployment",
                preview: "No medium or high-severity findings remain.",
                status: .completed,
                updatedAt: now.addingTimeInterval(-3_600),
                createdAt: now.addingTimeInterval(-8_200),
                model: "gpt-5.6-sol",
                workingDirectory: "/srv/worktrees/review-host/atlas-app",
                unreadCount: 0,
                isPinned: false,
                gitBranch: "main",
                isWorktree: true
            ),
            CodexTask(
                id: "thread-demo-3",
                projectID: project.id,
                title: "Run focused protocol tests",
                preview: "Waiting for the next host connection.",
                status: .idle,
                updatedAt: now.addingTimeInterval(-12_000),
                createdAt: now.addingTimeInterval(-15_000),
                model: "gpt-5.6-sol",
                workingDirectory: project.rootPath,
                unreadCount: 0,
                isPinned: false
            ),
            CodexTask(
                id: "thread-demo-4",
                projectID: secondaryProject.id,
                title: "Polish every documentation workflow before the public preview",
                preview: "The remaining navigation and content details are ready to verify.",
                status: .running,
                updatedAt: now.addingTimeInterval(-180),
                createdAt: now.addingTimeInterval(-6_000),
                model: "gpt-5.6-sol",
                workingDirectory: secondaryProject.rootPath,
                unreadCount: 2,
                isPinned: false
            ),
            CodexTask(
                id: "thread-demo-agent-active",
                projectID: project.id,
                title: "Refine the inspector layout",
                preview: "Checking the compact and regular-width layouts.",
                status: .idle,
                updatedAt: now.addingTimeInterval(-35),
                createdAt: now.addingTimeInterval(-480),
                model: "gpt-5.6-sol",
                workingDirectory: project.rootPath,
                unreadCount: 0,
                isPinned: false,
                parentTaskID: "thread-demo-1",
                agentNickname: "Ramanujan",
                agentRole: "UI review",
                sourceKind: "subAgent"
            ),
            CodexTask(
                id: "thread-demo-agent-done",
                projectID: project.id,
                title: "Audit remote metadata",
                preview: "Mapped plans, sources, and subagent thread fields.",
                status: .idle,
                updatedAt: now.addingTimeInterval(-310),
                createdAt: now.addingTimeInterval(-900),
                model: "gpt-5.6-sol",
                workingDirectory: project.rootPath,
                unreadCount: 0,
                isPinned: false,
                parentTaskID: "thread-demo-1",
                agentNickname: "Cicero",
                agentRole: "Protocol audit",
                sourceKind: "subAgent"
            ),
        ]
    }

    static func timeline(now: Date = Date()) -> [TimelineItem] {
        if ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_MARKDOWN"] == "1" {
            return markdownTimeline(now: now)
        }
        var items = [
            TimelineItem(
                id: "timeline-1", taskID: "thread-demo-1", sequence: 1,
                kind: .userMessage, body: "Implement the native T3 Code client and verify its contracts.",
                createdAt: now.addingTimeInterval(-3_800), state: .succeeded,
                metadata: [
                    "source_refs": "[{\"kind\":\"file\",\"title\":\"requirements.md\",\"path\":\"requirements.md\"}]"
                ]
            ),
            TimelineItem(
                id: "timeline-2", taskID: "thread-demo-1", sequence: 2,
                kind: .plan, title: "Implementation plan",
                body:
                    "1. Establish the secure host session\n2. Build the iPad workspace\n3. Verify reconnect and approval flows",
                createdAt: now.addingTimeInterval(-3_700), state: .succeeded, metadata: [:]
            ),
            TimelineItem(
                id: "timeline-3", taskID: "thread-demo-1", sequence: 3,
                kind: .command, title: "Delegated work", body: "Two subagents",
                createdAt: now.addingTimeInterval(-420), state: .succeeded,
                metadata: [
                    "item_type": "collabAgentToolCall",
                    "agents_states":
                        "{\"thread-demo-agent-active\":{\"status\":\"running\"},\"thread-demo-agent-done\":{\"status\":\"completed\"}}",
                ]
            ),
            TimelineItem(
                id: "timeline-4", taskID: "thread-demo-1", sequence: 4,
                kind: .command, title: "Apple design guidance",
                body: "Apple Human Interface Guidelines",
                createdAt: now.addingTimeInterval(-400), state: .succeeded,
                metadata: [
                    "item_type": "webSearch",
                    "source_kind": "web_search",
                    "source_title": "Apple Human Interface Guidelines",
                    "source_url": "https://developer.apple.com/design/human-interface-guidelines/",
                    "query": "Apple iPadOS design guidance",
                ]
            ),
            TimelineItem(
                id: "timeline-5", taskID: "thread-demo-1", sequence: 5,
                kind: .command, title: "Focused verification", body: "swift test --filter T3SessionClientTests",
                createdAt: now.addingTimeInterval(-240), state: .succeeded,
                metadata: ["cwd": project.rootPath]
            ),
            TimelineItem(
                id: "timeline-6", taskID: "thread-demo-1", sequence: 6,
                kind: .commandOutput,
                body: "Test Suite 'T3SessionClientTests' passed\nExecuted 8 tests, with 0 failures.",
                createdAt: now.addingTimeInterval(-220), state: .succeeded, metadata: [:]
            ),
            TimelineItem(
                id: "timeline-7", taskID: "thread-demo-1", sequence: 7,
                kind: .assistantMessage,
                body:
                    "The native workspace is connected to the v1 host contract. One approval is waiting before I apply the final signing configuration.",
                createdAt: now.addingTimeInterval(-75), state: .succeeded, metadata: [:]
            ),
            TimelineItem(
                id: "timeline-agent-active-1", taskID: "thread-demo-agent-active", sequence: 1,
                kind: .reasoning, title: "Layout review",
                body: "Comparing compact and regular-width inspector layouts while preserving the parent task context.",
                createdAt: now.addingTimeInterval(-390), state: .succeeded, metadata: [:]
            ),
            TimelineItem(
                id: "timeline-agent-active-2", taskID: "thread-demo-agent-active", sequence: 2,
                kind: .assistantMessage,
                body:
                    "## Inspector findings\n\nThe active and completed groups remain stable. I’m validating the full-screen reader and its accessibility labels now.",
                createdAt: now.addingTimeInterval(-35), state: .streaming, metadata: [:]
            ),
            TimelineItem(
                id: "timeline-agent-done-1", taskID: "thread-demo-agent-done", sequence: 1,
                kind: .command, title: "Inspect protocol fields",
                body: "rg 'parentTaskID|agentNickname|agentRole' SlopLink",
                createdAt: now.addingTimeInterval(-780), state: .succeeded,
                metadata: ["cwd": project.rootPath]
            ),
            TimelineItem(
                id: "timeline-agent-done-2", taskID: "thread-demo-agent-done", sequence: 2,
                kind: .commandOutput,
                body: "Mapped child-thread identity, role, lifecycle status, and timeline fields.",
                createdAt: now.addingTimeInterval(-760), state: .succeeded, metadata: [:]
            ),
            TimelineItem(
                id: "timeline-agent-done-3", taskID: "thread-demo-agent-done", sequence: 3,
                kind: .assistantMessage,
                body:
                    "The protocol audit is complete. Child output can be loaded directly without changing the selected parent thread.",
                createdAt: now.addingTimeInterval(-310), state: .succeeded, metadata: [:]
            ),
        ]
        if ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_SCROLL_HISTORY"] == "1" {
            items.append(
                contentsOf: (0..<10).map { index in
                    TimelineItem(
                        id: "timeline-scroll-history-\(index)",
                        taskID: "thread-demo-1",
                        sequence: 20 + index,
                        kind: .assistantMessage,
                        body:
                            "History checkpoint \(index + 1): the host state was refreshed, the response was verified, and the next bounded step was prepared for review.",
                        createdAt: now.addingTimeInterval(-3_500 + Double(index * 290)),
                        state: .succeeded,
                        metadata: [:]
                    )
                })
        }
        if ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_CHAT_MOTION"] == "1" {
            items.append(contentsOf: [
                TimelineItem(
                    id: "timeline-chat-motion-reasoning",
                    taskID: "thread-demo-1",
                    sequence: 8,
                    kind: .reasoning,
                    title: "Shaping the interaction",
                    body: "Balancing motion, hierarchy, and scroll ownership while the response develops.",
                    createdAt: now.addingTimeInterval(-12),
                    state: .streaming,
                    metadata: [:]
                ),
                TimelineItem(
                    id: "timeline-chat-motion-assistant",
                    taskID: "thread-demo-1",
                    sequence: 9,
                    kind: .assistantMessage,
                    body:
                        "The conversation now follows the active response smoothly while keeping manual reading in your control.",
                    createdAt: now.addingTimeInterval(-4),
                    state: .streaming,
                    metadata: [:]
                ),
            ])
        }
        return items
    }

    static func approvals(now: Date = Date()) -> [ApprovalRequest] {
        if ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_MARKDOWN"] == "1"
            || ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_PLAN_ACTIONS"] == "1"
            || ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_CHAT_MOTION"] == "1"
        {
            return []
        }
        return [
            ApprovalRequest(
                id: "approval-demo-1",
                taskID: "thread-demo-1",
                kind: .command,
                title: "Run the release verification suite",
                detail: "Runs the focused checks in the selected demo workspace.",
                command: "swift test --parallel",
                workingDirectory: project.rootPath,
                createdAt: now.addingTimeInterval(-60),
                expiresAt: now.addingTimeInterval(600),
                risk: .medium,
                allowedDecisions: [.allowOnce, .allowForSession, .deny]
            )
        ]
    }

    private static func markdownTimeline(now: Date) -> [TimelineItem] {
        [
            TimelineItem(
                id: "timeline-markdown-user", taskID: "thread-demo-1", sequence: 1,
                kind: .userMessage, body: "Show the response formatting fixture.",
                createdAt: now.addingTimeInterval(-30), state: .succeeded, metadata: [:]
            ),
            TimelineItem(
                id: "timeline-markdown-assistant", taskID: "thread-demo-1", sequence: 2,
                kind: .assistantMessage,
                body: """
                    # Formatting ready

                    **Bold**, *emphasis*, `inline code`, and [Open README](README.md#L1) are interactive.

                    - [x] Markdown parsed
                    - [ ] Visual QA complete

                    > Links and controls stay available to VoiceOver.

                    | Surface | State | Detail |
                    | :--- | :---: | ---: |
                    | Tables | Ready | Spacious cells |
                    | Mermaid | Ready | Rendered flow |

                    ```mermaid
                    flowchart LR
                        Request[Request] --> Validate{Valid?}
                        Validate -->|Yes| Render[Render response]
                        Validate -->|No| Fallback[Show source]
                    ```

                    ```swift
                    let formatting = "ready"
                    ```

                    ![Local preview](brand/SlopLink-Marketing-1024.png)
                    """,
                createdAt: now.addingTimeInterval(-20), state: .succeeded, metadata: [:]
            ),
        ]
    }

    static let diffs: [FileDiff] = [
        FileDiff(
            path: "Sources/AppShell.swift",
            additions: 8,
            deletions: 1,
            lines: [
                DiffLine(oldLine: 1, newLine: 1, kind: .context, text: "import SwiftUI"),
                DiffLine(oldLine: 2, newLine: nil, kind: .deletion, text: "struct ContentView: View {"),
                DiffLine(oldLine: nil, newLine: 2, kind: .addition, text: "@main struct AtlasApp: App {"),
                DiffLine(
                    oldLine: nil, newLine: 3, kind: .addition,
                    text: "    @StateObject private var model = WorkspaceModel.live()"),
            ],
            isBinary: false
        )
    ]

    static let files: [RemoteFile] = [
        RemoteFile(path: "Sources", name: "Sources", kind: .directory),
        RemoteFile(
            path: "Sources/AppShell.swift", name: "AppShell.swift", kind: .file, byteCount: 1_842, modifiedAt: Date(),
            contentHash: "demo-hash"),
        RemoteFile(path: "Tests", name: "Tests", kind: .directory),
        RemoteFile(
            path: "Tests/AppShellTests.swift", name: "AppShellTests.swift", kind: .file, byteCount: 2_144,
            modifiedAt: Date(), contentHash: "demo-tests-hash"),
        RemoteFile(
            path: "README.md", name: "README.md", kind: .file, byteCount: 4_096, modifiedAt: Date(),
            contentHash: "demo-readme-hash"),
    ]

    static let fileContent = RemoteFileContent(
        path: "Sources/AppShell.swift",
        text: """
            import SwiftUI

            @main
            struct AtlasApp: App {
                var body: some Scene {
                    WindowGroup { WorkspaceView() }
                }
            }
            """,
        contentHash: "demo-hash",
        byteCount: 142,
        isTruncated: false
    )

    static let terminal = TerminalSession(
        id: "terminal-demo-1",
        taskID: "thread-demo-1",
        title: "atlas-app — zsh",
        workingDirectory: project.rootPath,
        shell: "/bin/zsh",
        rows: 36,
        columns: 120,
        isRunning: true
    )

    static let terminalText = """
        demo@sloplink-host:/srv/projects/atlas-app$ swift test --parallel
        Building for debugging...
        Build complete! (2.31s)
        Test Suite 'All tests' started

        test result: ok. 24 passed; 0 failed; 0 ignored
        demo@sloplink-host:/srv/projects/atlas-app$
        """

    static let galleryTerminals = [
        terminal,
        TerminalSession(
            id: "terminal-demo-2",
            taskID: "thread-demo-1",
            title: "docs-site — preview",
            workingDirectory: secondaryProject.rootPath,
            shell: "/bin/zsh",
            rows: 36,
            columns: 120,
            isRunning: true
        ),
        TerminalSession(
            id: "terminal-demo-3",
            taskID: "thread-demo-1",
            title: "atlas-app — logs",
            workingDirectory: project.rootPath,
            shell: "/bin/zsh",
            rows: 36,
            columns: 120,
            isRunning: true
        ),
    ]

    static let galleryTerminalText: [String: String] = [
        terminal.id: terminalText,
        "terminal-demo-2": """
        demo@sloplink-host:/srv/projects/docs-site$ npm run preview

        > docs-site 0.1.0 preview
        > vite preview --host 127.0.0.1

          Local: http://127.0.0.1:4173/
          ready in 312 ms
        """,
        "terminal-demo-3": """
        demo@sloplink-host:/srv/projects/atlas-app$ tail -f .build/server.log
        [info] preview server listening on 127.0.0.1:8080
        [info] health check passed
        [info] background sync completed in 184 ms
        """,
    ]

}
