import Foundation
import Testing

@testable import SlopLink

struct T3LifecycleProjectionTests {
    @Test func stockT3LifecycleNoiseIsFilteredFromTimeline() throws {
        let detail = makeDetail(
            latestTurnID: "turn-1",
            latestTurnState: "running",
            activities: [
                activity(id: "tool-started", kind: "tool.started", turnID: "turn-1"),
                activity(id: "task-started", kind: "task.started", turnID: "turn-1"),
                activity(id: "context-updated", kind: "context-window.updated", turnID: "turn-1"),
                activity(
                    id: "checkpoint",
                    kind: "runtime.notice",
                    turnID: "turn-1",
                    summary: "Checkpoint captured"
                ),
                activity(
                    id: "exit-plan-updated",
                    kind: "tool.updated",
                    turnID: "turn-1",
                    payload: .object([
                        "detail": .string("ExitPlanMode: proposed plan ready")
                    ])
                ),
                activity(
                    id: "exit-plan-completed",
                    kind: "tool.completed",
                    turnID: "turn-1",
                    payload: .object([
                        "detail": .string("ExitPlanMode: proposed plan ready")
                    ])
                ),
                activity(id: "reasoning-started", kind: "reasoning.started", turnID: "turn-1"),
            ]
        )

        let items = try T3WorkspaceAdapter.decodeTimeline(T3ModelAdapter.timeline(detail))

        #expect(items.map(\.id) == ["reasoning-started"])
        #expect(items.map(\.state) == [.streaming])
    }

    @Test func completedTurnLifecycleRowsAreNoLongerRenderedAsRunning() throws {
        let detail = makeDetail(
            latestTurnID: "turn-1",
            latestTurnState: "completed",
            activities: [
                activity(id: "started", kind: "reasoning.started", turnID: "turn-1"),
                activity(id: "updated", kind: "tool.updated", turnID: "turn-1"),
            ]
        )

        let items = try T3WorkspaceAdapter.decodeTimeline(T3ModelAdapter.timeline(detail))

        #expect(items.map(\.state) == [.succeeded, .succeeded])
    }

    @Test func activeTurnLifecycleRowsKeepTheirRunningIndicator() throws {
        let detail = makeDetail(
            latestTurnID: "turn-2",
            latestTurnState: "running",
            activities: [
                activity(id: "started", kind: "reasoning.started", turnID: "turn-2"),
                activity(id: "updated", kind: "tool.updated", turnID: "turn-2"),
            ]
        )

        let items = try T3WorkspaceAdapter.decodeTimeline(T3ModelAdapter.timeline(detail))

        #expect(items.map(\.state) == [.streaming, .streaming])
    }

    @Test func earlierTurnLifecycleRowsDoNotRestartDuringANewerActiveTurn() throws {
        let detail = makeDetail(
            latestTurnID: "turn-2",
            latestTurnState: "running",
            activities: [
                activity(id: "old-started", kind: "reasoning.started", turnID: "turn-1"),
                activity(id: "current-started", kind: "reasoning.started", turnID: "turn-2"),
            ]
        )

        let items = try T3WorkspaceAdapter.decodeTimeline(T3ModelAdapter.timeline(detail))

        #expect(items.map(\.state) == [.succeeded, .streaming])
    }

    @Test func activitySequenceOutranksProviderTimestampsInTimeline() throws {
        let detail = makeDetail(
            latestTurnID: "turn-1",
            latestTurnState: "completed",
            activities: [
                activity(
                    id: "sequence-2",
                    kind: "reasoning.completed",
                    turnID: "turn-1",
                    sequence: 2,
                    createdAt: "2026-07-30T18:00:01Z"
                ),
                activity(
                    id: "sequence-1",
                    kind: "reasoning.updated",
                    turnID: "turn-1",
                    sequence: 1,
                    createdAt: "2026-07-30T18:00:03Z"
                ),
            ]
        )

        let items = try T3WorkspaceAdapter.decodeTimeline(T3ModelAdapter.timeline(detail))

        #expect(items.map(\.id) == ["sequence-1", "sequence-2"])
    }

    @Test func matchingToolLifecycleRowsCollapseToCompletedEntry() throws {
        let payload: JSONValue = .object([
            "title": .string("Run tests"),
            "itemType": .string("command_execution"),
        ])
        let detail = makeDetail(
            latestTurnID: "turn-1",
            latestTurnState: "running",
            activities: [
                activity(
                    id: "tool-update-1",
                    kind: "tool.updated",
                    turnID: "turn-1",
                    sequence: 1,
                    summary: "Run tests",
                    payload: merging(
                        payload,
                        with: ["detail": .string("/bin/zsh -lc 'swift test'")]
                    )
                ),
                activity(
                    id: "tool-update-2",
                    kind: "tool.updated",
                    turnID: "turn-1",
                    sequence: 2,
                    summary: "Run tests",
                    payload: merging(
                        payload,
                        with: ["detail": .string("/bin/zsh -lc 'swift test'")]
                    )
                ),
                activity(
                    id: "tool-completed",
                    kind: "tool.completed",
                    turnID: "turn-1",
                    sequence: 3,
                    summary: "Run tests completed",
                    payload: merging(
                        payload,
                        with: [
                            "detail": .string(
                                "/bin/zsh -lc 'swift test' <exited with exit code 0>"
                            )
                        ]
                    )
                ),
            ]
        )

        let items = try T3WorkspaceAdapter.decodeTimeline(T3ModelAdapter.timeline(detail))
        let item = try #require(items.first)

        #expect(items.count == 1)
        #expect(item.id == "tool-update-1")
        #expect(item.state == .succeeded)
        #expect(item.metadata["t3_kind"] == "tool.completed")
    }

    @Test func stockToolItemTypesKeepDistinctNativeKindsAndData() throws {
        let itemTypes: [(String, TimelineKind)] = [
            ("file_change", .dynamicToolCall),
            ("web_search", .webSearch),
            ("image_view", .imageView),
            ("mcp_tool_call", .mcpToolCall),
            ("dynamic_tool_call", .dynamicToolCall),
            ("collab_agent_tool_call", .collaboration),
        ]
        let activities = itemTypes.enumerated().map { index, item in
            activity(
                id: "tool-\(index)",
                kind: "tool.completed",
                turnID: "turn-1",
                sequence: index + 1,
                summary: "Tool \(index)",
                payload: .object([
                    "itemType": .string(item.0),
                    "data": .object([
                        "path": .string("Sources/App.swift"),
                        "status": .string("updated"),
                    ]),
                ])
            )
        }
        let detail = makeDetail(
            latestTurnID: "turn-1",
            latestTurnState: "completed",
            activities: activities
        )

        let items = try T3WorkspaceAdapter.decodeTimeline(T3ModelAdapter.timeline(detail))

        #expect(items.map(\.kind) == itemTypes.map(\.1))
        #expect(items.map { $0.metadata["item_type"] } == itemTypes.map(\.0))
        #expect(
            items.allSatisfy {
                $0.metadata["data"] == #"{"path":"Sources/App.swift","status":"updated"}"#
            })
    }

    @Test func pendingInputAndActionablePlanProjectDistinctTaskStatuses() throws {
        var shell = T3ThreadShell(
            id: "thread-1",
            projectId: "project-1",
            title: "Lifecycle projection",
            modelSelection: nil,
            runtimeMode: "approval-required",
            interactionMode: "plan",
            branch: nil,
            worktreePath: nil,
            latestTurn: T3LatestTurn(
                turnId: "turn-1",
                state: "completed",
                requestedAt: "2026-07-30T18:00:00Z",
                startedAt: "2026-07-30T18:00:01Z",
                completedAt: "2026-07-30T18:01:00Z",
                assistantMessageId: nil
            ),
            createdAt: "2026-07-30T17:59:00Z",
            updatedAt: "2026-07-30T18:01:00Z",
            archivedAt: nil,
            session: nil,
            latestUserMessageAt: nil,
            hasPendingApprovals: false,
            hasPendingUserInput: true,
            hasActionableProposedPlan: true
        )

        let inputTask = try T3WorkspaceAdapter.decodeTask(
            T3ModelAdapter.task(shell, project: nil)
        )
        #expect(inputTask.status == .awaitingInput)
        #expect(inputTask.latestTurnRequestedAt != nil)
        #expect(inputTask.latestTurnStartedAt != nil)
        #expect(inputTask.latestTurnCompletedAt != nil)

        shell.hasPendingUserInput = false
        let planTask = try T3WorkspaceAdapter.decodeTask(
            T3ModelAdapter.task(shell, project: nil)
        )
        #expect(planTask.status == .planReady)

        shell.hasPendingApprovals = true
        let approvalTask = try T3WorkspaceAdapter.decodeTask(
            T3ModelAdapter.task(shell, project: nil)
        )
        #expect(approvalTask.status == .waitingForApproval)
    }

    @Test func detailTaskProjectionKeepsTheLatestDatedUserMessage() throws {
        var detail = makeDetail(
            latestTurnID: "turn-1",
            latestTurnState: "completed",
            activities: []
        )
        detail.messages = [
            T3Message(
                id: "latest-user",
                role: "user",
                text: "Latest prompt",
                turnId: "turn-1",
                streaming: false,
                createdAt: "2026-07-30T18:00:30Z",
                updatedAt: nil
            ),
            T3Message(
                id: "newer-assistant",
                role: "assistant",
                text: "Newer response",
                turnId: "turn-1",
                streaming: false,
                createdAt: "2026-07-30T18:00:40Z",
                updatedAt: nil
            ),
            T3Message(
                id: "undated-user",
                role: "user",
                text: "No timestamp",
                turnId: nil,
                streaming: false,
                createdAt: nil,
                updatedAt: nil
            ),
            T3Message(
                id: "older-user",
                role: "user",
                text: "Earlier prompt",
                turnId: "turn-1",
                streaming: false,
                createdAt: "2026-07-30T18:00:00Z",
                updatedAt: nil
            ),
        ]

        let task = try T3WorkspaceAdapter.decodeTask(
            T3ModelAdapter.task(detail, project: nil)
        )

        #expect(
            task.latestUserMessageAt
                == ISO8601DateFormatter().date(from: "2026-07-30T18:00:30Z")
        )
    }

    @Test func checkpointFilesAttachToTheirAssistantMessageWithoutCreatingPatchRows() throws {
        var detail = makeDetail(
            latestTurnID: "turn-1",
            latestTurnState: "completed",
            activities: []
        )
        detail.messages = [
            T3Message(
                id: "assistant-1",
                role: "assistant",
                text: "Implemented.",
                turnId: "turn-1",
                streaming: false,
                createdAt: "2026-07-30T18:00:30Z",
                updatedAt: "2026-07-30T18:00:31Z"
            )
        ]
        detail.checkpoints = [
            T3Checkpoint(
                turnId: "turn-1",
                checkpointTurnCount: 1,
                checkpointRef: "refs/t3/thread-1/1",
                status: "ready",
                files: [
                    T3CheckpointFile(
                        path: "Sources/App.swift",
                        kind: "modified",
                        additions: 3,
                        deletions: 1
                    )
                ],
                assistantMessageId: "assistant-1",
                completedAt: "2026-07-30T18:00:31Z"
            )
        ]

        let items = try T3WorkspaceAdapter.decodeTimeline(T3ModelAdapter.timeline(detail))
        let assistant = try #require(items.first(where: { $0.id == "assistant-1" }))

        #expect(!items.contains(where: { $0.kind == .fileChange }))
        #expect(assistant.metadata["t3_checkpoint_turn_count"] == "1")
        #expect(
            assistant.metadata["t3_checkpoint_files"]?.contains("Sources/App.swift") == true
        )
    }

    @Test func missingTimestampsRemainDeterministicAcrossTimelineProjections() throws {
        var detail = makeDetail(
            latestTurnID: "turn-1",
            latestTurnState: "completed",
            activities: []
        )
        detail.messages = [
            T3Message(
                id: "undated",
                role: "assistant",
                text: "Stable",
                turnId: "turn-1",
                streaming: false,
                createdAt: nil,
                updatedAt: nil
            )
        ]

        let first = try T3WorkspaceAdapter.decodeTimeline(T3ModelAdapter.timeline(detail))
        let second = try T3WorkspaceAdapter.decodeTimeline(T3ModelAdapter.timeline(detail))

        #expect(first == second)
        #expect(first.first?.createdAt == Date(timeIntervalSince1970: 0))
    }

    @Test func threadDetailKeepsAnUnimplementedPlanActionable() throws {
        var detail = makeDetail(
            latestTurnID: "turn-1",
            latestTurnState: "completed",
            activities: []
        )
        detail.interactionMode = "plan"
        detail.proposedPlans = [
            T3ProposedPlan(
                id: "plan-1",
                turnId: "turn-1",
                planMarkdown: "Keep the native iPad interface.",
                implementedAt: nil,
                createdAt: "2026-07-30T18:00:30Z",
                updatedAt: "2026-07-30T18:00:30Z"
            )
        ]

        let task = try T3WorkspaceAdapter.decodeTask(
            T3ModelAdapter.task(detail, project: nil)
        )

        #expect(task.status == .planReady)
    }

    @Test func planReadyRequiresPlanModeAndASettledLatestTurn() throws {
        var detail = makeDetail(
            latestTurnID: "turn-1",
            latestTurnState: "completed",
            activities: []
        )
        detail.proposedPlans = [
            T3ProposedPlan(
                id: "plan-1",
                turnId: "turn-1",
                planMarkdown: "Keep the native iPad interface.",
                implementedAt: nil,
                createdAt: "2026-07-30T18:00:30Z",
                updatedAt: "2026-07-30T18:00:30Z"
            )
        ]

        detail.interactionMode = "default"
        let defaultModeTask = try T3WorkspaceAdapter.decodeTask(
            T3ModelAdapter.task(detail, project: nil)
        )
        #expect(defaultModeTask.status != .planReady)

        detail.interactionMode = "plan"
        detail.latestTurn?.state = "running"
        detail.latestTurn?.completedAt = nil
        detail.session = T3Session(
            status: "running",
            activeTurnId: "turn-1",
            lastError: nil
        )
        let runningTask = try T3WorkspaceAdapter.decodeTask(
            T3ModelAdapter.task(detail, project: nil)
        )
        #expect(runningTask.status == .running)
    }

    @Test func onlyTheLatestSettledPlanIsMarkedActionable() throws {
        var detail = makeDetail(
            latestTurnID: "turn-1",
            latestTurnState: "completed",
            activities: []
        )
        detail.interactionMode = "plan"
        detail.proposedPlans = [
            T3ProposedPlan(
                id: "plan-older",
                turnId: "turn-1",
                planMarkdown: "Older plan",
                implementedAt: nil,
                createdAt: "2026-07-30T18:00:20Z",
                updatedAt: "2026-07-30T18:00:20Z"
            ),
            T3ProposedPlan(
                id: "plan-latest",
                turnId: "turn-1",
                planMarkdown: "Latest plan",
                implementedAt: nil,
                createdAt: "2026-07-30T18:00:30Z",
                updatedAt: "2026-07-30T18:00:30Z"
            ),
        ]

        let plans =
            try T3WorkspaceAdapter
            .decodeTimeline(T3ModelAdapter.timeline(detail))
            .filter { $0.kind == .plan }
        let older = try #require(plans.first { $0.id == "plan-older" })
        let latest = try #require(plans.first { $0.id == "plan-latest" })

        #expect(older.metadata["actionable"] == "false")
        #expect(latest.metadata["actionable"] == "true")
    }

    @Test func pendingRequestReducersHonorActivitySequence() {
        let questions: JSONValue = .array([
            .object([
                "id": .string("direction"),
                "header": .string("Direction"),
                "question": .string("Which direction?"),
                "options": .array([]),
                "multiSelect": .bool(false),
            ])
        ])
        let detail = makeDetail(
            latestTurnID: "turn-1",
            latestTurnState: "running",
            activities: [
                activity(
                    id: "approval-resolved",
                    kind: "approval.resolved",
                    turnID: "turn-1",
                    sequence: 2,
                    createdAt: "2026-07-30T18:00:01Z",
                    payload: .object(["requestId": .string("approval-1")])
                ),
                activity(
                    id: "approval-requested",
                    kind: "approval.requested",
                    turnID: "turn-1",
                    sequence: 1,
                    createdAt: "2026-07-30T18:00:03Z",
                    payload: .object([
                        "requestId": .string("approval-1"),
                        "requestKind": .string("command"),
                    ])
                ),
                activity(
                    id: "input-resolved",
                    kind: "user-input.resolved",
                    turnID: "turn-1",
                    sequence: 4,
                    createdAt: "2026-07-30T18:00:01Z",
                    payload: .object(["requestId": .string("input-1")])
                ),
                activity(
                    id: "input-requested",
                    kind: "user-input.requested",
                    turnID: "turn-1",
                    sequence: 3,
                    createdAt: "2026-07-30T18:00:03Z",
                    payload: .object([
                        "requestId": .string("input-1"),
                        "questions": questions,
                    ])
                ),
            ]
        )

        #expect(T3ModelAdapter.pendingApprovals(in: detail).isEmpty)
        #expect(T3ModelAdapter.pendingUserInputs(in: detail).isEmpty)
    }

    @Test func approvalProjectionPreservesFileReadAndDoesNotInventRisk() throws {
        let detail = makeDetail(
            latestTurnID: "turn-1",
            latestTurnState: "running",
            activities: [
                activity(
                    id: "read-requested",
                    kind: "approval.requested",
                    turnID: "turn-1",
                    sequence: 1,
                    payload: .object([
                        "requestId": .string("read-1"),
                        "requestKind": .string("file-read"),
                        "detail": .string("Read Config.xcconfig"),
                    ])
                ),
                activity(
                    id: "change-requested",
                    kind: "approval.requested",
                    turnID: "turn-1",
                    sequence: 2,
                    payload: .object([
                        "requestId": .string("change-1"),
                        "requestKind": .string("file-change"),
                        "detail": .string("Change project.yml"),
                    ])
                ),
                activity(
                    id: "access-requested",
                    kind: "approval.requested",
                    turnID: "turn-1",
                    sequence: 3,
                    payload: .object([
                        "requestId": .string("access-1"),
                        "requestKind": .string("file"),
                        "detail": .string("Access project files"),
                    ])
                ),
            ]
        )

        let projections = T3ModelAdapter.pendingApprovals(in: detail)
        let approvals = try projections.map {
            try T3WorkspaceAdapter.decodeApproval($0.workspaceObject)
        }

        #expect(approvals.map(\.kind) == [.fileRead, .fileChange, .fileAccess])
        #expect(approvals.allSatisfy { $0.risk == nil })
    }

    private func merging(
        _ payload: JSONValue,
        with values: [String: JSONValue]
    ) -> JSONValue {
        guard case .object(let existing) = payload else { return payload }
        return .object(existing.merging(values) { _, replacement in replacement })
    }

    private func makeDetail(
        latestTurnID: String,
        latestTurnState: String,
        activities: [T3Activity]
    ) -> T3ThreadDetail {
        T3ThreadDetail(
            id: "thread-1",
            projectId: "project-1",
            title: "Lifecycle projection",
            modelSelection: nil,
            runtimeMode: "approval-required",
            branch: nil,
            worktreePath: nil,
            latestTurn: T3LatestTurn(
                turnId: latestTurnID,
                state: latestTurnState,
                requestedAt: "2026-07-30T18:00:00Z",
                startedAt: "2026-07-30T18:00:01Z",
                completedAt: latestTurnState == "running" ? nil : "2026-07-30T18:01:00Z",
                assistantMessageId: nil
            ),
            createdAt: "2026-07-30T17:59:00Z",
            updatedAt: "2026-07-30T18:01:00Z",
            archivedAt: nil,
            deletedAt: nil,
            session: nil,
            messages: [],
            proposedPlans: [],
            activities: activities
        )
    }

    private func activity(
        id: String,
        kind: String,
        turnID: String?,
        sequence: Int? = nil,
        createdAt: String? = nil,
        summary: String? = nil,
        payload: JSONValue? = nil
    ) -> T3Activity {
        T3Activity(
            id: id,
            tone: kind.hasPrefix("tool.") ? "tool" : "info",
            kind: kind,
            summary: summary ?? kind,
            payload: payload,
            turnId: turnID,
            sequence: sequence,
            createdAt: createdAt
                ?? (id.contains("current") || id == "updated"
                    ? "2026-07-30T18:00:03Z"
                    : "2026-07-30T18:00:02Z")
        )
    }
}
