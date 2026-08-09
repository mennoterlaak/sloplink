import Foundation

struct T3WorkspaceError: Codable, LocalizedError, Equatable, Sendable {
    var code: String
    var message: String
    var retryable: Bool
    var details: JSONValue?
    var traceID: UUID?

    var errorDescription: String? { message }
}

enum T3PlanAction: Sendable, Equatable {
    case refine(planID: String)
    case implement(planID: String)

    var planID: String {
        switch self {
        case .refine(let planID), .implement(let planID):
            planID
        }
    }

    var interactionMode: String {
        switch self {
        case .refine:
            "plan"
        case .implement:
            "default"
        }
    }

    var includesSourceProposedPlan: Bool {
        if case .implement = self {
            return true
        }
        return false
    }
}

enum T3WorkspaceCommand: Sendable, Equatable {
    case snapshot
    case listProjects
    case listGitBranches(projectID: String)
    case listModels(projectID: String)
    case listHarnesses
    case getHarnessSettings
    case updateHarnessSettings(patch: JSONValue)
    case refreshHarnesses(providerInstanceID: String?)
    case listTasks(projectID: String)
    case loadTask(taskID: String)
    case listTimeline(taskID: String)
    case loadTaskDiff(taskID: String)
    case loadTurnDiff(taskID: String, checkpointTurnCount: Int)
    case createTask(
        projectID: String,
        prompt: String,
        model: String?,
        reasoningEffort: ReasoningEffort?,
        serviceTier: String?,
        sandboxMode: SandboxMode?,
        approvalPolicy: CodexApprovalPolicy?,
        baseBranch: String?,
        createWorktree: Bool,
        attachments: [T3Attachment],
        providerInstanceID: String? = nil,
        providerOptions: [String: CodingHarnessOptionValue] = [:]
    )
    case sendMessage(
        taskID: String,
        text: String,
        model: String?,
        reasoningEffort: ReasoningEffort?,
        serviceTier: String?,
        sandboxMode: SandboxMode?,
        approvalPolicy: CodexApprovalPolicy?,
        attachments: [T3Attachment],
        planAction: T3PlanAction? = nil,
        providerOptions: [String: CodingHarnessOptionValue] = [:]
    )
    case interruptTask(taskID: String, turnID: String?)
    case archiveTask(taskID: String, archived: Bool)
    case setTaskSettled(taskID: String, settled: Bool)
    case resolveApproval(id: String, decision: ApprovalDecision)
    case resolveUserInput(
        taskID: String,
        requestID: String,
        answers: [String: UserInputAnswer]
    )
    case listFiles(projectID: String, path: String)
    case readFile(projectID: String, path: String, maxBytes: Int)
    case writeFile(projectID: String, path: String, text: String, expectedHash: String)
    case openTerminal(projectID: String, taskID: String?, workingDirectory: String)
    case terminalInput(sessionID: String, text: String)
    case resizeTerminal(sessionID: String, rows: Int, columns: Int)
    case closeTerminal(sessionID: String)
}

extension UserInputAnswer {
    var jsonValue: JSONValue {
        switch self {
        case .text(let text):
            .string(text)
        case .selections(let labels):
            .array(labels.map(JSONValue.string))
        }
    }
}

extension CodingHarnessOptionValue {
    var jsonValue: JSONValue {
        switch self {
        case .string(let value):
            .string(value)
        case .boolean(let value):
            .bool(value)
        }
    }
}

struct T3Attachment: Codable, Equatable, Sendable {
    var name: String
    var mimeType: String
    var base64: String
}

enum T3WorkspaceEvent: Sendable, Equatable {
    case connectionReady(T3ConnectionInfo)
    case snapshotRequired
    case projects([CodexProject])
    case tasks([CodexTask])
    case timelineSnapshot(taskID: String, items: [TimelineItem])
    case timelineUpsert(TimelineItem)
    case taskUpsert(CodexTask)
    case taskPatch(id: String, title: String?, status: CodexTaskStatus?, currentTurnID: String?)
    case threadTokenUsage(ThreadTokenUsage)
    case approvalUpsert(ApprovalRequest)
    case approvalRemoved(id: String)
    case userInputUpsert(UserInputRequest)
    case userInputRemoved(id: String)
    case files(projectID: String, path: String, files: [RemoteFile])
    case fileChanged(projectID: String?, file: RemoteFile)
    case terminalOpened(TerminalSession)
    case terminalChunk(TerminalChunk)
    case terminalClosed(id: String, exitCode: Int?)
    case notice(String)
    case malformed(method: String)
    case unknown(method: String, payload: JSONValue?)
}

struct T3ConnectionInfo: Sendable, Equatable {
    var capabilities: HostCapabilities
}

struct SequencedT3WorkspaceEvent: Sendable, Equatable {
    var sequence: Int?
    var event: T3WorkspaceEvent
    var replayed: Bool = false
}

enum T3WorkspaceAdapter {
    static func decodeProjects(_ value: JSONValue, localProfileID: UUID) throws -> [CodexProject] {
        try value.decode([WireProject].self).map { $0.domain(localProfileID: localProfileID) }
    }

    static func decodeProject(_ value: JSONValue, localProfileID: UUID) throws -> CodexProject {
        try value.decode(WireProject.self).domain(localProfileID: localProfileID)
    }

    static func decodeProjectGitContext(_ value: JSONValue, projectID: String) throws -> ProjectGitContext {
        let context = try value.decode(WireProjectGitContext.self)
        return ProjectGitContext(
            projectID: projectID,
            currentBranch: context.currentBranch,
            branches: context.branches,
            supportsWorktrees: context.supportsWorktrees
        )
    }

    static func decodeTasks(_ value: JSONValue) throws -> [CodexTask] {
        try value.decode([WireThread].self).map(\.domain)
    }

    static func decodeModelOptions(_ value: JSONValue) throws -> [CodexModelOption] {
        try value.decode([CodexModelOption].self)
    }

    /// Accept both the stock `server.getConfig` response and a provider array
    /// so tests and cached projections can share the same decoder.
    static func decodeCodingHarnesses(_ value: JSONValue) throws -> [CodingHarness] {
        let providersValue = value["providers"] ?? value
        let providers = try providersValue.decode([WireCodingHarness].self)
        let settingsValue = value["settings"]
        let settings = try settingsValue.map(decodeCodingHarnessSettings)

        return try providers.map { provider in
            let explicitConfiguration = settings?.providerInstances[provider.instanceId]
            let effectiveConfiguration =
                try explicitConfiguration
                ?? fallbackHarnessConfiguration(settingsValue, provider: provider)
            return provider.domain(
                configuration: effectiveConfiguration,
                isExplicitlyConfigured: explicitConfiguration != nil
            )
        }
    }

    /// Decode the provider-instance portion while retaining the complete raw
    /// settings object for a lossless whole-map update.
    static func decodeCodingHarnessSettings(_ value: JSONValue) throws -> CodingHarnessSettings {
        let settingsValue = value["settings"] ?? value
        guard case .object(let settingsObject) = settingsValue else {
            throw DecodingError.typeMismatch(
                [String: JSONValue].self,
                .init(codingPath: [], debugDescription: "Harness settings must be an object")
            )
        }

        let providerInstancesValue =
            settingsObject["providerInstances"]
            ?? settingsObject["provider_instances"]
            ?? .object([:])
        let rawInstances: [String: JSONValue]
        switch providerInstancesValue {
        case .object(let instances):
            rawInstances = instances
        case .null:
            rawInstances = [:]
        default:
            throw DecodingError.typeMismatch(
                [String: JSONValue].self,
                .init(
                    codingPath: [],
                    debugDescription: "providerInstances must be an object"
                )
            )
        }

        var providerInstances: [String: CodingHarnessConfiguration] = [:]
        providerInstances.reserveCapacity(rawInstances.count)
        for (instanceID, rawConfiguration) in rawInstances {
            let configuration = try rawConfiguration.decode(WireCodingHarnessConfiguration.self)
            providerInstances[instanceID] = configuration.domain(instanceID: instanceID)
        }
        return CodingHarnessSettings(
            rawValue: settingsValue,
            providerInstances: providerInstances
        )
    }

    /// Mirrors T3's provider-instance hydration for built-in default
    /// instances. The fallback provider object remains the driver-owned config
    /// blob; envelope-like identity/environment fields are projected when a
    /// compatible host includes them, without merging them over an explicit
    /// providerInstances entry.
    private static func fallbackHarnessConfiguration(
        _ settingsValue: JSONValue?,
        provider: WireCodingHarness
    ) throws -> CodingHarnessConfiguration? {
        guard provider.instanceId == provider.driver.rawValue,
            isBuiltInHarnessDriver(provider.driver),
            let legacyValue = settingsValue?["providers"]?[provider.driver.rawValue],
            case .object(let workspaceObject) = legacyValue
        else { return nil }

        let environment: [CodingHarnessEnvironmentVariable]?
        if let environmentValue = workspaceObject["environment"], environmentValue != .null {
            environment = try environmentValue.decode([CodingHarnessEnvironmentVariable].self)
        } else {
            environment = nil
        }
        let enabled: Bool?
        if case .bool(let value)? = workspaceObject["enabled"] {
            enabled = value
        } else {
            enabled = nil
        }
        return CodingHarnessConfiguration(
            instanceID: provider.instanceId,
            driver: provider.driver,
            displayName: workspaceObject["displayName"]?.stringValue
                ?? workspaceObject["display_name"]?.stringValue,
            accentColor: workspaceObject["accentColor"]?.stringValue
                ?? workspaceObject["accent_color"]?.stringValue,
            environment: environment,
            enabled: enabled,
            rawConfiguration: legacyValue
        )
    }

    private static func isBuiltInHarnessDriver(_ driver: CodingHarnessDriver) -> Bool {
        switch driver {
        case .codex, .claudeAgent, .cursor, .grok, .openCode:
            true
        default:
            false
        }
    }

    static func decodeTask(_ value: JSONValue) throws -> CodexTask {
        try value.decode(WireThread.self).domain
    }

    static func decodeTimeline(_ value: JSONValue, sequence: Int) throws -> TimelineItem {
        try value.decode(WireTimelineItem.self).domain(sequence: sequence)
    }

    static func decodeTimeline(_ value: JSONValue) throws -> [TimelineItem] {
        try value.decode([WireTimelineItem].self).enumerated().map { offset, item in
            item.domain(sequence: offset + 1)
        }
    }

    static func decodeTurnState(_ value: JSONValue) throws -> T3TurnState {
        try value.decode(T3TurnState.self)
    }

    static func decodeApproval(_ value: JSONValue) throws -> ApprovalRequest {
        try value.decode(WireApproval.self).domain
    }

    static func decodeTerminal(_ value: JSONValue) throws -> TerminalSession {
        try value.decode(WireTerminal.self).domain
    }

    static func decodeFiles(_ value: JSONValue) throws -> [RemoteFile] {
        try value.decode([WireFile].self).map(\.domain)
    }

    static func decodeFile(_ value: JSONValue) throws -> RemoteFile {
        try value.decode(WireFile.self).domain
    }

    static func decodeFileContent(_ value: JSONValue) throws -> RemoteFileContent {
        try value.decode(WireFileDocument.self).domain
    }

    static func decodeSnapshot(_ value: JSONValue, localProfileID: UUID) throws -> T3WorkspaceSnapshot {
        let snapshot = try value.decode(WireSnapshot.self)
        return T3WorkspaceSnapshot(
            sequence: snapshot.sequence,
            projects: snapshot.projects.map { $0.domain(localProfileID: localProfileID) },
            tasks: snapshot.threads.map(\.domain),
            approvals: snapshot.pendingApprovals.map(\.domain),
            userInputRequests: snapshot.userInputRequests ?? [],
            terminals: snapshot.terminalSessions.map(\.domain)
        )
    }
}

struct T3WorkspaceSnapshot: Sendable, Equatable {
    var sequence: Int
    var projects: [CodexProject]
    var tasks: [CodexTask]
    var approvals: [ApprovalRequest]
    var userInputRequests: [UserInputRequest]
    var terminals: [TerminalSession]
}

struct T3TurnState: Codable, Sendable, Equatable {
    var threadID: String
    var turnID: String?
    var status: String
}

private struct WireCodingHarness: Codable, Sendable {
    var instanceId: String
    var driver: CodingHarnessDriver
    var displayName: String?
    var accentColor: String?
    var badgeLabel: String?
    var continuation: WireCodingHarnessContinuation?
    var showInteractionModeToggle: Bool?
    var requiresNewThreadForModelChange: Bool?
    var enabled: Bool?
    var installed: Bool?
    var version: String?
    var status: CodingHarnessStatus?
    var auth: CodingHarnessAuthentication?
    var checkedAt: Date?
    var message: String?
    var availability: CodingHarnessAvailability?
    var unavailableReason: String?
    var models: [CodingHarnessModel]?

    func domain(
        configuration: CodingHarnessConfiguration?,
        isExplicitlyConfigured: Bool
    ) -> CodingHarness {
        CodingHarness(
            instanceID: instanceId,
            driver: driver,
            configuredDisplayName: configuration?.displayName ?? displayName,
            accentColor: configuration?.accentColor ?? accentColor,
            badgeLabel: badgeLabel,
            continuationGroupKey: continuation?.groupKey,
            showInteractionModeToggle: showInteractionModeToggle ?? false,
            requiresNewThreadForModelChange: requiresNewThreadForModelChange ?? false,
            enabled: configuration?.enabled ?? enabled ?? false,
            installed: installed ?? false,
            version: version,
            status: status ?? .disabled,
            authentication: auth ?? CodingHarnessAuthentication(status: .unknown),
            checkedAt: checkedAt,
            message: message,
            availability: availability ?? .available,
            unavailableReason: unavailableReason,
            models: models ?? [],
            configuration: Self.displayConfiguration(configuration?.rawConfiguration),
            environment: configuration?.environment ?? [],
            isExplicitlyConfigured: isExplicitlyConfigured
        )
    }

    private static func displayConfiguration(_ value: JSONValue?) -> [String: String] {
        guard case .object(let configuration) = value else { return [:] }
        return configuration.reduce(into: [:]) { result, entry in
            switch entry.value {
            case .string(let value):
                result[entry.key] = value
            case .bool(let value):
                result[entry.key] = value ? "true" : "false"
            case .number(let value):
                if let integer = Int(exactly: value) {
                    result[entry.key] = String(integer)
                } else {
                    result[entry.key] = String(value)
                }
            case .object, .array, .null:
                break
            }
        }
    }
}

private struct WireCodingHarnessContinuation: Codable, Sendable {
    var groupKey: String
}

private struct WireCodingHarnessConfiguration: Codable, Sendable {
    var driver: CodingHarnessDriver
    var displayName: String?
    var accentColor: String?
    var environment: [CodingHarnessEnvironmentVariable]?
    var enabled: Bool?
    var config: JSONValue?

    func domain(instanceID: String) -> CodingHarnessConfiguration {
        CodingHarnessConfiguration(
            instanceID: instanceID,
            driver: driver,
            displayName: displayName,
            accentColor: accentColor,
            environment: environment,
            enabled: enabled,
            rawConfiguration: config
        )
    }
}

private struct WireProject: Codable, Sendable {
    var id: String
    var profileID: String
    var name: String
    var displayPath: String
    var writable: Bool

    func domain(localProfileID: UUID) -> CodexProject {
        CodexProject(
            id: id, profileID: localProfileID, name: name, rootPath: displayPath, taskCount: 0, isFavorite: false)
    }
}

private struct WireProjectGitContext: Codable, Sendable {
    var currentBranch: String?
    var branches: [String]
    var supportsWorktrees: Bool
}

private struct WireThread: Codable, Sendable {
    var id: String
    var projectID: String
    var title: String
    var status: String
    var createdAt: Date
    var updatedAt: Date
    var currentTurnID: String?
    var lastMessagePreview: String?
    var unread: Bool?
    var pinned: Bool?
    var parentThreadID: String?
    var forkedFromID: String?
    var agentNickname: String?
    var agentRole: String?
    var sourceKind: String?
    var model: String?
    var cwd: String?
    var gitBranch: String?
    var isWorktree: Bool?
    var providerInstanceID: String?
    var providerOptions: [String: CodingHarnessOptionValue]?
    var settledOverride: String?
    var settledAt: Date?
    var snoozedAt: Date?
    var snoozedUntil: Date?
    var latestUserMessageAt: Date?
    var latestTurnRequestedAt: Date?
    var latestTurnStartedAt: Date?
    var latestTurnCompletedAt: Date?
    var sessionUpdatedAt: Date?

    var domain: CodexTask {
        let mappedStatus: CodexTaskStatus =
            switch status {
            case "running", "in_progress": .running
            case "waiting_for_approval": .waitingForApproval
            case "awaiting_input", "waiting_for_input": .awaitingInput
            case "plan_ready": .planReady
            case "failed": .failed
            case "completed": .completed
            case "archived": .archived
            default: .idle
            }
        return CodexTask(
            id: id,
            projectID: projectID,
            title: title,
            preview: lastMessagePreview ?? "",
            status: mappedStatus,
            updatedAt: updatedAt,
            createdAt: createdAt,
            model: model ?? "",
            workingDirectory: cwd ?? "",
            unreadCount: unread == true ? 1 : 0,
            isPinned: pinned ?? false,
            currentTurnID: currentTurnID,
            parentTaskID: parentThreadID,
            forkedFromTaskID: forkedFromID,
            agentNickname: agentNickname,
            agentRole: agentRole,
            sourceKind: sourceKind,
            gitBranch: gitBranch,
            isWorktree: isWorktree ?? false,
            providerInstanceID: providerInstanceID,
            providerOptions: providerOptions ?? [:],
            settledOverride: settledOverride,
            settledAt: settledAt,
            snoozedAt: snoozedAt,
            snoozedUntil: snoozedUntil,
            latestUserMessageAt: latestUserMessageAt,
            latestTurnRequestedAt: latestTurnRequestedAt,
            latestTurnStartedAt: latestTurnStartedAt,
            latestTurnCompletedAt: latestTurnCompletedAt,
            sessionUpdatedAt: sessionUpdatedAt
        )
    }
}

private struct WireTimelineItem: Codable, Sendable {
    var id: String
    var threadID: String
    var turnID: String?
    var kind: String
    var createdAt: Date
    var content: String
    var state: String?
    var metadata: [String: JSONValue]?

    func domain(sequence: Int) -> TimelineItem {
        let mappedKind: TimelineKind =
            switch kind {
            case "user_message": .userMessage
            case "assistant_message": .assistantMessage
            case "reasoning_summary": .reasoning
            case "command", "tool_call": .command
            case "patch": .fileChange
            case "mcp_tool_call": .mcpToolCall
            case "dynamic_tool_call": .dynamicToolCall
            case "collab_agent_tool_call": .collaboration
            case "web_search": .webSearch
            case "image_view": .imageView
            case "plan": .plan
            case "error": .error
            default: .notice
            }
        let mappedState: TimelineState =
            switch state {
            case "pending": .pending
            case "streaming", "running", "in_progress", "inProgress": .streaming
            case "failed": .failed
            case "cancelled", "canceled", "declined": .cancelled
            case "complete", "completed", "succeeded": .succeeded
            default: .succeeded
            }
        return TimelineItem(
            id: id,
            taskID: threadID,
            turnID: turnID,
            sequence: sequence,
            kind: mappedKind,
            body: content,
            createdAt: createdAt,
            state: mappedState,
            metadata: (metadata ?? [:]).compactMapValues { value in
                switch value {
                case .string(let value): value
                case .number(let value):
                    value.rounded() == value ? String(Int64(value)) : String(value)
                case .bool(let value): String(value)
                case .object, .array, .null: nil
                }
            }
        )
    }
}

private struct WireApproval: Codable, Sendable {
    var id: String
    var threadID: String
    var kind: String
    var title: String
    var detail: String?
    var commandPreview: String?
    var cwd: String?
    var createdAt: Date
    var expiresAt: Date?
    var risk: String?
    var choices: [String]?

    var domain: ApprovalRequest {
        let mappedKind: ApprovalKind =
            switch kind {
            case "file_read": .fileRead
            case "file_access": .fileAccess
            case "file_change", "file": .fileChange
            case "network": .networkAccess
            case "secret": .secretAccess
            case "command": .command
            default: .externalAction
            }
        let decisions = choices.map { choices in
            choices.reduce(into: [ApprovalDecision]()) { result, choice in
                guard let decision = ApprovalDecision(wireValue: choice),
                    !result.contains(decision)
                else { return }
                result.append(decision)
            }
        }
        return ApprovalRequest(
            id: id,
            taskID: threadID,
            kind: mappedKind,
            title: title,
            detail: detail ?? "",
            command: commandPreview,
            workingDirectory: cwd,
            createdAt: createdAt,
            expiresAt: expiresAt,
            risk: risk.flatMap(ApprovalRisk.init(rawValue:)),
            allowedDecisions: decisions
        )
    }
}

private struct WireTerminal: Codable, Sendable {
    var id: String
    var projectID: String
    var threadID: String?
    var title: String
    var cwd: String
    var rows: Int
    var columns: Int
    var state: String

    var domain: TerminalSession {
        TerminalSession(
            id: id,
            projectID: projectID,
            taskID: threadID,
            title: title,
            workingDirectory: cwd,
            shell: "Remote shell",
            rows: rows,
            columns: columns,
            isRunning: state == "open" || state == "opening"
        )
    }
}

private struct WireFile: Codable, Sendable {
    var path: String
    var kind: String
    var byteSize: Int64?
    var modifiedAt: Date?
    var sha256: String?

    var domain: RemoteFile {
        let name = URL(fileURLWithPath: path).lastPathComponent
        let mapped: RemoteFileKind =
            switch kind {
            case "directory": .directory
            case "symlink": .symbolicLink
            default: .file
            }
        return RemoteFile(
            path: path, name: name, kind: mapped, byteCount: byteSize, modifiedAt: modifiedAt, contentHash: sha256)
    }
}

private struct WireFileDocument: Codable, Sendable {
    var path: String
    var content: String
    var sha256: String
    var byteSize: Int64
    var truncated: Bool?

    var domain: RemoteFileContent {
        RemoteFileContent(
            path: path,
            text: content,
            contentHash: sha256,
            byteCount: byteSize,
            isTruncated: truncated ?? false
        )
    }
}

private struct WireSnapshot: Codable, Sendable {
    var sequence: Int
    var projects: [WireProject]
    var threads: [WireThread]
    var pendingApprovals: [WireApproval]
    var userInputRequests: [UserInputRequest]?
    var terminalSessions: [WireTerminal]
}

extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func hexEncodedString() -> String {
        map { String(format: "%02x", $0) }.joined()
    }
}
