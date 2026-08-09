import Foundation

// The orchestration HTTP surface is intentionally decoded independently from
// the app's workspace domain models. T3 evolves its projections additively, so the
// fields that are not essential to SlopLink remain optional here.
struct T3ShellSnapshot: Codable, Equatable, Sendable {
    var snapshotSequence: Int
    var projects: [T3ProjectShell]
    var threads: [T3ThreadShell]
    var updatedAt: String?
}

struct T3ProjectShell: Codable, Equatable, Sendable {
    var id: String
    var title: String
    var workspaceRoot: String
    var defaultModelSelection: T3ModelSelection?
    var createdAt: String?
    var updatedAt: String?
    var deletedAt: String?
}

struct T3ModelSelection: Codable, Equatable, Sendable {
    var instanceId: String
    var model: String
    var options: JSONValue?
}

/// The provider portion of T3's live `server.getConfig` response.
///
/// The raw response is retained by `T3SessionClient` for forward-compatible
/// UI decoding. These deliberately narrow models are only the fields the native
/// service needs to build model choices and valid model selections.
struct T3ServerConfigCatalog: Codable, Equatable, Sendable {
    var providers: [T3ServerProvider]
    var settings: JSONValue?

    /// `server.getConfig` exposes both the discovered provider descriptors and
    /// the persisted settings that name/configure each instance. T3's web UI
    /// treats the latter as the user-facing override, so do the same before
    /// projecting providers into the native picker.
    func applyingSettingsOverrides() -> T3ServerConfigCatalog {
        guard case .object(let settingsObject)? = settings else { return self }
        let instances: [String: JSONValue]
        if case .object(let value)? = settingsObject["providerInstances"] {
            instances = value
        } else {
            instances = [:]
        }
        let legacyProviders: [String: JSONValue]
        if case .object(let value)? = settingsObject["providers"] {
            legacyProviders = value
        } else {
            legacyProviders = [:]
        }

        var result = self
        result.providers = providers.map { provider in
            var provider = provider
            let configured =
                instances[provider.instanceId]
                ?? (provider.instanceId == provider.driver
                    ? legacyProviders[provider.driver]
                    : nil)
            guard case .object(let overrides)? = configured else { return provider }
            provider.displayName =
                overrides["displayName"]?.stringValue
                ?? overrides["display_name"]?.stringValue
                ?? provider.displayName
            provider.accentColor =
                overrides["accentColor"]?.stringValue
                ?? overrides["accent_color"]?.stringValue
                ?? provider.accentColor
            if case .bool(let enabled)? = overrides["enabled"] {
                provider.enabled = enabled
            }
            return provider
        }
        return result
    }
}

struct T3ServerProvider: Codable, Equatable, Sendable {
    var instanceId: String
    var driver: String
    var displayName: String?
    var accentColor: String?
    var badgeLabel: String?
    var continuation: T3ServerProviderContinuation?
    var showInteractionModeToggle: Bool?
    var requiresNewThreadForModelChange: Bool?
    var enabled: Bool
    var installed: Bool
    var version: String?
    var status: String
    var auth: T3ServerProviderAuth
    var checkedAt: String
    var message: String?
    var availability: String?
    var unavailableReason: String?
    var models: [T3ServerProviderModel]

    var isPickerReady: Bool {
        enabled && availability != "unavailable" && status == "ready"
    }

    var effectiveDisplayName: String {
        let configured = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let configured, !configured.isEmpty { return configured }
        return switch driver {
        case "codex": "Codex"
        case "claudeAgent": "Claude"
        case "cursor": "Cursor"
        case "grok": "Grok"
        case "opencode": "OpenCode"
        default: driver
        }
    }
}

struct T3ServerProviderContinuation: Codable, Equatable, Sendable {
    var groupKey: String
}

struct T3ServerProviderAuth: Codable, Equatable, Sendable {
    var status: String
    var type: String?
    var label: String?
    var email: String?
}

struct T3ServerProviderModel: Codable, Equatable, Sendable {
    var slug: String
    var name: String
    var shortName: String?
    var subProvider: String?
    var isCustom: Bool
    var isDefault: Bool?
    var capabilities: T3ServerProviderModelCapabilities?
}

struct T3ServerProviderModelCapabilities: Codable, Equatable, Sendable {
    var optionDescriptors: [T3ServerProviderOptionDescriptor]?
}

struct T3ServerProviderOptionDescriptor: Codable, Equatable, Sendable {
    var id: String
    var label: String
    var description: String?
    var type: String
    var options: [T3ServerProviderOptionChoice]?
    var currentValue: JSONValue?
    var promptInjectedValues: [String]?

    var defaultValue: JSONValue? {
        if let currentValue { return currentValue }
        guard type == "select",
            let choice = options?.first(where: { $0.isDefault == true })
        else {
            return nil
        }
        return .string(choice.id)
    }
}

struct T3ServerProviderOptionChoice: Codable, Equatable, Sendable {
    var id: String
    var label: String
    var description: String?
    var isDefault: Bool?
}

struct T3LatestTurn: Codable, Equatable, Sendable {
    var turnId: String
    var state: String
    var requestedAt: String?
    var startedAt: String?
    var completedAt: String?
    var assistantMessageId: String?
    var sourceProposedPlan: T3SourceProposedPlanReference? = nil
}

struct T3SourceProposedPlanReference: Codable, Equatable, Sendable {
    var threadId: String
    var planId: String
}

struct T3Session: Codable, Equatable, Sendable {
    var status: String
    var activeTurnId: String?
    var lastError: String?
    var updatedAt: String? = nil
}

struct T3ThreadShell: Codable, Equatable, Sendable {
    var id: String
    var projectId: String
    var title: String
    var modelSelection: T3ModelSelection?
    var runtimeMode: String?
    var interactionMode: String? = nil
    var branch: String?
    var worktreePath: String?
    var latestTurn: T3LatestTurn?
    var createdAt: String?
    var updatedAt: String?
    var archivedAt: String?
    var session: T3Session?
    var latestUserMessageAt: String?
    var hasPendingApprovals: Bool?
    var hasPendingUserInput: Bool?
    var hasActionableProposedPlan: Bool?
    var settledOverride: String? = nil
    var settledAt: String? = nil
    var snoozedAt: String? = nil
    var snoozedUntil: String? = nil
}

struct T3ThreadDetailSnapshot: Codable, Equatable, Sendable {
    var snapshotSequence: Int
    var thread: T3ThreadDetail
}

struct T3ThreadDetail: Codable, Equatable, Sendable {
    var id: String
    var projectId: String
    var title: String
    var modelSelection: T3ModelSelection?
    var runtimeMode: String?
    var interactionMode: String? = nil
    var branch: String?
    var worktreePath: String?
    var latestTurn: T3LatestTurn?
    var createdAt: String?
    var updatedAt: String?
    var archivedAt: String?
    var deletedAt: String?
    var session: T3Session?
    var messages: [T3Message]?
    var proposedPlans: [T3ProposedPlan]?
    var activities: [T3Activity]?
    var checkpoints: [T3Checkpoint]? = nil
    var settledOverride: String? = nil
    var settledAt: String? = nil
    var snoozedAt: String? = nil
    var snoozedUntil: String? = nil
}

/// The complete T3 read model returned by `/api/orchestration/snapshot`.
///
/// Unlike the lightweight shell projection, this includes archived threads
/// and their detail. SlopLink reads it on explicit snapshot/task-list requests
/// while keeping its regular poll on the smaller shell projection.
struct T3ReadModelSnapshot: Codable, Equatable, Sendable {
    var snapshotSequence: Int
    var projects: [T3ProjectShell]
    var threads: [T3ThreadDetail]
    var updatedAt: String?

    var shellSnapshot: T3ShellSnapshot {
        let visibleProjects = projects.filter { $0.deletedAt == nil }
        let visibleProjectIDs = Set(visibleProjects.map(\.id))
        return T3ShellSnapshot(
            snapshotSequence: snapshotSequence,
            projects: visibleProjects,
            threads: threads.compactMap { detail in
                guard detail.deletedAt == nil,
                    visibleProjectIDs.contains(detail.projectId)
                else {
                    return nil
                }
                return T3ThreadShell(
                    id: detail.id,
                    projectId: detail.projectId,
                    title: detail.title,
                    modelSelection: detail.modelSelection,
                    runtimeMode: detail.runtimeMode,
                    interactionMode: detail.interactionMode,
                    branch: detail.branch,
                    worktreePath: detail.worktreePath,
                    latestTurn: detail.latestTurn,
                    createdAt: detail.createdAt,
                    updatedAt: detail.updatedAt,
                    archivedAt: detail.archivedAt,
                    session: detail.session,
                    latestUserMessageAt: detail.messages?
                        .last(where: { $0.role == "user" })?
                        .createdAt,
                    hasPendingApprovals: !T3ModelAdapter.pendingApprovals(in: detail).isEmpty,
                    hasPendingUserInput: !T3ModelAdapter.pendingUserInputs(in: detail).isEmpty,
                    hasActionableProposedPlan:
                        T3ModelAdapter
                        .latestProposedPlan(in: detail)
                        .map { $0.implementedAt == nil } ?? false
                )
            },
            updatedAt: updatedAt
        )
    }

    var detailSnapshots: [String: T3ThreadDetailSnapshot] {
        Dictionary(
            uniqueKeysWithValues: threads.compactMap { detail in
                guard detail.deletedAt == nil else { return nil }
                return (
                    detail.id,
                    T3ThreadDetailSnapshot(
                        snapshotSequence: snapshotSequence,
                        thread: detail
                    )
                )
            })
    }
}

struct T3Message: Codable, Equatable, Sendable {
    var id: String
    var role: String
    var text: String
    var turnId: String?
    var streaming: Bool?
    var createdAt: String?
    var updatedAt: String?
}

struct T3ProposedPlan: Codable, Equatable, Sendable {
    var id: String
    var turnId: String?
    var planMarkdown: String
    var implementedAt: String?
    var createdAt: String?
    var updatedAt: String?
}

struct T3Activity: Codable, Equatable, Sendable {
    var id: String
    var tone: String?
    var kind: String
    var summary: String
    var payload: JSONValue?
    var turnId: String?
    var sequence: Int?
    var createdAt: String?
}

struct T3CheckpointFile: Codable, Equatable, Sendable {
    var path: String
    var kind: String
    var additions: Int
    var deletions: Int
}

struct T3Checkpoint: Codable, Equatable, Sendable {
    var turnId: String
    var checkpointTurnCount: Int
    var checkpointRef: String
    var status: String
    var files: [T3CheckpointFile]
    var assistantMessageId: String?
    var completedAt: String
}

enum T3ModelAdapter {
    private static let suppressedActivityKinds: Set<String> = [
        "tool.started",
        "task.started",
        "context-window.updated",
    ]

    static let capabilities = HostCapabilities(
        supportsTerminal: true,
        supportsFiles: true,
        supportsThreadSettlement: nil,
        supportsThreadSnooze: nil
    )

    static func snapshot(
        _ shell: T3ShellSnapshot,
        details: [String: T3ThreadDetailSnapshot],
        profileID: UUID,
        sequence: Int,
        terminals: [JSONValue] = []
    ) -> JSONValue {
        let approvals = details.values
            .flatMap { pendingApprovalObjects(in: $0.thread) }
            .sorted { string($0, "created_at") < string($1, "created_at") }
        let userInputs = details.values
            .flatMap { pendingUserInputs(in: $0.thread) }
            .sorted { $0.createdAt < $1.createdAt }
        return .object([
            "sequence": .number(Double(sequence)),
            "projects": projects(shell.projects, profileID: profileID),
            "threads": tasks(shell),
            "pending_approvals": .array(approvals),
            "user_input_requests": .array(userInputs.map(userInputObject)),
            "terminal_sessions": .array(terminals),
        ])
    }

    static func projects(_ projects: [T3ProjectShell], profileID: UUID) -> JSONValue {
        .array(
            projects.map { project in
                .object([
                    "id": .string(project.id),
                    "profile_id": .string(profileID.uuidString.lowercased()),
                    "name": .string(project.title),
                    "display_path": .string(project.workspaceRoot),
                    "writable": .bool(true),
                ])
            })
    }

    static func tasks(_ shell: T3ShellSnapshot, projectID: String? = nil) -> JSONValue {
        let projects = Dictionary(uniqueKeysWithValues: shell.projects.map { ($0.id, $0) })
        return .array(
            shell.threads.compactMap { thread in
                guard projectID == nil || thread.projectId == projectID else { return nil }
                return task(thread, project: projects[thread.projectId])
            })
    }

    static func task(
        _ thread: T3ThreadShell,
        project: T3ProjectShell?,
        preview: String = ""
    ) -> JSONValue {
        .object([
            "id": .string(thread.id),
            "project_id": .string(thread.projectId),
            "title": .string(thread.title),
            "status": .string(status(for: thread)),
            "created_at": .string(thread.createdAt ?? fallbackTimestamp),
            "updated_at": .string(thread.updatedAt ?? thread.createdAt ?? fallbackTimestamp),
            "current_turn_id": threadCurrentTurnID(thread).map(JSONValue.string) ?? .null,
            "last_message_preview": .string(preview),
            "unread": .bool(false),
            "pinned": .bool(false),
            "model": thread.modelSelection.map { .string($0.model) } ?? .null,
            "provider_instance_id": thread.modelSelection
                .map { .string($0.instanceId) } ?? .null,
            "provider_options": providerOptionsObject(thread.modelSelection?.options),
            "settled_override": thread.settledOverride.map(JSONValue.string) ?? .null,
            "settled_at": thread.settledAt.map(JSONValue.string) ?? .null,
            "snoozed_at": thread.snoozedAt.map(JSONValue.string) ?? .null,
            "snoozed_until": thread.snoozedUntil.map(JSONValue.string) ?? .null,
            "latest_user_message_at": thread.latestUserMessageAt.map(JSONValue.string) ?? .null,
            "latest_turn_requested_at": thread.latestTurn?.requestedAt.map(JSONValue.string) ?? .null,
            "latest_turn_started_at": thread.latestTurn?.startedAt.map(JSONValue.string) ?? .null,
            "latest_turn_completed_at": thread.latestTurn?.completedAt.map(JSONValue.string) ?? .null,
            "session_updated_at": thread.session?.updatedAt.map(JSONValue.string) ?? .null,
            "cwd": .string(thread.worktreePath ?? project?.workspaceRoot ?? ""),
            "git_branch": thread.branch.map(JSONValue.string) ?? .null,
            "is_worktree": .bool(thread.worktreePath != nil),
        ])
    }

    static func task(
        _ detail: T3ThreadDetail,
        project: T3ProjectShell?
    ) -> JSONValue {
        let shell = T3ThreadShell(
            id: detail.id,
            projectId: detail.projectId,
            title: detail.title,
            modelSelection: detail.modelSelection,
            runtimeMode: detail.runtimeMode,
            interactionMode: detail.interactionMode,
            branch: detail.branch,
            worktreePath: detail.worktreePath,
            latestTurn: detail.latestTurn,
            createdAt: detail.createdAt,
            updatedAt: detail.updatedAt,
            archivedAt: detail.archivedAt,
            session: detail.session,
            latestUserMessageAt: latestDatedUserMessage(in: detail.messages),
            hasPendingApprovals: !pendingApprovalObjects(in: detail).isEmpty,
            hasPendingUserInput: !pendingUserInputs(in: detail).isEmpty,
            hasActionableProposedPlan: latestProposedPlan(in: detail)
                .map { $0.implementedAt == nil } ?? false,
            settledOverride: detail.settledOverride,
            settledAt: detail.settledAt,
            snoozedAt: detail.snoozedAt,
            snoozedUntil: detail.snoozedUntil
        )
        let preview = detail.messages?.last(where: { !$0.text.isEmpty })?.text ?? ""
        return task(shell, project: project, preview: String(preview.prefix(240)))
    }

    private static func latestDatedUserMessage(in messages: [T3Message]?) -> String? {
        (messages ?? [])
            .filter { $0.role == "user" }
            .compactMap { message -> (timestamp: String, date: Date)? in
                guard let timestamp = message.createdAt,
                    let date = parseDate(timestamp)
                else {
                    return nil
                }
                return (timestamp, date)
            }
            .max { left, right in
                if left.date != right.date { return left.date < right.date }
                return left.timestamp < right.timestamp
            }?
            .timestamp
    }

    static func timeline(_ detail: T3ThreadDetail) -> JSONValue {
        var rows: [(date: Date, order: Int, activityOrder: Int?, value: JSONValue)] = []
        let missingDate = Date(timeIntervalSince1970: 0)
        let sessionIsActive =
            detail.session.map {
                $0.status == "starting" || $0.status == "running"
            } == true
        let latestTurnIsActive = detail.latestTurn?.state == "running"
        var activeTurnIDs = Set<String>()
        if sessionIsActive, let activeTurnID = detail.session?.activeTurnId {
            activeTurnIDs.insert(activeTurnID)
        }
        if latestTurnIsActive, let latestTurnID = detail.latestTurn?.turnId {
            activeTurnIDs.insert(latestTurnID)
        }

        let checkpointsByMessageID = Dictionary(
            (detail.checkpoints ?? []).compactMap { checkpoint in
                checkpoint.assistantMessageId.map { ($0, checkpoint) }
            },
            uniquingKeysWith: { _, newest in newest }
        )
        let checkpointsByTurnID = Dictionary(
            (detail.checkpoints ?? []).map { ($0.turnId, $0) },
            uniquingKeysWith: { _, newest in newest }
        )

        for message in detail.messages ?? [] {
            let kind: String =
                switch message.role {
                case "user": "user_message"
                case "assistant": "assistant_message"
                default: "notice"
                }
            var metadata: [String: JSONValue] = [:]
            if message.role == "assistant",
                let checkpoint = checkpointsByMessageID[message.id]
                    ?? message.turnId.flatMap({ checkpointsByTurnID[$0] }),
                !checkpoint.files.isEmpty
            {
                metadata["t3_checkpoint_status"] = .string(checkpoint.status)
                metadata["t3_checkpoint_turn_count"] = .number(
                    Double(checkpoint.checkpointTurnCount)
                )
                metadata["t3_checkpoint_files"] = .string(
                    encodedCheckpointFiles(checkpoint.files)
                )
            }
            rows.append(
                (
                    parseDate(message.createdAt) ?? missingDate,
                    0,
                    nil,
                    timelineObject(
                        id: message.id,
                        threadID: detail.id,
                        turnID: message.turnId,
                        kind: kind,
                        createdAt: message.createdAt,
                        content: message.text,
                        state: message.streaming == true ? "streaming" : "completed",
                        metadata: metadata
                    )
                ))
        }

        let actionablePlanID = actionableProposedPlan(in: detail)?.id
        for plan in detail.proposedPlans ?? [] {
            var metadata: [String: JSONValue] = [
                "actionable": .bool(plan.id == actionablePlanID)
            ]
            if let implementedAt = plan.implementedAt {
                metadata["implemented_at"] = .string(implementedAt)
            }
            rows.append(
                (
                    parseDate(plan.createdAt) ?? missingDate,
                    1,
                    nil,
                    timelineObject(
                        id: plan.id,
                        threadID: detail.id,
                        turnID: plan.turnId,
                        kind: "plan",
                        createdAt: plan.createdAt,
                        content: plan.planMarkdown,
                        state: "completed",
                        metadata: metadata
                    )
                ))
        }

        var lastActivitySortDate = Date.distantPast
        for (activityOrder, activity) in collapsedTimelineActivities(
            detail.activities ?? []
        ).enumerated() {
            let belongsToActiveTurn: Bool
            if let turnID = activity.turnId {
                belongsToActiveTurn = activeTurnIDs.contains(turnID)
            } else {
                belongsToActiveTurn = sessionIsActive || latestTurnIsActive
            }
            let mapped = mapActivity(
                activity,
                threadID: detail.id,
                belongsToActiveTurn: belongsToActiveTurn
            )
            let activityDate = parseDate(activity.createdAt) ?? missingDate
            lastActivitySortDate = max(lastActivitySortDate, activityDate)
            rows.append((lastActivitySortDate, 2, activityOrder, mapped))
        }

        rows.sort {
            if $0.date != $1.date { return $0.date < $1.date }
            if $0.order != $1.order { return $0.order < $1.order }
            if let left = $0.activityOrder, let right = $1.activityOrder,
                left != right
            {
                return left < right
            }
            return string($0.value, "id") < string($1.value, "id")
        }
        return .array(rows.map(\.value))
    }

    static func models(_ shell: T3ShellSnapshot, projectID: String) -> JSONValue {
        let project = shell.projects.first { $0.id == projectID }
        let selections =
            [project?.defaultModelSelection]
            + shell.threads.filter { $0.projectId == projectID }.map(\.modelSelection)
        var unique: [String: T3ModelSelection] = [:]
        for case let selection? in selections where !selection.model.isEmpty {
            let key = "\(selection.instanceId)\u{0}\(selection.model)"
            if unique[key] == nil {
                unique[key] = selection
            }
        }
        guard !unique.isEmpty else { return .array([]) }
        let defaultSelection = project?.defaultModelSelection
        let rows = unique.values.sorted {
            if $0.model != $1.model { return $0.model < $1.model }
            return $0.instanceId < $1.instanceId
        }.map { selection -> JSONValue in
            let selectedReasoning = optionString(selection.options, id: "reasoningEffort")
                .flatMap(ReasoningEffort.init(rawValue:))
            let defaultReasoning = selectedReasoning ?? .medium
            return .object([
                "model": .string(selection.model),
                "display_name": .string(selection.model),
                "description": .string("Available through T3 (\(selection.instanceId))"),
                "is_default": .bool(
                    selection.model == defaultSelection?.model
                        && selection.instanceId == defaultSelection?.instanceId
                ),
                "provider_instance_id": .string(selection.instanceId),
                "default_reasoning_effort": .string(defaultReasoning.rawValue),
                "supported_reasoning_efforts": .array(
                    selectedReasoning.map { [.string($0.rawValue)] } ?? []
                ),
                "default_service_tier": optionString(selection.options, id: "serviceTier")
                    .map(JSONValue.string) ?? .null,
                "service_tiers": .array([]),
            ])
        }
        return .array(rows)
    }

    /// Projects T3's live provider inventory into SlopLink's existing model
    /// boundary. Only instances T3 itself considers picker-ready contribute
    /// models. Full provider-specific capabilities remain available through
    /// `T3WorkspaceCommand.listHarnesses`; this bridge keeps older composer code
    /// useful while that richer native UI is layered on top.
    static func models(
        _ providers: [T3ServerProvider],
        defaultSelection: T3ModelSelection? = nil
    ) -> JSONValue {
        let readyProviders = providers.filter(\.isPickerReady)
        return .array(
            readyProviders.flatMap { provider -> [JSONValue] in
                let declaredDefault = provider.models.first(where: { $0.isDefault == true })
                let fallbackDefault =
                    provider.models.first(where: { !$0.isCustom })
                    ?? provider.models.first
                let defaultSlug = (declaredDefault ?? fallbackDefault)?.slug
                return provider.models.map { model in
                    let descriptors = model.capabilities?.optionDescriptors ?? []
                    // T3 provider options are intentionally open-ended. Only Codex's
                    // reasoningEffort belongs in SlopLink's Codex-specific slider;
                    // other drivers retain their exact effort/reasoning/thinking
                    // descriptors for the generic native controls below it.
                    let reasoning =
                        provider.driver == CodingHarnessDriver.codex.rawValue
                        ? reasoningDescriptor(in: descriptors)
                        : nil
                    let supportedReasoning =
                        reasoning?.options?
                        .compactMap { ReasoningEffort(rawValue: $0.id) } ?? []
                    let defaultReasoning =
                        reasoning?.defaultValue?.stringValue
                        .flatMap(ReasoningEffort.init(rawValue:))
                        ?? supportedReasoning.first
                        ?? .medium
                    let serviceTier = descriptors.first { $0.id == "serviceTier" }
                    let serviceTiers = serviceTier?.options?.map { choice in
                        JSONValue.object([
                            "id": .string(choice.id),
                            "name": .string(choice.label),
                            "description": .string(choice.description ?? ""),
                        ])
                    }
                    var description = "Available through \(provider.effectiveDisplayName)"
                    if let subProvider = model.subProvider, !subProvider.isEmpty {
                        description += " (\(subProvider))"
                    }
                    let isDefault: Bool
                    if let defaultSelection {
                        isDefault =
                            provider.instanceId == defaultSelection.instanceId
                            && model.slug == defaultSelection.model
                    } else {
                        isDefault =
                            provider.instanceId == readyProviders.first?.instanceId
                            && model.slug == defaultSlug
                    }
                    return .object([
                        "model": .string(model.slug),
                        "display_name": .string(model.name),
                        "description": .string(description),
                        "is_default": .bool(isDefault),
                        "provider_instance_id": .string(provider.instanceId),
                        "provider_driver": .string(provider.driver),
                        "provider_display_name": .string(provider.effectiveDisplayName),
                        "provider_accent_color": provider.accentColor
                            .map(JSONValue.string) ?? .null,
                        "option_descriptors": .array(
                            descriptors.compactMap {
                                try? JSONValue.encode($0)
                            }),
                        "default_reasoning_effort": .string(defaultReasoning.rawValue),
                        "supported_reasoning_efforts": .array(
                            supportedReasoning.map { .string($0.rawValue) }
                        ),
                        "default_service_tier": serviceTier?.defaultValue?.stringValue
                            .map(JSONValue.string) ?? .null,
                        "service_tiers": serviceTiers.map(JSONValue.array) ?? .null,
                    ])
                }
            })
    }

    static func modelSelection(
        provider: T3ServerProvider,
        model: T3ServerProviderModel
    ) -> T3ModelSelection {
        let selections = (model.capabilities?.optionDescriptors ?? []).compactMap {
            descriptor -> JSONValue? in
            guard let value = descriptor.defaultValue else { return nil }
            return .object([
                "id": .string(descriptor.id),
                "value": value,
            ])
        }
        return T3ModelSelection(
            instanceId: provider.instanceId,
            model: model.slug,
            options: .array(selections)
        )
    }

    static func gitContext(_ shell: T3ShellSnapshot, projectID: String) -> JSONValue {
        return .object([
            "current_branch": .null,
            "branches": .array([]),
            "supports_worktrees": .bool(false),
        ])
    }

    static func pendingApprovals(in detail: T3ThreadDetail) -> [ApprovalProjection] {
        var pending: [String: (projection: ApprovalProjection, source: T3Activity)] = [:]
        for activity in orderedActivities(detail.activities ?? []) {
            guard let requestID = payloadString(activity.payload, key: "requestId") else { continue }
            if activity.kind == "approval.resolved" {
                pending.removeValue(forKey: requestID)
            } else if activity.kind == "approval.requested" {
                let rawKind =
                    payloadString(activity.payload, key: "requestKind")
                    ?? payloadString(activity.payload, key: "requestType")
                    ?? "external"
                let projection = ApprovalProjection(
                    id: requestID,
                    threadID: detail.id,
                    kind: canonicalApprovalKind(rawKind),
                    title: activity.summary,
                    detail: payloadString(activity.payload, key: "detail") ?? "",
                    createdAt: activity.createdAt ?? fallbackTimestamp
                )
                pending[requestID] = (projection, activity)
            } else if activity.kind == "provider.approval.respond.failed",
                let detail = payloadString(activity.payload, key: "detail"),
                isStaleApprovalFailure(detail)
            {
                pending.removeValue(forKey: requestID)
            }
        }
        return pending.values
            .sorted { activityComesBefore($0.source, $1.source) }
            .map(\.projection)
    }

    static func pendingApprovalObjects(in detail: T3ThreadDetail) -> [JSONValue] {
        pendingApprovals(in: detail).map(\.workspaceObject)
    }

    static func pendingUserInputs(in detail: T3ThreadDetail) -> [UserInputRequest] {
        var pending: [String: (request: UserInputRequest, source: T3Activity)] = [:]
        for activity in orderedActivities(detail.activities ?? []) {
            guard let requestID = payloadString(activity.payload, key: "requestId") else {
                continue
            }
            if activity.kind == "user-input.resolved" {
                pending.removeValue(forKey: requestID)
                continue
            }
            if activity.kind == "provider.user-input.respond.failed",
                let detail = payloadString(activity.payload, key: "detail"),
                isStaleUserInputFailure(detail)
            {
                pending.removeValue(forKey: requestID)
                continue
            }
            guard activity.kind == "user-input.requested",
                let questions = userInputQuestions(activity.payload),
                !questions.isEmpty
            else { continue }
            let request = UserInputRequest(
                id: requestID,
                taskID: detail.id,
                createdAt: parseDate(activity.createdAt) ?? Date(),
                questions: questions
            )
            pending[requestID] = (request, activity)
        }
        return pending.values
            .sorted { activityComesBefore($0.source, $1.source) }
            .map(\.request)
    }

    static func modelSelectionObject(
        base: T3ModelSelection,
        requestedModel: String?,
        reasoningEffort: ReasoningEffort?,
        serviceTier: String?
    ) -> JSONValue {
        modelSelectionObject(
            base: base,
            requestedModel: requestedModel,
            reasoningEffort: reasoningEffort,
            serviceTier: serviceTier,
            providerOptions: [:]
        )
    }

    static func modelSelectionObject(
        base: T3ModelSelection,
        requestedModel: String?,
        reasoningEffort: ReasoningEffort?,
        serviceTier: String?,
        providerOptions: [String: JSONValue],
        includeLegacyCodexOptions: Bool = true
    ) -> JSONValue {
        var options: [JSONValue] = []
        let baseOptionIDs: [String]
        switch base.options {
        case .array(let values):
            baseOptionIDs = values.compactMap { $0["id"]?.stringValue }
        case .object(let values):
            baseOptionIDs = Array(values.keys)
        default:
            baseOptionIDs = []
        }
        let reasoningIDs = ["reasoningEffort", "effort", "reasoning"]
        let genericReasoningID = reasoningIDs.first { providerOptions[$0] != nil }
        let selectedReasoningID =
            genericReasoningID
            ?? reasoningIDs.first { baseOptionIDs.contains($0) }
            ?? "reasoningEffort"
        let appliesLegacyReasoning =
            includeLegacyCodexOptions
            && reasoningEffort != nil
            && genericReasoningID == nil
        let appliesLegacyServiceTier =
            includeLegacyCodexOptions
            && serviceTier != nil
            && providerOptions["serviceTier"] == nil
        var overriddenOptionIDs = Set(providerOptions.keys)
        if appliesLegacyReasoning { overriddenOptionIDs.insert(selectedReasoningID) }
        if appliesLegacyServiceTier { overriddenOptionIDs.insert("serviceTier") }
        switch base.options {
        case .array(let values):
            options = values.filter {
                let id = string($0, "id")
                return !overriddenOptionIDs.contains(id)
            }
        case .object(let values):
            options =
                values
                .filter { !overriddenOptionIDs.contains($0.key) }
                .sorted { $0.key < $1.key }
                .map { .object(["id": .string($0.key), "value": $0.value]) }
        case .none, .null, .bool, .number, .string:
            break
        }
        options.append(
            contentsOf: providerOptions.keys.sorted().compactMap { id in
                providerOptions[id].map { value in
                    .object(["id": .string(id), "value": value])
                }
            })
        if appliesLegacyReasoning, let reasoningEffort {
            options.append(
                .object([
                    "id": .string(selectedReasoningID),
                    "value": .string(reasoningEffort.rawValue),
                ]))
        }
        if appliesLegacyServiceTier, let serviceTier {
            options.append(
                .object([
                    "id": .string("serviceTier"),
                    "value": .string(serviceTier),
                ]))
        }
        return .object([
            "instanceId": .string(base.instanceId),
            "model": .string(requestedModel ?? base.model),
            "options": .array(options),
        ])
    }

    static func runtimeMode(
        sandboxMode: SandboxMode?,
        approvalPolicy: CodexApprovalPolicy?
    ) -> String {
        if approvalPolicy == .never || sandboxMode == .dangerFullAccess {
            return "full-access"
        }
        if sandboxMode == .readOnly {
            return "approval-required"
        }
        if approvalPolicy == .untrusted {
            return "auto"
        }
        if approvalPolicy == .onRequest || sandboxMode == .workspaceWrite {
            return "auto-accept-edits"
        }
        return "approval-required"
    }

    static func uploadAttachments(_ attachments: [T3Attachment]) throws -> JSONValue {
        let values = try attachments.map { attachment -> JSONValue in
            guard attachment.mimeType.lowercased().hasPrefix("image/") else {
                throw T3SessionError.protocolFailure(
                    String(localized: "T3 currently accepts image attachments only.")
                )
            }
            guard let data = decodeBase64URL(attachment.base64) else {
                throw T3SessionError.protocolFailure(
                    String(localized: "The attachment could not be decoded.")
                )
            }
            return .object([
                "type": .string("image"),
                "name": .string(attachment.name),
                "mimeType": .string(attachment.mimeType),
                "sizeBytes": .number(Double(data.count)),
                "dataUrl": .string(
                    "data:\(attachment.mimeType);base64,\(data.base64EncodedString())"
                ),
            ])
        }
        return .array(values)
    }

    private static func mapActivity(
        _ activity: T3Activity,
        threadID: String,
        belongsToActiveTurn: Bool
    ) -> JSONValue {
        let kind = timelineKind(for: activity)
        let detail =
            payloadString(activity.payload, key: "detail")
            ?? payloadString(activity.payload, key: "message")
        let content = [activity.summary, detail]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .reduce(into: [String]()) { values, value in
                if values.last != value { values.append(value) }
            }
            .joined(separator: "\n\n")
        let state: String
        if belongsToActiveTurn
            && (activity.kind.contains("started") || activity.kind.contains("updated"))
        {
            state = "running"
        } else if activity.tone == "error" || activity.kind.contains("failed") {
            state = "failed"
        } else {
            state = "completed"
        }
        var metadata: [String: JSONValue] = ["t3_kind": .string(activity.kind)]
        if let sequence = activity.sequence {
            metadata["t3_sequence"] = .number(Double(sequence))
        }
        if let itemType = payloadString(activity.payload, key: "itemType") {
            metadata["item_type"] = .string(itemType)
        }
        if let data = activity.payload?["data"],
            let encodedData = encodedJSONString(data)
        {
            metadata["data"] = .string(encodedData)
        }
        return timelineObject(
            id: activity.id,
            threadID: threadID,
            turnID: activity.turnId,
            kind: kind,
            createdAt: activity.createdAt,
            content: content.isEmpty ? activity.summary : content,
            state: state,
            metadata: metadata
        )
    }

    private static func timelineKind(for activity: T3Activity) -> String {
        if activity.tone == "error" || activity.kind.contains("failed") {
            return "error"
        }
        if activity.kind.contains("reasoning") {
            return "reasoning_summary"
        }
        guard activity.tone == "tool" || activity.kind.hasPrefix("tool.") else {
            return "notice"
        }
        return switch payloadString(activity.payload, key: "itemType") {
        case "command_execution": "command"
        // T3's tool activity is a work-log entry, not an authoritative diff.
        // Per-turn checkpoint files are attached to the assistant message.
        case "file_change": "dynamic_tool_call"
        case "mcp_tool_call": "mcp_tool_call"
        case "dynamic_tool_call": "dynamic_tool_call"
        case "collab_agent_tool_call": "collab_agent_tool_call"
        case "web_search": "web_search"
        case "image_view": "image_view"
        default: "tool_call"
        }
    }

    private static func encodedJSONString(_ value: JSONValue) -> String? {
        if case .null = value { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func orderedActivities(_ activities: [T3Activity]) -> [T3Activity] {
        activities.sorted(by: activityComesBefore)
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

        let leftDate = left.createdAt ?? ""
        let rightDate = right.createdAt ?? ""
        if leftDate != rightDate { return leftDate < rightDate }

        let leftRank = activityLifecycleRank(left.kind)
        let rightRank = activityLifecycleRank(right.kind)
        if leftRank != rightRank { return leftRank < rightRank }
        return left.id < right.id
    }

    private static func activityLifecycleRank(_ kind: String) -> Int {
        if kind.hasSuffix(".started") || kind == "tool.started" { return 0 }
        if kind.hasSuffix(".progress") || kind.hasSuffix(".updated") { return 1 }
        if kind.hasSuffix(".completed") || kind.hasSuffix(".resolved") { return 2 }
        return 1
    }

    private static func collapsedTimelineActivities(
        _ activities: [T3Activity]
    ) -> [T3Activity] {
        var collapsed: [T3Activity] = []
        for activity in orderedActivities(activities)
        where !shouldSuppressTimelineActivity(activity) {
            if let previous = collapsed.last,
                shouldCollapseToolLifecycle(previous, activity)
            {
                collapsed[collapsed.count - 1] = mergeToolLifecycle(previous, activity)
            } else {
                collapsed.append(activity)
            }
        }
        return collapsed
    }

    private static func shouldSuppressTimelineActivity(_ activity: T3Activity) -> Bool {
        if suppressedActivityKinds.contains(activity.kind)
            || activity.summary == "Checkpoint captured"
        {
            return true
        }
        guard activity.kind == "tool.updated" || activity.kind == "tool.completed" else {
            return false
        }
        return payloadString(activity.payload, key: "detail")?.hasPrefix("ExitPlanMode:") == true
    }

    private static func shouldCollapseToolLifecycle(
        _ previous: T3Activity,
        _ next: T3Activity
    ) -> Bool {
        guard previous.kind == "tool.updated",
            next.kind == "tool.updated" || next.kind == "tool.completed",
            let previousKey = toolLifecycleCollapseKey(previous),
            let nextKey = toolLifecycleCollapseKey(next)
        else {
            return false
        }
        return previousKey == nextKey
    }

    private static func toolLifecycleCollapseKey(_ activity: T3Activity) -> String? {
        guard activity.kind == "tool.updated" || activity.kind == "tool.completed" else {
            return nil
        }
        let itemType = payloadString(activity.payload, key: "itemType") ?? ""
        let label =
            (payloadString(activity.payload, key: "title")
            ?? activity.summary)
            .replacingOccurrences(
                of: #"(?i)\s+(?:complete|completed)\s*$"#,
                with: "",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitIdentity = ["itemId", "itemID", "toolCallId", "callId"]
            .lazy
            .compactMap { payloadString(activity.payload, key: $0) }
            .first
        if let explicitIdentity, !explicitIdentity.isEmpty {
            return [activity.turnId ?? "", itemType, explicitIdentity]
                .joined(separator: "\u{001F}")
        }
        guard !itemType.isEmpty || !label.isEmpty else { return nil }
        return [activity.turnId ?? "", itemType, label].joined(separator: "\u{001F}")
    }

    private static func mergeToolLifecycle(
        _ previous: T3Activity,
        _ next: T3Activity
    ) -> T3Activity {
        var merged = next
        // A tool's lifecycle is one visual row. Preserve the first event ID so
        // progress/completion updates do not remove and reinsert that row.
        merged.id = previous.id
        merged.tone = next.tone ?? previous.tone
        merged.turnId = next.turnId ?? previous.turnId
        merged.sequence = next.sequence ?? previous.sequence
        merged.createdAt = next.createdAt ?? previous.createdAt
        if case .object(let previousPayload)? = previous.payload,
            case .object(let nextPayload)? = next.payload
        {
            merged.payload = .object(
                previousPayload.merging(nextPayload) { _, nextValue in
                    nextValue
                })
        } else {
            merged.payload = next.payload ?? previous.payload
        }
        return merged
    }

    private static func timelineObject(
        id: String,
        threadID: String,
        turnID: String?,
        kind: String,
        createdAt: String?,
        content: String,
        state: String,
        metadata: [String: JSONValue]
    ) -> JSONValue {
        .object([
            "id": .string(id),
            "thread_id": .string(threadID),
            "turn_id": turnID.map(JSONValue.string) ?? .null,
            "kind": .string(kind),
            "created_at": .string(createdAt ?? fallbackTimestamp),
            "content": .string(content),
            "state": .string(state),
            "metadata": .object(metadata),
        ])
    }

    private static func encodedCheckpointFiles(_ files: [T3CheckpointFile]) -> String {
        let value = JSONValue.array(
            files.map { file in
                .object([
                    "path": .string(file.path),
                    "kind": .string(file.kind),
                    "additions": .number(Double(file.additions)),
                    "deletions": .number(Double(file.deletions)),
                ])
            })
        return encodedJSONString(value) ?? "[]"
    }

    static func status(
        for thread: T3ThreadShell,
        now: Date = Date()
    ) -> String {
        if thread.archivedAt != nil { return "archived" }
        if thread.hasPendingApprovals == true { return "waiting_for_approval" }
        if thread.hasPendingUserInput == true { return "awaiting_input" }
        if thread.session?.status == "error" || thread.latestTurn?.state == "error" {
            return "failed"
        }
        if thread.session?.status == "starting" || thread.session?.status == "running"
            || thread.latestTurn?.state == "running"
        {
            return "running"
        }
        if hasQueuedTurnStart(thread, now: now) { return "running" }
        if thread.hasActionableProposedPlan == true,
            thread.interactionMode == "plan",
            isLatestTurnSettled(thread.latestTurn, session: thread.session)
        {
            return "plan_ready"
        }
        if thread.latestTurn?.state == "completed" { return "completed" }
        return "idle"
    }

    static func latestProposedPlan(
        in detail: T3ThreadDetail
    ) -> T3ProposedPlan? {
        let sorted = (detail.proposedPlans ?? []).sorted { left, right in
            let leftDate = left.updatedAt ?? left.createdAt ?? ""
            let rightDate = right.updatedAt ?? right.createdAt ?? ""
            if leftDate != rightDate { return leftDate < rightDate }
            return left.id < right.id
        }
        if let latestTurnID = detail.latestTurn?.turnId,
            let matching = sorted.last(where: { $0.turnId == latestTurnID })
        {
            return matching
        }
        return sorted.last
    }

    static func isPlanFollowUpContext(
        _ detail: T3ThreadDetail
    ) -> Bool {
        detail.interactionMode == "plan"
            && isLatestTurnSettled(detail.latestTurn, session: detail.session)
            && pendingApprovals(in: detail).isEmpty
            && pendingUserInputs(in: detail).isEmpty
    }

    static func actionableProposedPlan(
        in detail: T3ThreadDetail
    ) -> T3ProposedPlan? {
        guard isPlanFollowUpContext(detail),
            let plan = latestProposedPlan(in: detail),
            plan.implementedAt == nil
        else {
            return nil
        }
        return plan
    }

    private static func isLatestTurnSettled(
        _ latestTurn: T3LatestTurn?,
        session: T3Session?
    ) -> Bool {
        guard latestTurn?.startedAt != nil,
            latestTurn?.completedAt != nil
        else {
            return false
        }
        return session?.status != "running"
    }

    static func hasQueuedTurnStart(
        _ thread: T3ThreadShell,
        now: Date = Date()
    ) -> Bool {
        guard let latestUserMessageAt = thread.latestUserMessageAt,
            thread.session?.status != "error",
            let messageDate = parseTimestamp(latestUserMessageAt),
            abs(now.timeIntervalSince(messageDate)) <= 120
        else {
            return false
        }
        guard let turn = thread.latestTurn else { return true }
        for candidate in [turn.requestedAt, turn.startedAt, turn.completedAt] {
            guard let candidate else { continue }
            guard let date = parseTimestamp(candidate), date < messageDate else {
                return false
            }
        }
        return true
    }

    private static func parseTimestamp(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: value)
    }

    private static func threadCurrentTurnID(_ thread: T3ThreadShell) -> String? {
        if thread.session?.status == "starting" || thread.session?.status == "running",
            let activeTurnID = thread.session?.activeTurnId
        {
            return activeTurnID
        }
        return thread.latestTurn?.state == "running" ? thread.latestTurn?.turnId : nil
    }

    private static func optionString(_ options: JSONValue?, id: String) -> String? {
        switch options {
        case .array(let values):
            return values.first(where: { string($0, "id") == id })?["value"]?.stringValue
        case .object(let values):
            return values[id]?.stringValue
        default:
            return nil
        }
    }

    private static func providerOptionsObject(_ options: JSONValue?) -> JSONValue {
        switch options {
        case .array(let selections):
            var result: [String: JSONValue] = [:]
            for selection in selections {
                guard let id = selection["id"]?.stringValue,
                    let value = selection["value"]
                else { continue }
                switch value {
                case .string, .bool:
                    result[id] = value
                case .number, .object, .array, .null:
                    continue
                }
            }
            return .object(result)
        case .object(let values):
            return .object(
                values.filter { _, value in
                    switch value {
                    case .string, .bool: true
                    case .number, .object, .array, .null: false
                    }
                })
        default:
            return .object([:])
        }
    }

    private static func reasoningDescriptor(
        in descriptors: [T3ServerProviderOptionDescriptor]
    ) -> T3ServerProviderOptionDescriptor? {
        let knownIDs = ["reasoningEffort", "effort", "reasoning"]
        return knownIDs.lazy.compactMap { id in
            descriptors.first { $0.id == id && $0.type == "select" }
        }.first
    }

    private static func canonicalApprovalKind(_ raw: String) -> String {
        let normalized = raw.lowercased()
        let compact = normalized.filter(\.isLetter)
        if compact.contains("fileread") || compact.contains("readfile") {
            return "file_read"
        }
        if compact.contains("filechange")
            || compact.contains("changefile")
            || compact.contains("filewrite")
            || compact.contains("writefile")
            || compact.contains("applypatch")
        {
            return "file_change"
        }
        if normalized.contains("file") { return "file_access" }
        if normalized.contains("command") { return "command" }
        return "external"
    }

    private static func isStaleApprovalFailure(_ detail: String) -> Bool {
        let normalized = detail.lowercased()
        return normalized.contains("stale pending approval request")
            || normalized.contains("unknown pending approval request")
            || normalized.contains("unknown pending permission request")
    }

    private static func isStaleUserInputFailure(_ detail: String) -> Bool {
        let normalized = detail.lowercased()
        return normalized.contains("stale pending user-input request")
            || normalized.contains("stale pending user input request")
            || normalized.contains("unknown pending user-input request")
            || normalized.contains("unknown pending user input request")
            || normalized.contains("unknown pending codex user input request")
    }

    private static func payloadString(_ payload: JSONValue?, key: String) -> String? {
        payload?[key]?.stringValue
    }

    private static func userInputQuestions(_ payload: JSONValue?) -> [UserInputQuestion]? {
        guard case .array(let values)? = payload?["questions"] else { return nil }
        let questions = values.compactMap { value -> UserInputQuestion? in
            guard let id = value["id"]?.stringValue,
                let header = value["header"]?.stringValue,
                let question = value["question"]?.stringValue,
                case .array(let optionValues)? = value["options"]
            else { return nil }
            let options = optionValues.compactMap { option -> UserInputOption? in
                guard let label = option["label"]?.stringValue,
                    let description = option["description"]?.stringValue
                else { return nil }
                return UserInputOption(label: label, description: description)
            }
            let multiSelect: Bool
            if case .bool(let value)? = value["multiSelect"] {
                multiSelect = value
            } else {
                multiSelect = false
            }
            return UserInputQuestion(
                id: id,
                header: header,
                question: question,
                options: options,
                multiSelect: multiSelect
            )
        }
        return questions.isEmpty ? nil : questions
    }

    private static func userInputObject(_ request: UserInputRequest) -> JSONValue {
        .object([
            "id": .string(request.id),
            "task_id": .string(request.taskID),
            "created_at": .string(ISO8601DateFormatter().string(from: request.createdAt)),
            "questions": .array(
                request.questions.map { question in
                    .object([
                        "id": .string(question.id),
                        "header": .string(question.header),
                        "question": .string(question.question),
                        "options": .array(
                            question.options.map { option in
                                .object([
                                    "label": .string(option.label),
                                    "description": .string(option.description),
                                ])
                            }),
                        "multi_select": .bool(question.multiSelect),
                    ])
                }),
        ])
    }

    private static func parseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    private static func string(_ value: JSONValue, _ key: String) -> String {
        value[key]?.stringValue ?? ""
    }

    private static func decodeBase64URL(_ value: String) -> Data? {
        var normalized =
            value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padding = normalized.count % 4
        if padding != 0 {
            normalized += String(repeating: "=", count: 4 - padding)
        }
        return Data(base64Encoded: normalized)
    }

    private static let fallbackTimestamp = "1970-01-01T00:00:00Z"
}

struct ApprovalProjection: Equatable, Sendable {
    var id: String
    var threadID: String
    var kind: String
    var title: String
    var detail: String
    var createdAt: String

    var workspaceObject: JSONValue {
        .object([
            "id": .string(id),
            "thread_id": .string(threadID),
            "kind": .string(kind),
            "title": .string(title),
            "detail": .string(detail),
            "command_preview": kind == "command" ? .string(detail) : .null,
            "cwd": .null,
            "created_at": .string(createdAt),
            "expires_at": .null,
            "risk": .null,
            "choices": .array([
                .string("approve_once"),
                .string("approve_session"),
                .string("deny"),
            ]),
        ])
    }
}

enum T3SettingsPatchError: Error, Equatable, Sendable {
    case settingsMustBeObject
    case patchMustBeObject
    case providerInstancesMustBeObject
    case providerInstanceMustBeObject(String)
    case environmentVariableMustBeObject(String)
    case semanticPatchMalformed
}

/// Prepares the stock `ServerSettingsPatch` while preserving opaque instance
/// fields returned by T3. `providerInstances` is still sent as one complete
/// replacement map, as required by the backend contract.
enum T3SettingsAdapter {
    static func prepareUpdatePatch(
        currentSettings: JSONValue,
        requestedPatch: JSONValue
    ) throws -> JSONValue {
        guard case .object(let settings) = currentSettings else {
            throw T3SettingsPatchError.settingsMustBeObject
        }
        guard case .object(var patch) = requestedPatch else {
            throw T3SettingsPatchError.patchMustBeObject
        }
        let isSemanticPatch = patch["provider_instance_id"] != nil
        if isSemanticPatch {
            patch = try semanticPatch(settings: settings, semantic: patch)
        }
        guard let requestedInstancesValue = patch["providerInstances"] else {
            return .object(patch)
        }
        guard case .object(let requestedInstances) = requestedInstancesValue else {
            throw T3SettingsPatchError.providerInstancesMustBeObject
        }

        let currentInstances: [String: JSONValue]
        switch settings["providerInstances"] {
        case .object(let instances): currentInstances = instances
        case .none, .null: currentInstances = [:]
        default: throw T3SettingsPatchError.providerInstancesMustBeObject
        }

        var replacement = currentInstances
        replacement.reserveCapacity(currentInstances.count + requestedInstances.count)
        var promotedDrivers = Set<String>()
        for (instanceID, requestedInstance) in requestedInstances {
            if requestedInstance == .null {
                replacement.removeValue(forKey: instanceID)
                continue
            }
            guard case .object(let requestedObject) = requestedInstance else {
                throw T3SettingsPatchError.providerInstanceMustBeObject(instanceID)
            }
            let currentObject: [String: JSONValue]
            if case .object(let value)? = currentInstances[instanceID] {
                currentObject = value
            } else {
                currentObject = [:]
            }
            var merged =
                isSemanticPatch
                ? requestedObject
                : deepMerge(existing: currentObject, incoming: requestedObject)
            if !isSemanticPatch, let requestedEnvironment = requestedObject["environment"] {
                if requestedEnvironment == .null {
                    merged.removeValue(forKey: "environment")
                } else {
                    merged["environment"] = try mergeEnvironment(
                        instanceID: instanceID,
                        current: currentObject["environment"],
                        requested: requestedEnvironment
                    )
                }
            }
            replacement[instanceID] = .object(merged)

            if currentInstances[instanceID] == nil,
                let driver = merged["driver"]?.stringValue,
                driver == instanceID,
                legacyProviderDefaults(driver: driver) != nil
            {
                promotedDrivers.insert(driver)
            }
        }
        patch["providerInstances"] = .object(replacement)

        if !promotedDrivers.isEmpty {
            var providersPatch: [String: JSONValue]
            switch patch["providers"] {
            case .object(let value): providersPatch = value
            default: providersPatch = [:]
            }
            for driver in promotedDrivers {
                if let defaults = legacyProviderDefaults(driver: driver) {
                    providersPatch[driver] = defaults
                }
            }
            patch["providers"] = .object(providersPatch)
        }
        return .object(patch)
    }

    private static func semanticPatch(
        settings: [String: JSONValue],
        semantic: [String: JSONValue]
    ) throws -> [String: JSONValue] {
        guard let instanceID = semantic["provider_instance_id"]?.stringValue,
            !instanceID.isEmpty,
            case .object(let changes)? = semantic["changes"]
        else {
            throw T3SettingsPatchError.semanticPatchMalformed
        }
        let currentInstances: [String: JSONValue]
        switch settings["providerInstances"] {
        case .object(let value): currentInstances = value
        case .none, .null: currentInstances = [:]
        default: throw T3SettingsPatchError.providerInstancesMustBeObject
        }

        let explicitInstance: [String: JSONValue]?
        if case .object(let value)? = currentInstances[instanceID] {
            explicitInstance = value
        } else {
            explicitInstance = nil
        }
        let driver =
            semantic["driver"]?.stringValue
            ?? explicitInstance?["driver"]?.stringValue
            ?? (legacyProviderDefaults(driver: instanceID) == nil ? nil : instanceID)
        guard let driver else { throw T3SettingsPatchError.semanticPatchMalformed }

        var base =
            explicitInstance
            ?? materializedLegacyInstance(
                driver: driver,
                settings: settings
            )
        base["driver"] = .string(driver)
        let fieldMap = [
            "enabled": "enabled",
            "display_name": "displayName",
            "accent_color": "accentColor",
            "configuration": "config",
        ]
        for (source, destination) in fieldMap {
            guard let value = changes[source] else { continue }
            if value == .null {
                base.removeValue(forKey: destination)
            } else if destination == "config",
                case .object(let next) = value,
                case .object(let previous)? = base[destination]
            {
                base[destination] = .object(deepMerge(existing: previous, incoming: next))
            } else {
                base[destination] = value
            }
        }
        if let environment = changes["environment"] {
            if environment == .null {
                base.removeValue(forKey: "environment")
            } else {
                base["environment"] = try mergeEnvironment(
                    instanceID: instanceID,
                    current: base["environment"],
                    requested: normalizeEnvironmentKeys(environment)
                )
            }
        }

        var replacement = currentInstances
        replacement[instanceID] = .object(base)
        return ["providerInstances": .object(replacement)]
    }

    private static func materializedLegacyInstance(
        driver: String,
        settings: [String: JSONValue]
    ) -> [String: JSONValue] {
        let legacy: JSONValue
        if case .object(let providers)? = settings["providers"],
            let configured = providers[driver]
        {
            legacy = configured
        } else {
            legacy = legacyProviderDefaults(driver: driver) ?? .object([:])
        }
        let enabled =
            legacy["enabled"] ?? legacyProviderDefaults(driver: driver)?["enabled"]
            ?? .bool(true)
        return [
            "driver": .string(driver),
            "enabled": enabled,
            "config": legacy,
        ]
    }

    private static func normalizeEnvironmentKeys(_ environment: JSONValue) -> JSONValue {
        guard case .array(let values) = environment else { return environment }
        return .array(
            values.map { value in
                guard case .object(var variable) = value else { return value }
                if let redacted = variable.removeValue(forKey: "value_redacted") {
                    variable["valueRedacted"] = redacted
                }
                return .object(variable)
            })
    }

    private static func mergeEnvironment(
        instanceID: String,
        current: JSONValue?,
        requested: JSONValue
    ) throws -> JSONValue {
        guard case .array(let requestedVariables) = requested else {
            return requested
        }
        var currentVariables: [String: [String: JSONValue]] = [:]
        if case .array(let values)? = current {
            for value in values {
                guard case .object(let variable) = value,
                    let name = variable["name"]?.stringValue
                else { continue }
                currentVariables[name] = variable
            }
        }
        return .array(
            try requestedVariables.map { value in
                guard case .object(let variable) = value,
                    let name = variable["name"]?.stringValue
                else {
                    throw T3SettingsPatchError.environmentVariableMustBeObject(instanceID)
                }
                return .object(
                    deepMerge(
                        existing: currentVariables[name] ?? [:],
                        incoming: variable
                    ))
            })
    }

    /// Missing incoming keys retain forward-compatible fields. Explicit null
    /// removes an optional key, which gives native forms a lossless clear path.
    private static func deepMerge(
        existing: [String: JSONValue],
        incoming: [String: JSONValue]
    ) -> [String: JSONValue] {
        var result = existing
        for (key, value) in incoming {
            if value == .null {
                result.removeValue(forKey: key)
            } else if case .object(let next) = value,
                case .object(let previous)? = result[key]
            {
                result[key] = .object(deepMerge(existing: previous, incoming: next))
            } else {
                result[key] = value
            }
        }
        return result
    }

    private static func legacyProviderDefaults(driver: String) -> JSONValue? {
        switch driver {
        case "codex":
            .object([
                "enabled": .bool(true),
                "binaryPath": .string("codex"),
                "homePath": .string(""),
                "shadowHomePath": .string(""),
                "launchArgs": .string(""),
                "customModels": .array([]),
            ])
        case "claudeAgent":
            .object([
                "enabled": .bool(true),
                "binaryPath": .string("claude"),
                "homePath": .string(""),
                "customModels": .array([]),
                "launchArgs": .string(""),
            ])
        case "cursor":
            .object([
                "enabled": .bool(false),
                "binaryPath": .string("cursor-agent"),
                "apiEndpoint": .string(""),
                "customModels": .array([]),
            ])
        case "grok":
            .object([
                "enabled": .bool(true),
                "binaryPath": .string("grok"),
                "customModels": .array([]),
            ])
        case "opencode":
            .object([
                "enabled": .bool(true),
                "binaryPath": .string("opencode"),
                "serverUrl": .string(""),
                "serverPassword": .string(""),
                "customModels": .array([]),
            ])
        default:
            nil
        }
    }
}
