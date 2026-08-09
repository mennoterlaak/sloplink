import Foundation

enum T3ThreadEventReduction: Equatable, Sendable {
    case updated(T3ThreadDetailSnapshot)
    case deleted(sequence: Int)
    case unchanged
    case requiresSnapshot
}

/// Applies T3's orchestration subscription events to the cached thread detail.
/// Full HTTP snapshots are reserved for initial hydration and recovery from an
/// unknown or malformed event, matching T3's own client-runtime reducer model.
enum T3ThreadEventReducer {
    static func reduce(
        _ value: JSONValue,
        into current: T3ThreadDetailSnapshot
    ) -> T3ThreadEventReduction {
        guard case .object(let event) = value,
            let type = event["type"]?.stringValue,
            let sequence = event["sequence"]?.intValue,
            sequence > current.snapshotSequence,
            let occurredAt = event["occurredAt"]?.stringValue,
            let payloadValue = event["payload"],
            case .object(let payload) = payloadValue
        else {
            if value["sequence"]?.intValue.map({ $0 <= current.snapshotSequence }) == true {
                return .unchanged
            }
            return .requiresSnapshot
        }

        if let aggregateID = event["aggregateId"]?.stringValue,
            aggregateID != current.thread.id
        {
            return .requiresSnapshot
        }
        if let payloadThreadID = payload["threadId"]?.stringValue,
            payloadThreadID != current.thread.id
        {
            return .requiresSnapshot
        }

        func updated(_ thread: T3ThreadDetail) -> T3ThreadEventReduction {
            .updated(T3ThreadDetailSnapshot(snapshotSequence: sequence, thread: thread))
        }

        var thread = current.thread
        switch type {
        case "thread.created":
            guard let created = try? payloadValue.decode(ThreadCreatedPayload.self) else {
                return .requiresSnapshot
            }
            return updated(
                T3ThreadDetail(
                    id: created.threadId,
                    projectId: created.projectId,
                    title: created.title,
                    modelSelection: created.modelSelection,
                    runtimeMode: created.runtimeMode,
                    interactionMode: created.interactionMode,
                    branch: created.branch,
                    worktreePath: created.worktreePath,
                    latestTurn: nil,
                    createdAt: created.createdAt,
                    updatedAt: created.updatedAt,
                    archivedAt: nil,
                    deletedAt: nil,
                    session: nil,
                    messages: [],
                    proposedPlans: [],
                    activities: [],
                    checkpoints: []
                ))

        case "thread.deleted":
            return .deleted(sequence: sequence)

        case "thread.archived":
            guard let archivedAt = payload["archivedAt"]?.stringValue else {
                return .requiresSnapshot
            }
            thread.archivedAt = archivedAt
            thread.updatedAt = payload["updatedAt"]?.stringValue ?? occurredAt

        case "thread.unarchived":
            thread.archivedAt = nil
            thread.updatedAt = payload["updatedAt"]?.stringValue ?? occurredAt

        case "thread.settled":
            guard let settledAt = payload["settledAt"]?.stringValue else {
                return .requiresSnapshot
            }
            thread.settledOverride = "settled"
            thread.settledAt = settledAt
            thread.updatedAt = payload["updatedAt"]?.stringValue ?? occurredAt

        case "thread.unsettled":
            thread.settledOverride = payload["reason"]?.stringValue == "user" ? "active" : nil
            thread.settledAt = nil
            thread.updatedAt = payload["updatedAt"]?.stringValue ?? occurredAt

        case "thread.snoozed":
            guard let snoozedUntil = payload["snoozedUntil"]?.stringValue,
                let snoozedAt = payload["snoozedAt"]?.stringValue
            else {
                return .requiresSnapshot
            }
            thread.snoozedUntil = snoozedUntil
            thread.snoozedAt = snoozedAt
            thread.updatedAt = payload["updatedAt"]?.stringValue ?? occurredAt

        case "thread.unsnoozed":
            thread.snoozedUntil = nil
            thread.snoozedAt = nil
            thread.updatedAt = payload["updatedAt"]?.stringValue ?? occurredAt

        case "thread.pinned", "thread.unpinned":
            // Pinning is currently shell-only in SlopLink. Advancing the cached
            // sequence avoids replaying an event that does not affect chat.
            thread.updatedAt = payload["updatedAt"]?.stringValue ?? occurredAt

        case "thread.meta-updated":
            if let title = payload["title"]?.stringValue { thread.title = title }
            if let selection = payload["modelSelection"],
                let decoded = try? selection.decode(T3ModelSelection.self)
            {
                thread.modelSelection = decoded
            }
            if payload.keys.contains("branch") {
                thread.branch = payload["branch"]?.stringValue
            }
            if payload.keys.contains("worktreePath") {
                thread.worktreePath = payload["worktreePath"]?.stringValue
            }
            thread.updatedAt = payload["updatedAt"]?.stringValue ?? occurredAt

        case "thread.runtime-mode-set":
            guard let runtimeMode = payload["runtimeMode"]?.stringValue else {
                return .requiresSnapshot
            }
            thread.runtimeMode = runtimeMode
            thread.updatedAt = payload["updatedAt"]?.stringValue ?? occurredAt

        case "thread.interaction-mode-set":
            guard let interactionMode = payload["interactionMode"]?.stringValue else {
                return .requiresSnapshot
            }
            thread.interactionMode = interactionMode
            thread.updatedAt = payload["updatedAt"]?.stringValue ?? occurredAt

        case "thread.turn-start-requested":
            if let selection = payload["modelSelection"],
                let decoded = try? selection.decode(T3ModelSelection.self)
            {
                thread.modelSelection = decoded
            }
            if let runtimeMode = payload["runtimeMode"]?.stringValue {
                thread.runtimeMode = runtimeMode
            }
            if let interactionMode = payload["interactionMode"]?.stringValue {
                thread.interactionMode = interactionMode
            }
            thread.updatedAt = occurredAt

        case "thread.turn-interrupt-requested":
            guard let turnID = payload["turnId"]?.stringValue else {
                return updated(thread)
            }
            if var latestTurn = thread.latestTurn, latestTurn.turnId == turnID {
                let createdAt = payload["createdAt"]?.stringValue ?? occurredAt
                latestTurn.state = "interrupted"
                latestTurn.startedAt = latestTurn.startedAt ?? createdAt
                latestTurn.completedAt = latestTurn.completedAt ?? createdAt
                thread.latestTurn = latestTurn
                thread.updatedAt = occurredAt
            }

        case "thread.message-sent":
            guard let message = try? payloadValue.decode(MessagePayload.self) else {
                return .requiresSnapshot
            }
            var messages = thread.messages ?? []
            if let index = messages.firstIndex(where: { $0.id == message.messageId }) {
                var existing = messages[index]
                if message.streaming {
                    existing.text += message.text
                } else if !message.text.isEmpty {
                    existing.text = message.text
                }
                existing.streaming = message.streaming
                existing.turnId = message.turnId ?? existing.turnId
                if !message.streaming { existing.updatedAt = message.updatedAt }
                messages[index] = existing
            } else {
                messages.append(
                    T3Message(
                        id: message.messageId,
                        role: message.role,
                        text: message.text,
                        turnId: message.turnId,
                        streaming: message.streaming,
                        createdAt: message.createdAt,
                        updatedAt: message.updatedAt
                    ))
            }
            thread.messages = messages
            if message.role == "assistant", let turnID = message.turnId {
                let turnStillRunning =
                    thread.session?.status == "running"
                    && thread.session?.activeTurnId == turnID
                let settlesTurn = !message.streaming && !turnStillRunning
                if thread.latestTurn == nil || thread.latestTurn?.turnId == turnID {
                    let previous = thread.latestTurn
                    thread.latestTurn = T3LatestTurn(
                        turnId: turnID,
                        state: settlesTurn
                            ? terminalTurnState(previous?.state)
                            : "running",
                        requestedAt: previous?.requestedAt ?? message.createdAt,
                        startedAt: previous?.startedAt ?? message.createdAt,
                        completedAt: settlesTurn
                            ? message.updatedAt
                            : previous?.completedAt,
                        assistantMessageId: message.messageId,
                        sourceProposedPlan: previous?.sourceProposedPlan
                    )
                }
                thread.checkpoints = (thread.checkpoints ?? []).map { checkpoint in
                    guard checkpoint.turnId == turnID else { return checkpoint }
                    var rebound = checkpoint
                    rebound.assistantMessageId = message.messageId
                    return rebound
                }
            }
            thread.updatedAt = occurredAt

        case "thread.session-set":
            guard let sessionValue = payload["session"],
                let session = try? sessionValue.decode(T3Session.self)
            else {
                return .requiresSnapshot
            }
            thread.session = session
            if session.status == "running", let activeTurnID = session.activeTurnId {
                let previous =
                    thread.latestTurn?.turnId == activeTurnID
                    ? thread.latestTurn
                    : nil
                thread.latestTurn = T3LatestTurn(
                    turnId: activeTurnID,
                    state: "running",
                    requestedAt: previous?.requestedAt ?? session.updatedAt ?? occurredAt,
                    startedAt: previous?.startedAt ?? session.updatedAt ?? occurredAt,
                    completedAt: nil,
                    assistantMessageId: previous?.assistantMessageId,
                    sourceProposedPlan: previous?.sourceProposedPlan
                )
            } else if var latestTurn = thread.latestTurn,
                latestTurn.state == "running",
                let state = settledTurnState(for: session.status)
            {
                latestTurn.state = state
                latestTurn.completedAt = session.updatedAt ?? occurredAt
                thread.latestTurn = latestTurn
            }
            thread.updatedAt = occurredAt

        case "thread.session-stop-requested":
            if var session = thread.session {
                session.status = "stopped"
                session.activeTurnId = nil
                session.updatedAt = payload["createdAt"]?.stringValue ?? occurredAt
                thread.session = session
                thread.updatedAt = occurredAt
            }

        case "thread.proposed-plan-upserted":
            guard let planValue = payload["proposedPlan"],
                let plan = try? planValue.decode(T3ProposedPlan.self)
            else {
                return .requiresSnapshot
            }
            var plans = (thread.proposedPlans ?? []).filter { $0.id != plan.id }
            plans.append(plan)
            plans.sort {
                if $0.createdAt != $1.createdAt { return ($0.createdAt ?? "") < ($1.createdAt ?? "") }
                return $0.id < $1.id
            }
            thread.proposedPlans = plans
            thread.updatedAt = occurredAt

        case "thread.turn-diff-completed":
            guard let checkpoint = try? payloadValue.decode(CheckpointPayload.self) else {
                return .requiresSnapshot
            }
            let summary = checkpoint.summary
            var checkpoints = thread.checkpoints ?? []
            if let existing = checkpoints.first(where: { $0.turnId == summary.turnId }),
                existing.status != "missing", summary.status == "missing"
            {
                return updated(thread)
            }
            checkpoints.removeAll { $0.turnId == summary.turnId }
            checkpoints.append(summary)
            checkpoints.sort {
                if $0.checkpointTurnCount != $1.checkpointTurnCount {
                    return $0.checkpointTurnCount < $1.checkpointTurnCount
                }
                return $0.turnId < $1.turnId
            }
            thread.checkpoints = checkpoints
            let turnStillRunning =
                thread.session?.status == "running"
                && thread.session?.activeTurnId == summary.turnId
            if !turnStillRunning,
                thread.latestTurn == nil || thread.latestTurn?.turnId == summary.turnId
            {
                let previous = thread.latestTurn
                thread.latestTurn = T3LatestTurn(
                    turnId: summary.turnId,
                    state: summary.status == "error" ? "error" : "completed",
                    requestedAt: previous?.requestedAt ?? summary.completedAt,
                    startedAt: previous?.startedAt ?? summary.completedAt,
                    completedAt: summary.completedAt,
                    assistantMessageId: summary.assistantMessageId,
                    sourceProposedPlan: previous?.sourceProposedPlan
                )
            }
            thread.updatedAt = occurredAt

        case "thread.reverted":
            guard let turnCount = payload["turnCount"]?.intValue else {
                return .requiresSnapshot
            }
            let checkpoints = (thread.checkpoints ?? [])
                .filter { $0.checkpointTurnCount <= turnCount }
                .sorted { $0.checkpointTurnCount < $1.checkpointTurnCount }
            let retainedTurnIDs = Set(checkpoints.map(\.turnId))
            thread.checkpoints = checkpoints
            thread.messages = (thread.messages ?? []).filter { message in
                message.role == "system"
                    || message.turnId == nil
                    || retainedTurnIDs.contains(message.turnId ?? "")
            }
            thread.proposedPlans = (thread.proposedPlans ?? []).filter {
                $0.turnId == nil || retainedTurnIDs.contains($0.turnId ?? "")
            }
            thread.activities = (thread.activities ?? []).filter {
                $0.turnId == nil || retainedTurnIDs.contains($0.turnId ?? "")
            }
            if let latest = checkpoints.last {
                thread.latestTurn = T3LatestTurn(
                    turnId: latest.turnId,
                    state: latest.status == "error" ? "error" : "completed",
                    requestedAt: latest.completedAt,
                    startedAt: latest.completedAt,
                    completedAt: latest.completedAt,
                    assistantMessageId: latest.assistantMessageId
                )
            } else {
                thread.latestTurn = nil
            }
            thread.updatedAt = occurredAt

        case "thread.activity-appended":
            guard let activityValue = payload["activity"],
                let activity = try? activityValue.decode(T3Activity.self)
            else {
                return .requiresSnapshot
            }
            let supersedesContextWindow = isResolvableContextWindowActivity(activity)
            var activities = (thread.activities ?? []).filter { existing in
                existing.id != activity.id
                    && !(supersedesContextWindow
                        && existing.turnId == activity.turnId
                        && isResolvableContextWindowActivity(existing))
            }
            activities.append(activity)
            activities.sort(by: activityComesBefore)
            thread.activities = activities
            thread.updatedAt = occurredAt

        case "thread.approval-response-requested",
            "thread.user-input-response-requested",
            "thread.checkpoint-revert-requested":
            break

        case "project.created", "project.meta-updated", "project.deleted":
            break

        default:
            return .requiresSnapshot
        }
        return updated(thread)
    }

    private static func terminalTurnState(_ previous: String?) -> String {
        switch previous {
        case "interrupted": "interrupted"
        case "error": "error"
        default: "completed"
        }
    }

    private static func settledTurnState(for status: String) -> String? {
        switch status {
        case "idle", "ready": "completed"
        case "error": "error"
        case "interrupted", "stopped": "interrupted"
        default: nil
        }
    }

    private static func isResolvableContextWindowActivity(_ activity: T3Activity) -> Bool {
        guard activity.kind == "context-window.updated",
            case .number(let usedTokens)? = activity.payload?["usedTokens"]
        else {
            return false
        }
        return usedTokens.isFinite && usedTokens >= 0
    }

    private static func activityComesBefore(_ left: T3Activity, _ right: T3Activity) -> Bool {
        switch (left.sequence, right.sequence) {
        case (let leftSequence?, let rightSequence?) where leftSequence != rightSequence:
            return leftSequence < rightSequence
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            break
        }
        if left.createdAt != right.createdAt {
            return (left.createdAt ?? "") < (right.createdAt ?? "")
        }
        return left.id < right.id
    }
}

private struct ThreadCreatedPayload: Decodable {
    var threadId: String
    var projectId: String
    var title: String
    var modelSelection: T3ModelSelection
    var runtimeMode: String
    var interactionMode: String?
    var branch: String?
    var worktreePath: String?
    var createdAt: String
    var updatedAt: String
}

private struct MessagePayload: Decodable {
    var threadId: String
    var messageId: String
    var role: String
    var text: String
    var turnId: String?
    var streaming: Bool
    var createdAt: String
    var updatedAt: String
}

private struct CheckpointPayload: Decodable {
    var threadId: String
    var turnId: String
    var checkpointTurnCount: Int
    var checkpointRef: String
    var status: String
    var files: [T3CheckpointFile]
    var assistantMessageId: String?
    var completedAt: String

    var summary: T3Checkpoint {
        T3Checkpoint(
            turnId: turnId,
            checkpointTurnCount: checkpointTurnCount,
            checkpointRef: checkpointRef,
            status: status,
            files: files,
            assistantMessageId: assistantMessageId,
            completedAt: completedAt
        )
    }
}
