import Foundation
import Testing

@testable import SlopLink

struct T3ThreadEventReducerTests {
    @Test func streamingMessageEventsUpdateOneStableMessage() throws {
        var snapshot = baseSnapshot()
        snapshot.thread.session = T3Session(
            status: "running",
            activeTurnId: "turn-1",
            lastError: nil,
            updatedAt: "2026-08-05T10:00:00Z"
        )
        snapshot.thread.messages = [
            T3Message(
                id: "assistant-1",
                role: "assistant",
                text: "Hello",
                turnId: "turn-1",
                streaming: true,
                createdAt: "2026-08-05T10:00:00Z",
                updatedAt: "2026-08-05T10:00:00Z"
            )
        ]

        snapshot = try updatedSnapshot(
            from: T3ThreadEventReducer.reduce(
                event(
                    sequence: 21,
                    type: "thread.message-sent",
                    payload: .object([
                        "threadId": .string("thread-1"),
                        "messageId": .string("assistant-1"),
                        "role": .string("assistant"),
                        "text": .string(" world"),
                        "turnId": .string("turn-1"),
                        "streaming": .bool(true),
                        "createdAt": .string("2026-08-05T10:00:00Z"),
                        "updatedAt": .string("2026-08-05T10:00:01Z"),
                    ])
                ),
                into: snapshot
            ))

        #expect(snapshot.snapshotSequence == 21)
        #expect(snapshot.thread.messages?.count == 1)
        #expect(snapshot.thread.messages?.first?.id == "assistant-1")
        #expect(snapshot.thread.messages?.first?.text == "Hello world")
        #expect(snapshot.thread.messages?.first?.streaming == true)

        snapshot = try updatedSnapshot(
            from: T3ThreadEventReducer.reduce(
                event(
                    sequence: 22,
                    type: "thread.message-sent",
                    payload: .object([
                        "threadId": .string("thread-1"),
                        "messageId": .string("assistant-1"),
                        "role": .string("assistant"),
                        "text": .string(""),
                        "turnId": .string("turn-1"),
                        "streaming": .bool(false),
                        "createdAt": .string("2026-08-05T10:00:00Z"),
                        "updatedAt": .string("2026-08-05T10:00:02Z"),
                    ])
                ),
                into: snapshot
            ))

        #expect(snapshot.thread.messages?.first?.text == "Hello world")
        #expect(snapshot.thread.messages?.first?.streaming == false)
    }

    @Test func runningSessionProjectsWorkBeforeTheFirstAssistantToken() throws {
        var snapshot = baseSnapshot()
        snapshot.thread.latestTurn = nil

        snapshot = try updatedSnapshot(
            from: T3ThreadEventReducer.reduce(
                event(
                    sequence: 21,
                    type: "thread.session-set",
                    payload: .object([
                        "threadId": .string("thread-1"),
                        "session": .object([
                            "status": .string("running"),
                            "activeTurnId": .string("turn-2"),
                            "lastError": .null,
                            "updatedAt": .string("2026-08-05T10:00:01Z"),
                        ]),
                    ])
                ),
                into: snapshot
            ))

        let task = try T3WorkspaceAdapter.decodeTask(
            T3ModelAdapter.task(snapshot.thread, project: nil)
        )
        let timeline = try T3WorkspaceAdapter.decodeTimeline(
            T3ModelAdapter.timeline(snapshot.thread)
        )
        #expect(task.status == .running)
        #expect(task.currentTurnID == "turn-2")
        #expect(task.latestTurnStartedAt != nil)
        #expect(timeline.isEmpty)
    }

    @Test func turnDiffEventAttachesCheckpointToAssistantProjection() throws {
        var snapshot = baseSnapshot()
        snapshot.thread.messages = [
            T3Message(
                id: "assistant-1",
                role: "assistant",
                text: "Done",
                turnId: "turn-1",
                streaming: false,
                createdAt: "2026-08-05T10:00:00Z",
                updatedAt: "2026-08-05T10:00:01Z"
            )
        ]

        snapshot = try updatedSnapshot(
            from: T3ThreadEventReducer.reduce(
                event(
                    sequence: 21,
                    type: "thread.turn-diff-completed",
                    payload: .object([
                        "threadId": .string("thread-1"),
                        "turnId": .string("turn-1"),
                        "checkpointTurnCount": .number(1),
                        "checkpointRef": .string("refs/t3/thread-1/1"),
                        "status": .string("ready"),
                        "files": .array([
                            .object([
                                "path": .string("Sources/App.swift"),
                                "kind": .string("modified"),
                                "additions": .number(4),
                                "deletions": .number(2),
                            ])
                        ]),
                        "assistantMessageId": .string("assistant-1"),
                        "completedAt": .string("2026-08-05T10:00:02Z"),
                    ])
                ),
                into: snapshot
            ))

        let timeline = try T3WorkspaceAdapter.decodeTimeline(
            T3ModelAdapter.timeline(snapshot.thread)
        )
        let assistant = try #require(timeline.first(where: { $0.id == "assistant-1" }))
        #expect(snapshot.thread.checkpoints?.first?.files.first?.path == "Sources/App.swift")
        #expect(assistant.metadata["t3_checkpoint_turn_count"] == "1")
        #expect(!timeline.contains(where: { $0.kind == .fileChange }))
    }

    @Test func changingToolProgressKeepsOneStableTimelineIdentity() throws {
        var snapshot = baseSnapshot()
        for (offset, kind, detail) in [
            (1, "tool.updated", "Running tests"),
            (2, "tool.updated", "Running 12 tests"),
            (3, "tool.completed", "12 tests passed"),
        ] {
            snapshot = try updatedSnapshot(
                from: T3ThreadEventReducer.reduce(
                    event(
                        sequence: 20 + offset,
                        type: "thread.activity-appended",
                        payload: .object([
                            "threadId": .string("thread-1"),
                            "activity": .object([
                                "id": .string("activity-\(offset)"),
                                "tone": .string("tool"),
                                "kind": .string(kind),
                                "summary": .string("Run tests"),
                                "payload": .object([
                                    "itemType": .string("command_execution"),
                                    "title": .string("Run tests"),
                                    "detail": .string(detail),
                                ]),
                                "turnId": .string("turn-1"),
                                "sequence": .number(Double(offset)),
                                "createdAt": .string("2026-08-05T10:00:0\(offset)Z"),
                            ]),
                        ])
                    ),
                    into: snapshot
                ))
        }

        let timeline = try T3WorkspaceAdapter.decodeTimeline(
            T3ModelAdapter.timeline(snapshot.thread)
        )
        #expect(timeline.count == 1)
        #expect(timeline.first?.id == "activity-1")
        #expect(timeline.first?.state == .succeeded)
    }

    @Test func unknownEventsRequestOneRecoverySnapshot() {
        let reduction = T3ThreadEventReducer.reduce(
            event(
                sequence: 21,
                type: "thread.future-event",
                payload: .object(["threadId": .string("thread-1")])
            ),
            into: baseSnapshot()
        )
        #expect(reduction == .requiresSnapshot)
    }

    private func updatedSnapshot(
        from reduction: T3ThreadEventReduction
    ) throws -> T3ThreadDetailSnapshot {
        guard case .updated(let snapshot) = reduction else {
            Issue.record("Expected an updated thread snapshot")
            throw T3SessionError.protocolFailure("Expected an updated thread snapshot")
        }
        return snapshot
    }

    private func event(
        sequence: Int,
        type: String,
        payload: JSONValue
    ) -> JSONValue {
        .object([
            "sequence": .number(Double(sequence)),
            "eventId": .string("event-\(sequence)"),
            "aggregateKind": .string("thread"),
            "aggregateId": .string("thread-1"),
            "occurredAt": .string("2026-08-05T10:00:00Z"),
            "type": .string(type),
            "payload": payload,
        ])
    }

    private func baseSnapshot() -> T3ThreadDetailSnapshot {
        T3ThreadDetailSnapshot(
            snapshotSequence: 20,
            thread: T3ThreadDetail(
                id: "thread-1",
                projectId: "project-1",
                title: "Streaming",
                modelSelection: T3ModelSelection(
                    instanceId: "codex-main",
                    model: "gpt-5.6",
                    options: nil
                ),
                runtimeMode: "approval-required",
                interactionMode: "default",
                branch: "main",
                worktreePath: nil,
                latestTurn: T3LatestTurn(
                    turnId: "turn-1",
                    state: "running",
                    requestedAt: "2026-08-05T10:00:00Z",
                    startedAt: "2026-08-05T10:00:00Z",
                    completedAt: nil,
                    assistantMessageId: "assistant-1"
                ),
                createdAt: "2026-08-05T09:59:00Z",
                updatedAt: "2026-08-05T10:00:00Z",
                archivedAt: nil,
                deletedAt: nil,
                session: nil,
                messages: [],
                proposedPlans: [],
                activities: [],
                checkpoints: []
            )
        )
    }
}
