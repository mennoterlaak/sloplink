import CryptoKit
import Foundation

typealias T3HTTPTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

private struct T3DispatchResult: Codable, Sendable {
    var sequence: Int
}

private struct T3HTTPFailure: LocalizedError, Sendable {
    var statusCode: Int
    var message: String

    var errorDescription: String? { message }
}

private struct T3PendingRuntimeMode: Equatable, Sendable {
    var value: String
    var dispatchSequence: Int
}

private struct T3PendingInteractionMode: Equatable, Sendable {
    var value: String
    var dispatchSequence: Int
}

private struct T3InFlightThreadLoad: Sendable {
    var token: UUID
    var task: Task<T3ThreadDetailSnapshot, any Error>
}

private struct T3ThreadSubscription: Sendable {
    var threadID: String
    var requestID: Int?
    var attachmentID: UUID
}

private struct T3TerminalBinding: Sendable {
    var threadID: String
    var projectID: String
    var workingDirectory: String
    var worktreePath: String?
    var title: String
    var isRunning: Bool
    var subscriptionID: Int?
    var attachmentID: UUID?
    var nextChunkSequence: Int
    var history: String
}

private struct T3ConnectionDescriptor: Decodable, Sendable {
    var environmentID: String
    var capabilities: Capabilities?

    struct Capabilities: Decodable, Sendable {
        var threadSettlement: Bool?
        var threadSnooze: Bool?
    }

    private enum CodingKeys: String, CodingKey {
        case environmentID = "environmentId"
        case capabilities
    }
}

private enum T3SessionRequestContext {
    @TaskLocal static var generation: UInt64?
    @TaskLocal static var requestEpoch: UInt64?
}

/// HTTP-backed T3 adapter that preserves SlopLink's native workspace model.
///
/// The adapter seeds its cache from T3's HTTP projections, follows the selected
/// thread over T3 RPC, and retains a low-frequency shell poll as recovery for
/// connection changes and hosts that do not expose the authenticated stream.
actor T3SessionClient: T3SessionServicing {
    private let transport: T3HTTPTransport
    private let rpcClient: any T3RPCServicing
    private let pollInterval: Duration?
    private let networkObserver: (any NetworkPathObserving)?
    private let decoder = JSONDecoder()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private var profile: HostProfile?
    private var credential: PairingCredential?
    private var shell: T3ShellSnapshot?
    private var providerCatalog: T3ServerConfigCatalog?
    private var providerConfigRaw: JSONValue?
    private var serverSettingsRaw: JSONValue?
    private var environmentCapabilities: T3ConnectionDescriptor.Capabilities?
    private var archivedThreadSummaries: [String: T3ThreadShell] = [:]
    private var threadDetails: [String: T3ThreadDetailSnapshot] = [:]
    private var inFlightThreadLoads: [String: T3InFlightThreadLoad] = [:]
    private var threadsNeedingDetailRefresh: Set<String> = []
    private var activeThreadID: String?
    private var threadSubscription: T3ThreadSubscription?
    private var threadSubscriptionIsRestoring = false
    private var threadSubscriptionRefreshTask: Task<Void, Never>?
    private var threadSubscriptionRefreshPending = false
    private var pendingRuntimeModes: [String: T3PendingRuntimeMode] = [:]
    private var pendingInteractionModes: [String: T3PendingInteractionMode] = [:]
    private var draftThreadIDsByProject: [String: String] = [:]
    private var terminalBindings: [String: T3TerminalBinding] = [:]
    private var terminalSubscriptionsBeingRestored: Set<String> = []
    private var pollTask: Task<Void, Never>?
    private var networkTask: Task<Void, Never>?
    private var pollingGeneration: UInt64?
    private var networkAvailable = true
    private var applicationActive = true
    private var wantsConnection = false
    private var sessionGeneration: UInt64 = 0
    private var requestEpoch: UInt64 = 0
    private var projectionSequenceFloor = 0
    private var localSequence = 0
    private var lastSequences: [UUID: Int] = [:]

    private var eventContinuations: [UUID: AsyncStream<SequencedT3WorkspaceEvent>.Continuation] = [:]
    private var connectionContinuations: [UUID: AsyncStream<T3ConnectionPhase>.Continuation] = [:]

    private(set) var phase: T3ConnectionPhase = .disconnected

    init(
        session: URLSession = .shared,
        pollInterval: Duration? = .seconds(2),
        networkObserver: (any NetworkPathObserving)? = nil,
        rpcClient: (any T3RPCServicing)? = nil
    ) {
        self.pollInterval = pollInterval
        self.networkObserver = networkObserver
        self.transport = { request in
            try await session.data(for: request)
        }
        self.rpcClient = rpcClient ?? T3RPCClient(session: session)
    }

    init(
        transport: @escaping T3HTTPTransport,
        pollInterval: Duration? = .seconds(2),
        networkObserver: (any NetworkPathObserving)? = nil,
        rpcClient: (any T3RPCServicing)? = nil
    ) {
        self.transport = transport
        self.pollInterval = pollInterval
        self.networkObserver = networkObserver
        self.rpcClient = rpcClient ?? T3RPCClient(transport: transport)
    }

    func eventStream() -> AsyncStream<SequencedT3WorkspaceEvent> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(256)) { continuation in
            eventContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeEventContinuation(id) }
            }
        }
    }

    func connectionStream() -> AsyncStream<T3ConnectionPhase> {
        let id = UUID()
        let current = phase
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            connectionContinuations[id] = continuation
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeConnectionContinuation(id) }
            }
        }
    }

    func connect(to profile: HostProfile, credential: PairingCredential) async throws {
        guard !profile.isDemo else { return }
        guard credential.profileID == profile.id,
            !credential.accessToken.isEmpty,
            !credential.isExpired
        else {
            setPhase(
                .blocked(
                    message: T3SessionError.notPaired.localizedDescription,
                    recovery: .pair
                ))
            throw T3SessionError.notPaired
        }
        guard profile.baseURL.isValidSecureCodexHost else {
            setPhase(.failed(message: T3SessionError.invalidEndpoint.localizedDescription))
            throw T3SessionError.invalidEndpoint
        }

        let preserveTerminalBindings =
            self.profile?.id == profile.id
            && self.credential?.accessToken == credential.accessToken
        if !preserveTerminalBindings {
            draftThreadIDsByProject.removeAll()
            terminalBindings.removeAll()
        }
        terminalSubscriptionsBeingRestored.removeAll()
        await rpcClient.disconnect()
        sessionGeneration &+= 1
        let generation = sessionGeneration
        pollTask?.cancel()
        pollTask = nil
        cancelInFlightThreadLoads()
        self.profile = profile
        self.credential = credential
        shell = nil
        providerCatalog = nil
        providerConfigRaw = nil
        serverSettingsRaw = nil
        environmentCapabilities = nil
        archivedThreadSummaries = [:]
        threadDetails = [:]
        threadsNeedingDetailRefresh = []
        activeThreadID = nil
        threadSubscription = nil
        threadSubscriptionIsRestoring = false
        threadSubscriptionRefreshTask?.cancel()
        threadSubscriptionRefreshTask = nil
        threadSubscriptionRefreshPending = false
        pendingRuntimeModes = [:]
        pendingInteractionModes = [:]
        if !preserveTerminalBindings {
            terminalBindings = [:]
        }
        terminalSubscriptionsBeingRestored = []
        projectionSequenceFloor = 0
        localSequence = lastSequences[profile.id] ?? 0
        wantsConnection = true
        if networkTask == nil, let networkObserver {
            networkTask = Task { [weak self] in
                for await available in networkObserver.updates() {
                    await self?.setNetworkAvailable(available)
                }
            }
        }

        guard networkAvailable else {
            setPhase(.offline)
            return
        }
        setPhase(.connecting)
        do {
            let requestEpoch = self.requestEpoch
            let loaded: T3ShellSnapshot =
                try await T3SessionRequestContext
                .$generation.withValue(generation) {
                    try await T3SessionRequestContext.$requestEpoch.withValue(requestEpoch) {
                        try await self.verifyEnvironmentIdentity(profile: profile)
                        return try await self.get(
                            path: ["api", "orchestration", "shell"],
                            profile: profile,
                            credential: credential
                        )
                    }
                }
            guard isCurrentSession(generation, profileID: profile.id),
                networkAvailable
            else {
                if isCurrentSession(generation, profileID: profile.id) {
                    setPhase(.offline)
                }
                return
            }
            shell = loaded
            projectionSequenceFloor = loaded.snapshotSequence
            guard networkAvailable else {
                setPhase(.offline)
                return
            }
            setPhase(.connected)
            publishConnectionReady(profile: profile)
            await restoreTerminalSubscriptions()
            startPolling()
        } catch {
            guard isCurrentSession(generation, profileID: profile.id) else {
                return
            }
            let mapped = mapConnectionError(error)
            if mapped == .notPaired || mapped == .environmentMismatch {
                wantsConnection = false
                setPhase(.blocked(message: mapped.localizedDescription, recovery: .pair))
                throw mapped
            }
            guard networkAvailable else {
                setPhase(.offline)
                return
            }
            setPhase(.failed(message: error.localizedDescription))
            wantsConnection = false
            throw mapped
        }
    }

    func disconnect() async {
        sessionGeneration &+= 1
        wantsConnection = false
        pollTask?.cancel()
        pollTask = nil
        pollingGeneration = nil
        cancelInFlightThreadLoads()
        terminalBindings.removeAll()
        terminalSubscriptionsBeingRestored.removeAll()
        profile = nil
        credential = nil
        shell = nil
        providerCatalog = nil
        providerConfigRaw = nil
        serverSettingsRaw = nil
        environmentCapabilities = nil
        archivedThreadSummaries = [:]
        threadDetails = [:]
        threadsNeedingDetailRefresh = []
        activeThreadID = nil
        threadSubscription = nil
        threadSubscriptionIsRestoring = false
        threadSubscriptionRefreshTask?.cancel()
        threadSubscriptionRefreshTask = nil
        threadSubscriptionRefreshPending = false
        pendingRuntimeModes = [:]
        pendingInteractionModes = [:]
        draftThreadIDsByProject = [:]
        terminalBindings = [:]
        terminalSubscriptionsBeingRestored = []
        projectionSequenceFloor = 0
        await rpcClient.disconnect()
        setPhase(.disconnected)
    }

    func disconnect(ifConnectedTo profileID: UUID) async {
        guard profile?.id == profileID else { return }
        await disconnect()
    }

    func restartConnection(ifConnectedTo profileID: UUID) async {
        guard profile?.id == profileID,
            let profile,
            let credential
        else { return }
        sessionGeneration &+= 1
        let generation = sessionGeneration
        pollTask?.cancel()
        pollTask = nil
        cancelInFlightThreadLoads()
        shell = nil
        providerCatalog = nil
        providerConfigRaw = nil
        serverSettingsRaw = nil
        archivedThreadSummaries = [:]
        threadDetails = [:]
        threadsNeedingDetailRefresh = []
        activeThreadID = nil
        threadSubscription = nil
        threadSubscriptionIsRestoring = false
        threadSubscriptionRefreshTask?.cancel()
        threadSubscriptionRefreshTask = nil
        threadSubscriptionRefreshPending = false
        pendingRuntimeModes = [:]
        pendingInteractionModes = [:]
        projectionSequenceFloor = 0
        await rpcClient.disconnect()
        setPhase(.reconnecting(attempt: 1))
        do {
            let requestEpoch = self.requestEpoch
            let loaded: T3ShellSnapshot =
                try await T3SessionRequestContext
                .$generation.withValue(generation) {
                    try await T3SessionRequestContext.$requestEpoch.withValue(requestEpoch) {
                        try await self.verifyEnvironmentIdentity(profile: profile)
                        return try await self.get(
                            path: ["api", "orchestration", "shell"],
                            profile: profile,
                            credential: credential
                        )
                    }
                }
            guard isCurrentSession(generation, profileID: profile.id),
                networkAvailable, wantsConnection
            else {
                if isCurrentSession(generation, profileID: profile.id) {
                    setPhase(networkAvailable ? .disconnected : .offline)
                }
                return
            }
            shell = loaded
            projectionSequenceFloor = loaded.snapshotSequence
            setPhase(.connected)
            publishConnectionReady(profile: profile)
            await restoreTerminalSubscriptions()
            startPolling()
        } catch {
            guard isCurrentSession(generation, profileID: profile.id) else {
                return
            }
            let mapped = mapConnectionError(error)
            if mapped == .notPaired || mapped == .environmentMismatch {
                wantsConnection = false
                setPhase(.blocked(message: mapped.localizedDescription, recovery: .pair))
                return
            }
            guard networkAvailable else {
                setPhase(.offline)
                return
            }
            setPhase(.failed(message: error.localizedDescription))
        }
    }

    func acknowledge(sequence: Int) async {
        // HTTP projection snapshots have no remote acknowledgement cursor.
        // The checkpoint still advances in the same local sequence domain so
        // reconnects never re-emit packet numbers the app has already stored.
        guard let profileID = profile?.id else { return }
        lastSequences[profileID] = max(lastSequences[profileID] ?? 0, sequence)
    }

    func adoptSnapshot(sequence: Int) async {
        guard let profileID = profile?.id else { return }
        lastSequences[profileID] = max(lastSequences[profileID] ?? 0, sequence)
        for (terminalID, binding) in terminalBindings.sorted(by: { $0.key < $1.key }) {
            publish(.terminalOpened(terminalSession(binding, terminalID: terminalID)))
            publishTerminalText(
                "\u{001B}[2J\u{001B}[H]" + binding.history,
                terminalID: terminalID,
                sequence: nil
            )
        }
        await restoreTerminalSubscriptions()
    }

    func restoreCheckpoint(sequence: Int?, profileID: UUID) async {
        if let sequence {
            lastSequences[profileID] = sequence
            if profile?.id == profileID {
                localSequence = max(localSequence, sequence)
            }
        } else {
            lastSequences.removeValue(forKey: profileID)
            if profile?.id == profileID { localSequence = 0 }
        }
    }

    func setNetworkAvailable(_ available: Bool) async {
        networkAvailable = available
        guard wantsConnection else { return }
        if !available {
            await rpcClient.disconnect()
            setPhase(.offline)
        } else if !phase.isOnline {
            await retryNow()
        }
    }

    func setApplicationActive(_ active: Bool) async {
        applicationActive = active
        if active, wantsConnection, phase.isOnline {
            await pollOnce()
            await restoreThreadSubscriptionIfNeeded()
        } else if !active {
            await cancelThreadSubscription()
        }
    }

    func retryNow() async {
        guard wantsConnection, networkAvailable,
            let profile,
            let credential
        else { return }
        sessionGeneration &+= 1
        let generation = sessionGeneration
        cancelInFlightThreadLoads()
        setPhase(.reconnecting(attempt: 1))
        do {
            let requestEpoch = self.requestEpoch
            let loaded: T3ShellSnapshot =
                try await T3SessionRequestContext
                .$generation.withValue(generation) {
                    try await T3SessionRequestContext.$requestEpoch.withValue(requestEpoch) {
                        try await self.verifyEnvironmentIdentity(profile: profile)
                        return try await self.get(
                            path: ["api", "orchestration", "shell"],
                            profile: profile,
                            credential: credential
                        )
                    }
                }
            guard isCurrentSession(generation, profileID: profile.id),
                networkAvailable, wantsConnection
            else {
                if isCurrentSession(generation, profileID: profile.id) {
                    setPhase(networkAvailable ? .disconnected : .offline)
                }
                return
            }
            applyShell(loaded, publishingChanges: shell != nil)
            setPhase(.connected)
            publishConnectionReady(profile: profile)
            await restoreTerminalSubscriptions()
            startPolling()
        } catch {
            guard isCurrentSession(generation, profileID: profile.id) else {
                return
            }
            let mapped = mapConnectionError(error)
            if mapped == .notPaired || mapped == .environmentMismatch {
                wantsConnection = false
                setPhase(.blocked(message: mapped.localizedDescription, recovery: .pair))
                return
            }
            guard networkAvailable else {
                setPhase(.offline)
                return
            }
            setPhase(.failed(message: error.localizedDescription))
        }
    }

    func perform(_ command: T3WorkspaceCommand) async throws -> JSONValue {
        let generation = sessionGeneration
        let requestEpoch = self.requestEpoch
        do {
            let result = try await T3SessionRequestContext.$generation.withValue(generation) {
                try await T3SessionRequestContext.$requestEpoch.withValue(requestEpoch) {
                    try await self.performCurrentSession(command)
                }
            }
            try requireCurrentSession(generation, requestEpoch: requestEpoch)
            return result
        } catch {
            if (error as? T3SessionError) == .notPaired {
                throw error
            }
            try requireCurrentSession(generation, requestEpoch: requestEpoch)
            throw error
        }
    }

    private func performCurrentSession(_ command: T3WorkspaceCommand) async throws -> JSONValue {
        try requireCurrentSession()
        guard phase.isOnline, let profile, let shell else {
            throw T3SessionError.notConnected
        }
        switch command {
        case .snapshot:
            return T3ModelAdapter.snapshot(
                shellMergingArchivedSummaries(shell),
                details: threadDetails,
                profileID: profile.id,
                sequence: localSequence,
                terminals:
                    terminalBindings
                    .sorted(by: { $0.key < $1.key })
                    .map { terminalObject($0.value, terminalID: $0.key) }
            )
        case .listProjects:
            return T3ModelAdapter.projects(shell.projects, profileID: profile.id)
        case .listGitBranches(let projectID):
            return try await listGitContext(projectID: projectID)
        case .listModels(let projectID):
            do {
                let loadedConfig = try await loadServerConfig()
                let projectDefault = shell.projects.first {
                    $0.id == projectID
                }?.defaultModelSelection
                return T3ModelAdapter.models(
                    loadedConfig.catalog.providers,
                    defaultSelection: projectDefault
                )
            } catch let error as T3SessionError where error == .notPaired {
                throw error
            } catch is CancellationError {
                throw T3SessionError.cancelled
            } catch {
                // Older or temporarily degraded T3 hosts can still provide a
                // useful project-scoped catalog from persisted selections.
                return T3ModelAdapter.models(shell, projectID: projectID)
            }
        case .listHarnesses:
            let loadedConfig = try await loadServerConfig()
            return loadedConfig.raw
        case .getHarnessSettings:
            return try await loadServerSettings()
        case .updateHarnessSettings(let patch):
            return try await updateServerSettings(requestedPatch: patch)
        case .refreshHarnesses(let providerInstanceID):
            return try await refreshServerProviders(instanceID: providerInstanceID)
        case .listTasks(let projectID):
            return T3ModelAdapter.tasks(
                shellMergingArchivedSummaries(shell),
                projectID: projectID
            )
        case .loadTask(let taskID):
            let detail = try await loadThread(taskID, makeActive: true)
            let project = shell.projects.first { $0.id == detail.thread.projectId }
            return T3ModelAdapter.task(detail.thread, project: project)
        case .listTimeline(let taskID):
            let detail = try await loadThread(taskID, makeActive: false)
            return T3ModelAdapter.timeline(detail.thread)
        case .loadTaskDiff(let taskID):
            return try await loadTaskDiff(taskID: taskID)
        case .loadTurnDiff(let taskID, let checkpointTurnCount):
            return try await loadTurnDiff(
                taskID: taskID,
                checkpointTurnCount: checkpointTurnCount
            )
        case .createTask(
            let
                projectID, let prompt, let model, let reasoningEffort, let serviceTier,
            let
                sandboxMode, let approvalPolicy, let baseBranch, let createWorktree, let attachments,
            let
                providerInstanceID, let providerOptions
        ):
            return try await createTask(
                projectID: projectID,
                prompt: prompt,
                model: model,
                reasoningEffort: reasoningEffort,
                serviceTier: serviceTier,
                sandboxMode: sandboxMode,
                approvalPolicy: approvalPolicy,
                baseBranch: baseBranch,
                createWorktree: createWorktree,
                attachments: attachments,
                providerInstanceID: providerInstanceID,
                providerOptions: providerOptions
            )
        case .sendMessage(
            let
                taskID, let text, let model, let reasoningEffort, let serviceTier,
            let
                sandboxMode, let approvalPolicy, let attachments, let planAction, let providerOptions
        ):
            return try await sendMessage(
                taskID: taskID,
                text: text,
                model: model,
                reasoningEffort: reasoningEffort,
                serviceTier: serviceTier,
                sandboxMode: sandboxMode,
                approvalPolicy: approvalPolicy,
                attachments: attachments,
                planAction: planAction,
                providerOptions: providerOptions
            )
        case .interruptTask(let taskID, let turnID):
            let commandID = identifier()
            var fields: [String: JSONValue] = [
                "type": .string("thread.turn.interrupt"),
                "commandId": .string(commandID),
                "threadId": .string(taskID),
                "createdAt": .string(timestamp()),
            ]
            if let turnID {
                fields["turnId"] = .string(turnID)
            }
            try await dispatch(.object(fields))
            try await refreshShellBestEffort()
            try requireCurrentSession()
            return .object([
                "thread_id": .string(taskID),
                "turn_id": turnID.map(JSONValue.string) ?? .null,
                "status": .string("interrupted"),
            ])
        case .archiveTask(let taskID, let archived):
            return try await archiveTask(taskID: taskID, archived: archived)
        case .setTaskSettled(let taskID, let settled):
            return try await setTaskSettled(taskID: taskID, settled: settled)
        case .resolveApproval(let id, let decision):
            return try await resolveApproval(id: id, decision: decision)
        case .resolveUserInput(let taskID, let requestID, let answers):
            return try await resolveUserInput(
                taskID: taskID,
                requestID: requestID,
                answers: answers
            )
        case .listFiles(let projectID, let path):
            return try await listFiles(projectID: projectID, path: path)
        case .readFile(let projectID, let path, let maxBytes):
            return try await readFile(
                projectID: projectID,
                path: path,
                maxBytes: maxBytes
            )
        case .writeFile:
            throw T3SessionError.protocolFailure(
                String(
                    localized:
                        "T3 file editing is unavailable because its file API cannot enforce SlopLink's atomic conflict check."
                ))
        case .openTerminal(let projectID, let taskID, let workingDirectory):
            return try await openTerminal(
                projectID: projectID,
                taskID: taskID,
                requestedWorkingDirectory: workingDirectory
            )
        case .terminalInput(let sessionID, let text):
            return try await writeTerminal(sessionID: sessionID, text: text)
        case .resizeTerminal(let sessionID, let rows, let columns):
            return try await resizeTerminal(
                sessionID: sessionID,
                rows: rows,
                columns: columns
            )
        case .closeTerminal(let sessionID):
            return try await closeTerminal(sessionID: sessionID)
        }
    }

    private func listGitContext(projectID: String) async throws -> JSONValue {
        let project = try project(withID: projectID)
        let status = try await rpcRequest(
            tag: "vcs.refreshStatus",
            payload: .object(["cwd": .string(project.workspaceRoot)])
        ).decode(T3VCSStatusResult.self)
        guard status.isRepo else {
            return .object([
                "current_branch": .null,
                "branches": .array([]),
                "supports_worktrees": .bool(false),
            ])
        }

        var refs: [T3VCSRef] = []
        var cursor: Int?
        for _ in 0..<5 {
            var payload: [String: JSONValue] = [
                "cwd": .string(project.workspaceRoot),
                "refKind": .string("local"),
                "refresh": .bool(cursor == nil),
                "limit": .number(200),
            ]
            if let cursor { payload["cursor"] = .number(Double(cursor)) }
            let page = try await rpcRequest(
                tag: "vcs.listRefs",
                payload: .object(payload)
            ).decode(T3VCSListRefsResult.self)
            refs.append(contentsOf: page.refs)
            cursor = page.nextCursor
            if cursor == nil { break }
        }
        let branches = Array(
            Set(
                refs.filter { $0.isRemote != true }.map(\.name)
            )
        ).sorted()
        let currentBranch =
            status.refName
            ?? refs.first(where: { $0.current && $0.isRemote != true })?.name
        return .object([
            "current_branch": currentBranch.map(JSONValue.string) ?? .null,
            "branches": .array(branches.map(JSONValue.string)),
            "supports_worktrees": .bool(true),
        ])
    }

    private func listFiles(projectID: String, path: String) async throws -> JSONValue {
        let project = try project(withID: projectID)
        let directory = try normalizedProjectPath(path, allowsEmpty: true)
        let listing = try await rpcRequest(
            tag: "projects.listEntries",
            payload: .object(["cwd": .string(project.workspaceRoot)])
        ).decode(T3ProjectEntriesResult.self)
        let prefix = directory.isEmpty ? "" : "\(directory)/"
        var children: [String: String] = [:]
        for entry in listing.entries {
            let normalized = try normalizedProjectPath(entry.path, allowsEmpty: false)
            guard normalized.hasPrefix(prefix) else { continue }
            let remainder = String(normalized.dropFirst(prefix.count))
            guard !remainder.isEmpty else { continue }
            let components = remainder.split(separator: "/", omittingEmptySubsequences: true)
            guard let first = components.first else { continue }
            let childPath = prefix + first
            let kind = components.count > 1 ? "directory" : entry.kind
            if children[childPath] != "directory" {
                children[childPath] = kind
            }
        }
        let rows = children.map { path, kind in
            JSONValue.object([
                "path": .string(path),
                "kind": .string(kind),
                "byte_size": .null,
                "modified_at": .null,
                "sha256": .null,
            ])
        }.sorted { left, right in
            let leftKind = left["kind"]?.stringValue ?? "file"
            let rightKind = right["kind"]?.stringValue ?? "file"
            if leftKind != rightKind { return leftKind == "directory" }
            return (left["path"]?.stringValue ?? "")
                .localizedStandardCompare(right["path"]?.stringValue ?? "") == .orderedAscending
        }
        return .array(rows)
    }

    private func readFile(
        projectID: String,
        path: String,
        maxBytes: Int
    ) async throws -> JSONValue {
        let project = try project(withID: projectID)
        let relativePath = try normalizedProjectPath(path, allowsEmpty: false)
        let result = try await rpcRequest(
            tag: "projects.readFile",
            payload: .object([
                "cwd": .string(project.workspaceRoot),
                "relativePath": .string(relativePath),
            ])
        ).decode(T3ProjectReadFileResult.self)
        guard result.relativePath == relativePath else {
            throw T3SessionError.protocolFailure(
                String(localized: "T3 returned a different file than SlopLink requested.")
            )
        }
        let fullData = Data(result.contents.utf8)
        let returnedText = utf8Prefix(result.contents, maximumBytes: maxBytes)
        let returnedData = Data(returnedText.utf8)
        let hash = SHA256.hash(data: returnedData)
            .map { String(format: "%02x", $0) }
            .joined()
        return .object([
            "path": .string(relativePath),
            "content": .string(returnedText),
            "sha256": .string(hash),
            "byte_size": .number(Double(result.byteLength)),
            "truncated": .bool(
                result.truncated
                    || returnedData.count < fullData.count
                    || maxBytes < result.byteLength
            ),
        ])
    }

    private func utf8Prefix(_ text: String, maximumBytes: Int) -> String {
        guard maximumBytes > 0 else { return "" }
        let data = Data(text.utf8)
        guard data.count > maximumBytes else { return text }
        var length = min(maximumBytes, data.count)
        while length > 0 {
            if let prefix = String(data: data.prefix(length), encoding: .utf8) {
                return prefix
            }
            length -= 1
        }
        return ""
    }

    private func loadTaskDiff(taskID: String) async throws -> JSONValue {
        let detail = try await loadThread(taskID, makeActive: false)
        guard
            let checkpoint = detail.thread.checkpoints?
                .filter({ $0.status == "ready" })
                .max(by: { $0.checkpointTurnCount < $1.checkpointTurnCount })
        else {
            return emptyTurnDiff(taskID: taskID, from: 0, to: 0)
        }
        let result = try await rpcRequest(
            tag: "orchestration.getFullThreadDiff",
            payload: .object([
                "threadId": .string(taskID),
                "toTurnCount": .number(Double(checkpoint.checkpointTurnCount)),
                "ignoreWhitespace": .bool(false),
            ])
        )
        guard result["threadId"]?.stringValue == taskID,
            result["diff"]?.stringValue != nil
        else {
            throw T3RPCError.incompatibleResponse
        }
        return result
    }

    private func loadTurnDiff(
        taskID: String,
        checkpointTurnCount: Int
    ) async throws -> JSONValue {
        let detail = try await loadThread(taskID, makeActive: false)
        guard checkpointTurnCount > 0,
            detail.thread.checkpoints?.contains(where: {
                $0.checkpointTurnCount == checkpointTurnCount && $0.status == "ready"
            }) == true
        else {
            return emptyTurnDiff(
                taskID: taskID,
                from: max(0, checkpointTurnCount - 1),
                to: max(0, checkpointTurnCount)
            )
        }
        let fromTurnCount = checkpointTurnCount - 1
        let result = try await rpcRequest(
            tag: "orchestration.getTurnDiff",
            payload: .object([
                "threadId": .string(taskID),
                "fromTurnCount": .number(Double(fromTurnCount)),
                "toTurnCount": .number(Double(checkpointTurnCount)),
                "ignoreWhitespace": .bool(false),
            ])
        )
        guard result["threadId"]?.stringValue == taskID,
            result["fromTurnCount"]?.intValue == fromTurnCount,
            result["toTurnCount"]?.intValue == checkpointTurnCount,
            result["diff"]?.stringValue != nil
        else {
            throw T3RPCError.incompatibleResponse
        }
        return result
    }

    private func emptyTurnDiff(taskID: String, from: Int, to: Int) -> JSONValue {
        .object([
            "threadId": .string(taskID),
            "fromTurnCount": .number(Double(from)),
            "toTurnCount": .number(Double(to)),
            "diff": .string(""),
        ])
    }

    private func openTerminal(
        projectID: String,
        taskID: String?,
        requestedWorkingDirectory: String
    ) async throws -> JSONValue {
        let project = try project(withID: projectID)
        let threadID: String
        let worktreePath: String?
        if let taskID {
            if let thread = shell?.threads.first(where: { $0.id == taskID }) {
                guard thread.projectId == projectID, thread.archivedAt == nil else {
                    throw T3SessionError.protocolFailure(
                        String(localized: "Select an active T3 task before opening its terminal.")
                    )
                }
                threadID = thread.id
                worktreePath = thread.worktreePath
            } else if draftThreadIDsByProject[projectID] == taskID
                || terminalBindings.values.contains(where: {
                    $0.threadID == taskID && $0.projectID == projectID
                })
            {
                // T3 draft routes pre-allocate a client-side thread id. The
                // terminal manager accepts that id before thread.create, and
                // the same id is promoted when the first turn is sent.
                threadID = taskID
                worktreePath = nil
            } else {
                throw T3SessionError.protocolFailure(
                    String(localized: "Select an active T3 task before opening its terminal.")
                )
            }
        } else {
            let draftThreadID = draftThreadIDsByProject[projectID] ?? identifier()
            draftThreadIDsByProject[projectID] = draftThreadID
            threadID = draftThreadID
            worktreePath = nil
        }
        _ = requestedWorkingDirectory
        let cwd = worktreePath ?? project.workspaceRoot
        let terminalID = "sloplink-\(identifier())"
        let openPayload: JSONValue = .object([
            "threadId": .string(threadID),
            "terminalId": .string(terminalID),
            "cwd": .string(cwd),
            "worktreePath": worktreePath.map(JSONValue.string) ?? .null,
            "cols": .number(120),
            "rows": .number(36),
        ])
        let snapshot = try await rpcRequest(
            tag: "terminal.open",
            payload: openPayload
        ).decode(T3TerminalSnapshot.self)
        guard snapshot.threadId == threadID, snapshot.terminalId == terminalID else {
            throw T3SessionError.protocolFailure(
                String(localized: "T3 opened a different terminal than SlopLink requested.")
            )
        }

        terminalBindings[terminalID] = T3TerminalBinding(
            threadID: threadID,
            projectID: projectID,
            workingDirectory: snapshot.cwd,
            worktreePath: snapshot.worktreePath,
            title: snapshot.label,
            isRunning: snapshot.isRunning,
            subscriptionID: nil,
            attachmentID: nil,
            nextChunkSequence: (snapshot.sequence ?? 0) + 1,
            history: snapshot.history
        )
        publish(.terminalOpened(terminalSession(snapshot, projectID: projectID)))
        publishTerminalText(
            snapshot.history,
            terminalID: terminalID,
            sequence: snapshot.sequence
        )

        try await restoreTerminalSubscriptionIfNeeded(terminalID)
        return terminalObject(snapshot, projectID: projectID)
    }

    private func writeTerminal(sessionID: String, text: String) async throws -> JSONValue {
        guard let binding = terminalBindings[sessionID], binding.isRunning else {
            throw T3SessionError.protocolFailure(
                String(localized: "The selected T3 terminal is no longer running.")
            )
        }
        guard !text.isEmpty else { return .object(["accepted": .bool(true)]) }
        try await restoreTerminalSubscriptionIfNeeded(sessionID)
        _ = try await rpcRequest(
            tag: "terminal.write",
            payload: .object([
                "threadId": .string(binding.threadID),
                "terminalId": .string(sessionID),
                "data": .string(text),
            ])
        )
        return .object(["accepted": .bool(true)])
    }

    private func resizeTerminal(
        sessionID: String,
        rows: Int,
        columns: Int
    ) async throws -> JSONValue {
        guard let binding = terminalBindings[sessionID] else {
            throw T3SessionError.protocolFailure(
                String(localized: "The selected T3 terminal is no longer available.")
            )
        }
        guard (1...500).contains(rows), (1...1_000).contains(columns) else {
            throw T3SessionError.protocolFailure(
                String(localized: "The terminal size is outside T3's supported range.")
            )
        }
        try await restoreTerminalSubscriptionIfNeeded(sessionID)
        _ = try await rpcRequest(
            tag: "terminal.resize",
            payload: .object([
                "threadId": .string(binding.threadID),
                "terminalId": .string(sessionID),
                "cols": .number(Double(columns)),
                "rows": .number(Double(rows)),
            ])
        )
        return .object(["resized": .bool(true)])
    }

    private func closeTerminal(sessionID: String) async throws -> JSONValue {
        guard let binding = terminalBindings[sessionID] else {
            return .object(["closed": .bool(true)])
        }
        _ = try await rpcRequest(
            tag: "terminal.close",
            payload: .object([
                "threadId": .string(binding.threadID),
                "terminalId": .string(sessionID),
                "deleteHistory": .bool(true),
            ])
        )
        terminalBindings.removeValue(forKey: sessionID)
        if let subscriptionID = binding.subscriptionID {
            await rpcClient.cancelSubscription(subscriptionID)
        }
        publish(.terminalClosed(id: sessionID, exitCode: nil))
        return .object(["closed": .bool(true)])
    }

    private func receiveTerminalValue(
        _ value: JSONValue,
        terminalID: String,
        attachmentID: UUID
    ) async {
        guard terminalBindings[terminalID]?.attachmentID == attachmentID else { return }
        do {
            let event = try T3TerminalAttachEvent(json: value)
            switch event {
            case .snapshot(let snapshot), .restarted(let snapshot):
                guard snapshot.terminalId == terminalID else { return }
                applyTerminalSnapshot(snapshot, terminalID: terminalID)
            case .output(let eventTerminalID, let sequence, let data):
                guard eventTerminalID == terminalID else { return }
                appendTerminalHistory(data, terminalID: terminalID)
                publishTerminalText(data, terminalID: terminalID, sequence: sequence)
            case .exited(let eventTerminalID, _, let exitCode):
                guard eventTerminalID == terminalID else { return }
                terminalBindings.removeValue(forKey: terminalID)
                publish(.terminalClosed(id: terminalID, exitCode: exitCode))
            case .closed(let eventTerminalID, _):
                guard eventTerminalID == terminalID else { return }
                terminalBindings.removeValue(forKey: terminalID)
                publish(.terminalClosed(id: terminalID, exitCode: nil))
            case .error(let eventTerminalID, _, let message):
                guard eventTerminalID == terminalID else { return }
                terminalBindings.removeValue(forKey: terminalID)
                publish(.notice(message))
                publish(.terminalClosed(id: terminalID, exitCode: nil))
            case .cleared(let eventTerminalID, let sequence):
                guard eventTerminalID == terminalID else { return }
                if var binding = terminalBindings[terminalID] {
                    binding.history = ""
                    terminalBindings[terminalID] = binding
                }
                publishTerminalText(
                    "\u{001B}[2J\u{001B}[H]",
                    terminalID: terminalID,
                    sequence: sequence
                )
            case .activity(let eventTerminalID, _, let label):
                guard eventTerminalID == terminalID,
                    var binding = terminalBindings[terminalID]
                else { return }
                binding.title = label
                terminalBindings[terminalID] = binding
                publish(.terminalOpened(terminalSession(binding, terminalID: terminalID)))
            }
        } catch {
            publish(.malformed(method: "terminal.attach"))
        }
    }

    private func applyTerminalSnapshot(
        _ snapshot: T3TerminalSnapshot,
        terminalID: String
    ) {
        guard var binding = terminalBindings[terminalID] else { return }
        let previousHistory = binding.history
        let nextText: String
        if snapshot.history.hasPrefix(previousHistory) {
            nextText = String(snapshot.history.dropFirst(previousHistory.count))
        } else if snapshot.history == previousHistory {
            nextText = ""
        } else {
            nextText = "\u{001B}[2J\u{001B}[H]" + snapshot.history
        }
        binding.workingDirectory = snapshot.cwd
        binding.worktreePath = snapshot.worktreePath
        binding.title = snapshot.label
        binding.isRunning = snapshot.isRunning
        binding.history = snapshot.history
        binding.nextChunkSequence = max(
            binding.nextChunkSequence,
            (snapshot.sequence ?? binding.nextChunkSequence) + 1
        )
        terminalBindings[terminalID] = binding
        publish(.terminalOpened(terminalSession(snapshot, projectID: binding.projectID)))
        publishTerminalText(nextText, terminalID: terminalID, sequence: snapshot.sequence)
    }

    private func appendTerminalHistory(_ text: String, terminalID: String) {
        guard var binding = terminalBindings[terminalID] else { return }
        binding.history.append(text)
        if binding.history.count > 1_000_000 {
            binding.history = String(binding.history.suffix(500_000))
        }
        terminalBindings[terminalID] = binding
    }

    private func publishTerminalText(
        _ text: String,
        terminalID: String,
        sequence: Int?
    ) {
        guard !text.isEmpty, var binding = terminalBindings[terminalID] else { return }
        let emittedSequence = sequence ?? binding.nextChunkSequence
        binding.nextChunkSequence = max(binding.nextChunkSequence, emittedSequence + 1)
        terminalBindings[terminalID] = binding
        publish(
            .terminalChunk(
                TerminalChunk(
                    sessionID: terminalID,
                    sequence: emittedSequence,
                    text: text
                )))
    }

    private func terminalSubscriptionEnded(
        terminalID: String,
        attachmentID: UUID,
        error: T3RPCError?
    ) async {
        guard var binding = terminalBindings[terminalID],
            binding.attachmentID == attachmentID
        else { return }
        binding.subscriptionID = nil
        binding.attachmentID = nil
        if let error {
            if case .authorizationRequired = error {
                terminalBindings[terminalID] = binding
                blockForPairing()
                return
            }
            switch error {
            case .disconnected, .timedOut, .cancelled:
                // T3 terminals outlive their WebSocket. Keep the identity and
                // replay attach when connectivity returns.
                terminalBindings[terminalID] = binding
            default:
                terminalBindings[terminalID] = binding
                publish(.notice(error.localizedDescription))
            }
        } else {
            terminalBindings[terminalID] = binding
        }
    }

    private func restoreTerminalSubscriptions() async {
        guard wantsConnection, networkAvailable, phase.isOnline else { return }
        for terminalID in terminalBindings.keys.sorted() {
            do {
                try await restoreTerminalSubscriptionIfNeeded(terminalID)
            } catch let error as T3SessionError where error == .notPaired {
                return
            } catch {
                // A later poll or explicit terminal command retries the
                // subscription without discarding the server-side terminal.
                continue
            }
        }
    }

    private func restoreTerminalSubscriptionIfNeeded(
        _ terminalID: String
    ) async throws {
        guard let binding = terminalBindings[terminalID],
            binding.subscriptionID == nil,
            binding.isRunning
        else { return }
        guard !terminalSubscriptionsBeingRestored.contains(terminalID) else { return }
        guard wantsConnection, networkAvailable, phase.isOnline,
            let profile, let credential
        else {
            throw T3SessionError.notConnected
        }
        terminalSubscriptionsBeingRestored.insert(terminalID)
        defer { terminalSubscriptionsBeingRestored.remove(terminalID) }
        let attachmentID = UUID()
        guard var attaching = terminalBindings[terminalID],
            attaching.subscriptionID == nil
        else { return }
        attaching.attachmentID = attachmentID
        terminalBindings[terminalID] = attaching
        do {
            try await rpcClient.connect(
                baseURL: profile.baseURL,
                bearerToken: credential.accessToken
            )
            let subscriptionID = try await rpcClient.subscribe(
                tag: "terminal.attach",
                payload: .object([
                    "threadId": .string(binding.threadID),
                    "terminalId": .string(terminalID),
                    "cwd": .string(binding.workingDirectory),
                    "worktreePath": binding.worktreePath.map(JSONValue.string) ?? .null,
                    "cols": .number(120),
                    "rows": .number(36),
                    "restartIfNotRunning": .bool(false),
                ]),
                onValue: { [weak self] value in
                    await self?.receiveTerminalValue(
                        value,
                        terminalID: terminalID,
                        attachmentID: attachmentID
                    )
                },
                onTermination: { [weak self] error in
                    await self?.terminalSubscriptionEnded(
                        terminalID: terminalID,
                        attachmentID: attachmentID,
                        error: error
                    )
                }
            )
            guard var current = terminalBindings[terminalID],
                current.attachmentID == attachmentID,
                current.subscriptionID == nil
            else {
                await rpcClient.cancelSubscription(subscriptionID)
                return
            }
            current.subscriptionID = subscriptionID
            terminalBindings[terminalID] = current
        } catch {
            if var current = terminalBindings[terminalID],
                current.attachmentID == attachmentID
            {
                current.attachmentID = nil
                current.subscriptionID = nil
                terminalBindings[terminalID] = current
            }
            throw mapRPCError(error)
        }
    }

    private func terminalObject(
        _ snapshot: T3TerminalSnapshot,
        projectID: String
    ) -> JSONValue {
        .object([
            "id": .string(snapshot.terminalId),
            "project_id": .string(projectID),
            "thread_id": .string(snapshot.threadId),
            "title": .string(snapshot.label),
            "cwd": .string(snapshot.cwd),
            "rows": .number(36),
            "columns": .number(120),
            "state": .string(snapshot.isRunning ? "open" : "closed"),
        ])
    }

    private func terminalObject(
        _ binding: T3TerminalBinding,
        terminalID: String
    ) -> JSONValue {
        .object([
            "id": .string(terminalID),
            "project_id": .string(binding.projectID),
            "thread_id": .string(binding.threadID),
            "title": .string(binding.title),
            "cwd": .string(binding.workingDirectory),
            "rows": .number(36),
            "columns": .number(120),
            "state": .string(binding.isRunning ? "open" : "closed"),
        ])
    }

    private func terminalSession(
        _ snapshot: T3TerminalSnapshot,
        projectID: String
    ) -> TerminalSession {
        TerminalSession(
            id: snapshot.terminalId,
            projectID: projectID,
            taskID: snapshot.threadId,
            title: snapshot.label,
            workingDirectory: snapshot.cwd,
            shell: "Remote shell",
            rows: 36,
            columns: 120,
            isRunning: snapshot.isRunning
        )
    }

    private func terminalSession(
        _ binding: T3TerminalBinding,
        terminalID: String
    ) -> TerminalSession {
        TerminalSession(
            id: terminalID,
            projectID: binding.projectID,
            taskID: binding.threadID,
            title: binding.title,
            workingDirectory: binding.workingDirectory,
            shell: "Remote shell",
            rows: 36,
            columns: 120,
            isRunning: binding.isRunning
        )
    }

    private func loadServerConfig() async throws -> (
        raw: JSONValue,
        catalog: T3ServerConfigCatalog
    ) {
        let raw = try await rpcRequest(
            tag: "server.getConfig",
            payload: .object([:])
        )
        let catalog: T3ServerConfigCatalog
        do {
            catalog = try raw.decode(T3ServerConfigCatalog.self)
                .applyingSettingsOverrides()
        } catch {
            throw T3SessionError.protocolFailure(
                String(localized: "T3 returned an incompatible provider catalog.")
            )
        }
        providerCatalog = catalog
        providerConfigRaw = raw
        if let settings = catalog.settings {
            serverSettingsRaw = settings
        }
        await restoreThreadSubscriptionIfNeeded()
        return (raw, catalog)
    }

    private func loadServerSettings() async throws -> JSONValue {
        let settings = try await rpcRequest(
            tag: "server.getSettings",
            payload: .object([:])
        )
        guard case .object = settings else {
            throw T3SessionError.protocolFailure(
                String(localized: "T3 returned incompatible host settings.")
            )
        }
        serverSettingsRaw = settings
        return settings
    }

    private func updateServerSettings(requestedPatch: JSONValue) async throws -> JSONValue {
        let current = try await loadServerSettings()
        let patch: JSONValue
        do {
            patch = try T3SettingsAdapter.prepareUpdatePatch(
                currentSettings: current,
                requestedPatch: requestedPatch
            )
        } catch {
            throw T3SessionError.protocolFailure(
                String(localized: "The T3 harness settings update is malformed.")
            )
        }
        let updated = try await rpcRequest(
            tag: "server.updateSettings",
            payload: .object(["patch": patch])
        )
        guard case .object = updated else {
            throw T3SessionError.protocolFailure(
                String(localized: "T3 returned incompatible host settings.")
            )
        }
        serverSettingsRaw = updated

        // Settings hot-reload rebuilds changed instances. An explicit refresh
        // then gives native clients the same immediate health/model result as
        // T3's provider settings surface instead of waiting for its stream.
        _ = try await rpcRequest(
            tag: "server.refreshProviders",
            payload: .object([:])
        )
        let refreshedSettings = try await loadServerSettings()
        _ = try await loadServerConfig()
        return refreshedSettings
    }

    private func refreshServerProviders(instanceID: String?) async throws -> JSONValue {
        var payload: [String: JSONValue] = [:]
        if let instanceID {
            payload["instanceId"] = .string(instanceID)
        }
        _ = try await rpcRequest(
            tag: "server.refreshProviders",
            payload: .object(payload)
        )
        let loadedConfig = try await loadServerConfig()
        return loadedConfig.raw
    }

    private func rpcRequest(tag: String, payload: JSONValue) async throws -> JSONValue {
        try requireCurrentSession()
        guard let profile, let credential else { throw T3SessionError.notConnected }
        do {
            try await rpcClient.connect(
                baseURL: profile.baseURL,
                bearerToken: credential.accessToken
            )
            let result = try await rpcClient.request(tag: tag, payload: payload)
            try requireCurrentSession()
            return result
        } catch {
            throw mapRPCError(error)
        }
    }

    private func mapRPCError(_ error: any Error) -> T3SessionError {
        if let sessionError = error as? T3SessionError { return sessionError }
        if error is CancellationError { return .cancelled }
        guard let rpcError = error as? T3RPCError else {
            return .protocolFailure(error.localizedDescription)
        }
        switch rpcError {
        case .authorizationRequired:
            blockForPairing()
            return .notPaired
        case .cancelled:
            return .cancelled
        default:
            return .protocolFailure(rpcError.localizedDescription)
        }
    }

    private func project(withID id: String) throws -> T3ProjectShell {
        guard let project = shell?.projects.first(where: { $0.id == id }) else {
            throw T3SessionError.protocolFailure(
                String(localized: "The selected T3 project is no longer available.")
            )
        }
        return project
    }

    private func normalizedProjectPath(
        _ input: String,
        allowsEmpty: Bool
    ) throws -> String {
        guard !input.contains("\0"), !input.hasPrefix("/"), input.count <= 512 else {
            throw T3SessionError.protocolFailure(
                String(localized: "The requested file path is outside the T3 project.")
            )
        }
        let components =
            input
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { $0 != "." }
        guard !components.contains("..") else {
            throw T3SessionError.protocolFailure(
                String(localized: "The requested file path is outside the T3 project.")
            )
        }
        let normalized = components.joined(separator: "/")
        guard allowsEmpty || !normalized.isEmpty else {
            throw T3SessionError.protocolFailure(
                String(localized: "Select a file inside the T3 project.")
            )
        }
        return normalized
    }

    private func createTask(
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
        providerInstanceID: String?,
        providerOptions: [String: CodingHarnessOptionValue]
    ) async throws -> JSONValue {
        guard let shell,
            let project = shell.projects.first(where: { $0.id == projectID })
        else {
            throw T3SessionError.protocolFailure(
                String(localized: "The selected T3 project is no longer available.")
            )
        }
        let baseSelection = try await modelSelection(
            projectID: projectID,
            requestedModel: model,
            requestedProviderInstanceID: providerInstanceID
        )
        let includesLegacyCodexOptions =
            providerCatalog?.providers.first {
                $0.instanceId == baseSelection.instanceId
            }?.driver == "codex"
        let selection = T3ModelAdapter.modelSelectionObject(
            base: baseSelection,
            requestedModel: model,
            reasoningEffort: reasoningEffort,
            serviceTier: serviceTier,
            providerOptions: providerOptions.mapValues(\.jsonValue),
            includeLegacyCodexOptions: includesLegacyCodexOptions
        )
        let threadID = draftThreadIDsByProject[projectID] ?? identifier()
        let createdAt = timestamp()
        let runtimeMode = T3ModelAdapter.runtimeMode(
            sandboxMode: sandboxMode,
            approvalPolicy: approvalPolicy
        )
        let compactPrompt =
            prompt
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let title =
            compactPrompt.isEmpty
            ? "New thread"
            : String(compactPrompt.prefix(72))
        let uploadedAttachments = try T3ModelAdapter.uploadAttachments(attachments)
        if createWorktree {
            guard let baseBranch, !baseBranch.isEmpty else {
                throw T3SessionError.protocolFailure(
                    String(localized: "Select a base branch for the new T3 worktree.")
                )
            }
            let task = try await createTaskInWorktree(
                project: project,
                threadID: threadID,
                prompt: prompt,
                title: title,
                selection: selection,
                runtimeMode: runtimeMode,
                baseBranch: baseBranch,
                createdAt: createdAt,
                uploadedAttachments: uploadedAttachments,
                returnedSelection: baseSelection,
                requestedModel: model
            )
            if draftThreadIDsByProject[projectID] == threadID {
                draftThreadIDsByProject.removeValue(forKey: projectID)
            }
            return task
        }
        let createCommand = JSONValue.object([
            "type": .string("thread.create"),
            "commandId": .string(identifier()),
            "threadId": .string(threadID),
            "projectId": .string(projectID),
            "title": .string(title),
            "modelSelection": selection,
            "runtimeMode": .string(runtimeMode),
            "interactionMode": .string("default"),
            "branch": baseBranch.map(JSONValue.string) ?? .null,
            "worktreePath": .null,
            "createdAt": .string(createdAt),
        ])
        do {
            try await dispatch(createCommand)
        } catch {
            guard isAmbiguousDispatchFailure(error),
                try await recoverAcceptedThreadCreate(threadID: threadID)
            else {
                throw error
            }
        }
        if draftThreadIDsByProject[projectID] == threadID {
            draftThreadIDsByProject.removeValue(forKey: projectID)
        }
        let commandID = identifier()
        let messageID = identifier()
        let turnStartCommand = JSONValue.object([
            "type": .string("thread.turn.start"),
            "commandId": .string(commandID),
            "threadId": .string(threadID),
            "message": .object([
                "messageId": .string(messageID),
                "role": .string("user"),
                "text": .string(prompt),
                "attachments": uploadedAttachments,
            ]),
            "modelSelection": selection,
            "titleSeed": .string(title),
            "runtimeMode": .string(runtimeMode),
            "interactionMode": .string("default"),
            "createdAt": .string(createdAt),
        ])
        do {
            try await dispatch(turnStartCommand)
        } catch {
            // Stock T3's atomic bootstrap wrapper is WebSocket-only. Compensate
            // only when T3 definitively rejected the second command. A lost
            // response may hide an accepted, already-running turn.
            if isDefinitiveTurnStartRejection(error) {
                try await dispatchBestEffort(
                    .object([
                        "type": .string("thread.archive"),
                        "commandId": .string(identifier()),
                        "threadId": .string(threadID),
                    ]))
                try await refreshShellBestEffort()
            } else if isAmbiguousDispatchFailure(error),
                let recovered = try await recoverAcceptedTurnStart(
                    threadID: threadID,
                    messageID: messageID,
                    project: project
                )
            {
                return recovered
            } else if isAmbiguousDispatchFailure(error) {
                // Keep an unverifiable partial thread visible so a retry cannot
                // silently duplicate work behind an archived running thread.
                try await refreshShellBestEffort()
            }
            throw error
        }
        try await refreshShellBestEffort()
        try requireCurrentSession()
        if let refreshedShell = self.shell,
            let thread = refreshedShell.threads.first(where: { $0.id == threadID })
        {
            return T3ModelAdapter.task(thread, project: project)
        }
        var returnedSelection = baseSelection
        returnedSelection.model = model ?? baseSelection.model
        let pendingThread = T3ThreadShell(
            id: threadID,
            projectId: projectID,
            title: title,
            modelSelection: returnedSelection,
            runtimeMode: runtimeMode,
            interactionMode: "default",
            branch: baseBranch,
            worktreePath: nil,
            latestTurn: nil,
            createdAt: createdAt,
            updatedAt: createdAt,
            archivedAt: nil,
            session: T3Session(status: "starting", activeTurnId: nil, lastError: nil),
            latestUserMessageAt: createdAt,
            hasPendingApprovals: false,
            hasPendingUserInput: false,
            hasActionableProposedPlan: false
        )
        return T3ModelAdapter.task(pendingThread, project: project)
    }

    private func createTaskInWorktree(
        project: T3ProjectShell,
        threadID: String,
        prompt: String,
        title: String,
        selection: JSONValue,
        runtimeMode: String,
        baseBranch: String,
        createdAt: String,
        uploadedAttachments: JSONValue,
        returnedSelection: T3ModelSelection,
        requestedModel: String?
    ) async throws -> JSONValue {
        let commandID = identifier()
        let messageID = identifier()
        let branchToken = identifier()
            .lowercased()
            .filter { $0.isHexDigit }
            .prefix(8)
        let worktreeBranch = "t3code/\(branchToken)"
        let command: JSONValue = .object([
            "type": .string("thread.turn.start"),
            "commandId": .string(commandID),
            "threadId": .string(threadID),
            "message": .object([
                "messageId": .string(messageID),
                "role": .string("user"),
                "text": .string(prompt),
                "attachments": uploadedAttachments,
            ]),
            "modelSelection": selection,
            "titleSeed": .string(title),
            "runtimeMode": .string(runtimeMode),
            "interactionMode": .string("default"),
            "bootstrap": .object([
                "createThread": .object([
                    "projectId": .string(project.id),
                    "title": .string(title),
                    "modelSelection": selection,
                    "runtimeMode": .string(runtimeMode),
                    "interactionMode": .string("default"),
                    "branch": .string(baseBranch),
                    "worktreePath": .null,
                    "createdAt": .string(createdAt),
                ]),
                "prepareWorktree": .object([
                    "projectCwd": .string(project.workspaceRoot),
                    "baseBranch": .string(baseBranch),
                    "branch": .string(worktreeBranch),
                ]),
                "runSetupScript": .bool(true),
            ]),
            "createdAt": .string(createdAt),
        ])
        let dispatched = try await rpcRequest(
            tag: "orchestration.dispatchCommand",
            payload: command
        ).decode(T3DispatchResult.self)
        projectionSequenceFloor = max(projectionSequenceFloor, dispatched.sequence)
        try await refreshShellBestEffort()
        try requireCurrentSession()
        if let refreshed = shell?.threads.first(where: { $0.id == threadID }) {
            await activateThread(threadID)
            return T3ModelAdapter.task(refreshed, project: project)
        }
        if let detail = try await loadThreadBestEffort(threadID, makeActive: true) {
            return T3ModelAdapter.task(detail.thread, project: project)
        }

        var pendingSelection = returnedSelection
        pendingSelection.model = requestedModel ?? returnedSelection.model
        let pendingThread = T3ThreadShell(
            id: threadID,
            projectId: project.id,
            title: title,
            modelSelection: pendingSelection,
            runtimeMode: runtimeMode,
            interactionMode: "default",
            branch: worktreeBranch,
            worktreePath: nil,
            latestTurn: nil,
            createdAt: createdAt,
            updatedAt: createdAt,
            archivedAt: nil,
            session: T3Session(status: "starting", activeTurnId: nil, lastError: nil),
            latestUserMessageAt: createdAt,
            hasPendingApprovals: false,
            hasPendingUserInput: false,
            hasActionableProposedPlan: false
        )
        return T3ModelAdapter.task(pendingThread, project: project)
    }

    private func recoverAcceptedThreadCreate(threadID: String) async throws -> Bool {
        do {
            _ = try await fetchThread(threadID)
            return true
        } catch {
            try rethrowSessionInvalidation(error)
        }
        do {
            try await refreshShell()
        } catch {
            try rethrowSessionInvalidation(error)
        }
        return shell?.threads.contains(where: { $0.id == threadID }) == true
    }

    private func recoverAcceptedTurnStart(
        threadID: String,
        messageID: String,
        project: T3ProjectShell
    ) async throws -> JSONValue? {
        do {
            let detail = try await fetchThread(threadID)
            if detail.thread.messages?.contains(where: { $0.id == messageID }) == true {
                do {
                    try await refreshShell()
                } catch {
                    try rethrowSessionInvalidation(error)
                }
                return T3ModelAdapter.task(detail.thread, project: project)
            }
        } catch {
            try rethrowSessionInvalidation(error)
        }
        do {
            try await refreshShell()
        } catch {
            try rethrowSessionInvalidation(error)
        }
        guard let thread = shell?.threads.first(where: { $0.id == threadID }),
            thread.latestTurn != nil
                || thread.session?.status == "starting"
                || thread.session?.status == "running"
        else {
            return nil
        }
        return T3ModelAdapter.task(thread, project: project)
    }

    private func isDefinitiveTurnStartRejection(_ error: any Error) -> Bool {
        guard let failure = error as? T3HTTPFailure else { return false }
        return (400..<500).contains(failure.statusCode)
            && failure.statusCode != 408
    }

    private func isAmbiguousDispatchFailure(_ error: any Error) -> Bool {
        if let urlError = error as? URLError {
            return urlError.code != .cancelled
        }
        if let failure = error as? T3HTTPFailure {
            return failure.statusCode == 408 || failure.statusCode >= 500
        }
        if case .protocolFailure = error as? T3SessionError {
            return true
        }
        return false
    }

    private func sendMessage(
        taskID: String,
        text: String,
        model: String?,
        reasoningEffort: ReasoningEffort?,
        serviceTier: String?,
        sandboxMode: SandboxMode?,
        approvalPolicy: CodexApprovalPolicy?,
        attachments: [T3Attachment],
        planAction: T3PlanAction?,
        providerOptions: [String: CodingHarnessOptionValue]
    ) async throws -> JSONValue {
        guard let shell,
            let thread = shell.threads.first(where: { $0.id == taskID })
        else {
            throw T3SessionError.protocolFailure(
                String(localized: "The selected T3 task is no longer available.")
            )
        }
        let validatedPlan: T3ProposedPlan?
        let freshPlanDetail: T3ThreadDetailSnapshot?
        if let planAction {
            let detail = reconcileRuntimeMode(in: try await fetchThread(taskID))
            guard T3ModelAdapter.isPlanFollowUpContext(detail.thread),
                let plan = T3ModelAdapter.latestProposedPlan(in: detail.thread),
                plan.id == planAction.planID
            else {
                throw T3SessionError.protocolFailure(
                    String(localized: "This is no longer the active T3 plan.")
                )
            }
            guard plan.implementedAt == nil else {
                throw T3SessionError.protocolFailure(
                    String(localized: "This plan has already been implemented.")
                )
            }
            validatedPlan = plan
            freshPlanDetail = detail
            if activeThreadID == taskID {
                applyThreadDetail(detail, publishingChanges: true)
            }
        } else {
            validatedPlan = nil
            freshPlanDetail = nil
        }
        let baseSelection = try await modelSelection(
            projectID: thread.projectId,
            requestedModel: model,
            preferred: thread.modelSelection
        )
        let runtimeMode = T3ModelAdapter.runtimeMode(
            sandboxMode: sandboxMode,
            approvalPolicy: approvalPolicy
        )
        let previousTurnIDs = Set(
            [
                thread.session?.activeTurnId,
                thread.latestTurn?.turnId,
            ].compactMap { $0 })
        let projectedInteractionMode =
            freshPlanDetail?.thread.interactionMode
            ?? threadDetails[taskID].flatMap { detail in
                guard detail.snapshotSequence >= shell.snapshotSequence else {
                    return nil
                }
                return detail.thread.interactionMode
            } ?? thread.interactionMode ?? "default"
        let interactionMode = planAction?.interactionMode ?? projectedInteractionMode
        // T3 evaluates the persisted thread mode, not the mode repeated on
        // `thread.turn.start`. Persist the user's current choice before every
        // existing-thread turn so another client cannot leave us running with
        // a stale, broader server-side mode.
        let runtimeModeCommand = JSONValue.object([
            "type": .string("thread.runtime-mode.set"),
            "commandId": .string(identifier()),
            "threadId": .string(taskID),
            "runtimeMode": .string(runtimeMode),
            "createdAt": .string(timestamp()),
        ])
        let runtimeModeResult = try await dispatchIdempotentSetting(runtimeModeCommand)
        cacheRuntimeMode(
            runtimeMode,
            taskID: taskID,
            dispatchSequence: runtimeModeResult.sequence
        )
        if planAction != nil || projectedInteractionMode != interactionMode {
            let interactionModeCommand = JSONValue.object([
                "type": .string("thread.interaction-mode.set"),
                "commandId": .string(identifier()),
                "threadId": .string(taskID),
                "interactionMode": .string(interactionMode),
                "createdAt": .string(timestamp()),
            ])
            let result = try await dispatchIdempotentSetting(interactionModeCommand)
            cacheInteractionMode(
                interactionMode,
                taskID: taskID,
                dispatchSequence: result.sequence
            )
        }
        await activateThread(taskID)
        let commandID = identifier()
        let messageID = identifier()
        let outgoingText: String
        if let planAction, planAction.includesSourceProposedPlan {
            guard
                let planMarkdown = validatedPlan?.planMarkdown
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                !planMarkdown.isEmpty
            else {
                throw T3SessionError.protocolFailure(
                    String(localized: "This T3 plan has no implementation steps.")
                )
            }
            outgoingText = "PLEASE IMPLEMENT THIS PLAN:\n\(planMarkdown)"
        } else {
            outgoingText = text
        }
        var turnStartFields: [String: JSONValue] = [
            "type": .string("thread.turn.start"),
            "commandId": .string(commandID),
            "threadId": .string(taskID),
            "message": .object([
                "messageId": .string(messageID),
                "role": .string("user"),
                "text": .string(outgoingText),
                "attachments": try T3ModelAdapter.uploadAttachments(attachments),
            ]),
            "modelSelection": T3ModelAdapter.modelSelectionObject(
                base: baseSelection,
                requestedModel: model,
                reasoningEffort: reasoningEffort,
                serviceTier: serviceTier,
                providerOptions: providerOptions.mapValues(\.jsonValue),
                includeLegacyCodexOptions: providerCatalog?.providers.first {
                    $0.instanceId == baseSelection.instanceId
                }?.driver == "codex"
            ),
            "runtimeMode": .string(runtimeMode),
            "interactionMode": .string(interactionMode),
            "createdAt": .string(timestamp()),
        ]
        if let planAction, planAction.includesSourceProposedPlan {
            turnStartFields["sourceProposedPlan"] = .object([
                "threadId": .string(taskID),
                "planId": .string(planAction.planID),
            ])
        }
        let turnStartCommand = JSONValue.object(turnStartFields)
        do {
            try await dispatch(turnStartCommand)
        } catch {
            guard isAmbiguousDispatchFailure(error),
                try await recoverAcceptedMessage(
                    threadID: taskID,
                    messageID: messageID
                )
            else {
                throw error
            }
        }
        try await refreshShellBestEffort()
        try requireCurrentSession()
        let detail = try await loadThreadBestEffort(taskID, makeActive: true)
        try requireCurrentSession()
        let turnID = [
            detail?.thread.session?.activeTurnId,
            detail?.thread.latestTurn?.turnId,
        ]
        .compactMap { $0 }
        .first(where: { !previousTurnIDs.contains($0) })
        return .object([
            "thread_id": .string(taskID),
            "turn_id": turnID.map(JSONValue.string) ?? .null,
            "status": .string("running"),
        ])
    }

    private func recoverAcceptedMessage(
        threadID: String,
        messageID: String
    ) async throws -> Bool {
        let detail: T3ThreadDetailSnapshot
        do {
            detail = try await fetchThread(threadID)
        } catch {
            try rethrowSessionInvalidation(error)
            return false
        }
        guard detail.thread.messages?.contains(where: { $0.id == messageID }) == true else {
            return false
        }
        applyThreadDetail(
            reconcileRuntimeMode(in: detail),
            publishingChanges: true
        )
        return true
    }

    private func rethrowSessionInvalidation(_ error: any Error) throws {
        guard let remote = error as? T3SessionError,
            remote == .notPaired || remote == .cancelled
        else {
            return
        }
        throw remote
    }

    private func dispatchBestEffort(_ command: JSONValue) async throws {
        do {
            _ = try await dispatch(command)
        } catch {
            try rethrowSessionInvalidation(error)
        }
    }

    private func dispatchIdempotentSetting(
        _ command: JSONValue
    ) async throws -> T3DispatchResult {
        do {
            return try await dispatch(command)
        } catch {
            guard isAmbiguousDispatchFailure(error) else {
                throw error
            }
            // T3 stores command receipts by command ID, so replaying this exact
            // setting command is safe even if the first response was lost.
            return try await dispatch(command)
        }
    }

    private func refreshShellBestEffort() async throws {
        do {
            try await refreshShell()
        } catch {
            try rethrowSessionInvalidation(error)
        }
    }

    private func loadThreadBestEffort(
        _ id: String,
        makeActive: Bool
    ) async throws -> T3ThreadDetailSnapshot? {
        do {
            return try await loadThread(id, makeActive: makeActive)
        } catch {
            try rethrowSessionInvalidation(error)
            return nil
        }
    }

    private func archiveTask(taskID: String, archived: Bool) async throws -> JSONValue {
        guard let cachedShell = shell else {
            throw T3SessionError.notConnected
        }
        var sourceShell = cachedShell
        var cachedThread =
            cachedShell.threads.first(where: { $0.id == taskID })
            ?? archivedThreadSummaries[taskID]
        if cachedThread == nil {
            _ = try await loadFullSnapshot()
            sourceShell = shellMergingArchivedSummaries(cachedShell)
            cachedThread = sourceShell.threads.first(where: { $0.id == taskID })
        }
        guard let cachedThread else {
            throw T3SessionError.protocolFailure(
                String(localized: "The selected T3 task is no longer available.")
            )
        }
        try await dispatch(
            .object([
                "type": .string(archived ? "thread.archive" : "thread.unarchive"),
                "commandId": .string(identifier()),
                "threadId": .string(taskID),
            ]))
        try await refreshShellBestEffort()
        try requireCurrentSession()
        let latestShell = shell ?? cachedShell
        var returnedThread =
            latestShell.threads.first(where: { $0.id == taskID })
            ?? cachedThread
        returnedThread.archivedAt = archived ? timestamp() : nil
        returnedThread.updatedAt = timestamp()
        if archived {
            archivedThreadSummaries[taskID] = returnedThread
        } else {
            archivedThreadSummaries.removeValue(forKey: taskID)
        }
        let project =
            latestShell.projects.first { $0.id == returnedThread.projectId }
            ?? sourceShell.projects.first { $0.id == returnedThread.projectId }
        return T3ModelAdapter.task(returnedThread, project: project)
    }

    private func setTaskSettled(taskID: String, settled: Bool) async throws -> JSONValue {
        guard let cachedShell = shell else {
            throw T3SessionError.notConnected
        }
        var sourceShell = cachedShell
        var cachedThread = cachedShell.threads.first(where: { $0.id == taskID })
        if cachedThread == nil {
            _ = try await loadFullSnapshot()
            sourceShell = shell ?? cachedShell
            cachedThread = sourceShell.threads.first(where: { $0.id == taskID })
        }
        guard let cachedThread else {
            throw T3SessionError.protocolFailure(
                String(localized: "The selected T3 task is no longer available.")
            )
        }

        var command: [String: JSONValue] = [
            "type": .string(settled ? "thread.settle" : "thread.unsettle"),
            "commandId": .string(identifier()),
            "threadId": .string(taskID),
        ]
        if !settled {
            command["reason"] = .string("user")
        }
        try await dispatch(.object(command))
        try await refreshShellBestEffort()
        try requireCurrentSession()

        let latestShell = shell ?? sourceShell
        var returnedThread =
            latestShell.threads.first(where: { $0.id == taskID })
            ?? cachedThread
        let updatedAt = timestamp()
        returnedThread.settledOverride = settled ? "settled" : "active"
        returnedThread.settledAt =
            settled
            ? (returnedThread.settledAt ?? updatedAt)
            : nil
        returnedThread.updatedAt = updatedAt
        if var currentShell = shell,
            let index = currentShell.threads.firstIndex(where: { $0.id == taskID })
        {
            currentShell.threads[index] = returnedThread
            shell = currentShell
        }
        let project =
            latestShell.projects.first { $0.id == returnedThread.projectId }
            ?? sourceShell.projects.first { $0.id == returnedThread.projectId }
        return T3ModelAdapter.task(returnedThread, project: project)
    }

    private func resolveApproval(
        id: String,
        decision: ApprovalDecision
    ) async throws -> JSONValue {
        guard
            let source = threadDetails.values.first(where: { detail in
                T3ModelAdapter.pendingApprovals(in: detail.thread).contains { $0.id == id }
            }),
            let approval = T3ModelAdapter.pendingApprovals(in: source.thread)
                .first(where: { $0.id == id })
        else {
            throw T3SessionError.protocolFailure(
                String(localized: "The T3 approval is no longer pending.")
            )
        }
        let baselineActivityIDs = Set(source.thread.activities?.map(\.id) ?? [])
        let t3Decision: String =
            switch decision {
            case .allowOnce: "accept"
            case .allowForSession: "acceptForSession"
            case .deny: "decline"
            }
        let responseCommand = JSONValue.object([
            "type": .string("thread.approval.respond"),
            "commandId": .string(identifier()),
            "threadId": .string(approval.threadID),
            "requestId": .string(id),
            "decision": .string(t3Decision),
            "createdAt": .string(timestamp()),
        ])
        try await dispatchPendingResponse(responseCommand)
        try await awaitPendingRequestResolution(
            threadID: approval.threadID,
            requestID: id,
            requestKind: .approval,
            baselineActivityIDs: baselineActivityIDs
        )
        return .object(["resolved": .bool(true)])
    }

    private func resolveUserInput(
        taskID: String,
        requestID: String,
        answers: [String: UserInputAnswer]
    ) async throws -> JSONValue {
        guard let detail = threadDetails[taskID],
            let request = T3ModelAdapter.pendingUserInputs(in: detail.thread)
                .first(where: { $0.id == requestID }),
            let normalizedAnswers = request.normalizedAnswers(from: answers)
        else {
            throw T3SessionError.protocolFailure(
                String(localized: "The T3 input request is no longer pending or is incomplete.")
            )
        }
        let baselineActivityIDs = Set(detail.thread.activities?.map(\.id) ?? [])
        let responseCommand = JSONValue.object([
            "type": .string("thread.user-input.respond"),
            "commandId": .string(identifier()),
            "threadId": .string(taskID),
            "requestId": .string(requestID),
            "answers": .object(normalizedAnswers.mapValues(\.jsonValue)),
            "createdAt": .string(timestamp()),
        ])
        try await dispatchPendingResponse(responseCommand)
        try await awaitPendingRequestResolution(
            threadID: taskID,
            requestID: requestID,
            requestKind: .userInput,
            baselineActivityIDs: baselineActivityIDs
        )
        return .object(["resolved": .bool(true)])
    }

    /// T3 deduplicates command IDs. Reuse the exact response command after an
    /// ambiguous transport failure, then let the projected pending-request
    /// state decide whether the provider accepted it.
    private func dispatchPendingResponse(_ command: JSONValue) async throws {
        do {
            _ = try await dispatch(command)
        } catch {
            guard isAmbiguousDispatchFailure(error) else { throw error }
            do {
                _ = try await dispatch(command)
            } catch {
                guard isAmbiguousDispatchFailure(error) else { throw error }
                // A second lost response can still mean the command committed.
                // The caller always confirms this from the thread projection.
            }
        }
    }

    private enum PendingRequestKind {
        case approval
        case userInput

        var failureActivityKind: String {
            switch self {
            case .approval: "provider.approval.respond.failed"
            case .userInput: "provider.user-input.respond.failed"
            }
        }

        var timeoutMessage: String {
            switch self {
            case .approval:
                String(
                    localized:
                        "T3 accepted the decision but did not confirm it. The approval is still pending."
                )
            case .userInput:
                String(
                    localized:
                        "T3 accepted the answers but did not confirm them. The request is still pending."
                )
            }
        }
    }

    /// A dispatch acknowledgement only means T3 persisted the response command.
    /// The provider reactor resolves the request asynchronously, so keep the
    /// native card busy until the detail projection confirms success or failure.
    private func awaitPendingRequestResolution(
        threadID: String,
        requestID: String,
        requestKind: PendingRequestKind,
        baselineActivityIDs: Set<String>
    ) async throws {
        let maximumAttempts = 12
        for attempt in 0..<maximumAttempts {
            let refreshed = reconcileRuntimeMode(in: try await fetchThread(threadID))
            applyThreadDetail(refreshed, publishingChanges: true)

            let isPending: Bool =
                switch requestKind {
                case .approval:
                    T3ModelAdapter.pendingApprovals(in: refreshed.thread)
                        .contains { $0.id == requestID }
                case .userInput:
                    T3ModelAdapter.pendingUserInputs(in: refreshed.thread)
                        .contains { $0.id == requestID }
                }

            if let failure = refreshed.thread.activities?.last(where: { activity in
                guard !baselineActivityIDs.contains(activity.id),
                    activity.kind == requestKind.failureActivityKind,
                    case .object(let payload) = activity.payload
                else {
                    return false
                }
                return payload["requestId"]?.stringValue == requestID
            }) {
                let detail: String?
                if case .object(let payload) = failure.payload {
                    detail = payload["detail"]?.stringValue
                } else {
                    detail = nil
                }
                let trimmedDetail = detail?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw T3SessionError.protocolFailure(
                    trimmedDetail.flatMap { $0.isEmpty ? nil : $0 }
                        ?? failure.summary
                )
            }

            if !isPending { return }

            if attempt + 1 < maximumAttempts {
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        throw T3SessionError.protocolFailure(requestKind.timeoutMessage)
    }

    private func modelSelection(
        projectID: String,
        requestedModel: String?,
        preferred: T3ModelSelection? = nil,
        requestedProviderInstanceID: String? = nil
    ) async throws -> T3ModelSelection {
        guard let shell else { throw T3SessionError.notConnected }
        if let preferred {
            guard let requestedModel, requestedModel != preferred.model else {
                return preferred
            }
            if let requestedProviderInstanceID,
                requestedProviderInstanceID != preferred.instanceId
            {
                throw T3SessionError.protocolFailure(
                    String(
                        localized:
                            "This T3 task is bound to its current provider. Start a new task to use another model."
                    ))
            }
            let projectDefault = shell.projects
                .first { $0.id == projectID }?
                .defaultModelSelection
            let persistedSelections =
                ([projectDefault]
                + shell.threads
                .filter { $0.projectId == projectID }
                .map(\.modelSelection))
                .compactMap { $0 }
            if persistedSelections.contains(where: {
                $0.model == requestedModel && $0.instanceId != preferred.instanceId
            }) {
                throw T3SessionError.protocolFailure(
                    String(
                        localized:
                            "This T3 task is bound to its current provider. Start a new task to use another model."
                    ))
            }
            if providerCatalog == nil {
                _ = try await loadServerConfig()
            }
            if providerCatalog?.providers.first(where: {
                $0.instanceId == preferred.instanceId
            })?.requiresNewThreadForModelChange == true {
                throw T3SessionError.protocolFailure(
                    String(
                        localized:
                            "This T3 harness requires a new task to change models."
                    ))
            }
            let compatible = persistedSelections.first {
                $0.instanceId == preferred.instanceId
                    && $0.model == requestedModel
            }
            if let compatible { return compatible }
            if let provider = providerCatalog?.providers.first(where: {
                $0.instanceId == preferred.instanceId
                    && $0.enabled
                    && $0.availability != "unavailable"
            }), let model = provider.models.first(where: { $0.slug == requestedModel }) {
                return T3ModelAdapter.modelSelection(provider: provider, model: model)
            }
            throw T3SessionError.protocolFailure(
                String(
                    localized:
                        "This T3 task is bound to its current provider. Start a new task to use another model."
                ))
        }
        let candidates =
            [
                preferred,
                shell.projects.first {
                    $0.id == projectID
                }?.defaultModelSelection,
            ]
            + shell.threads
            .filter { $0.projectId == projectID }
            .map(\.modelSelection)
        if let requestedModel,
            let exact = candidates.compactMap({ $0 }).first(where: {
                $0.model == requestedModel
                    && (requestedProviderInstanceID == nil
                        || $0.instanceId == requestedProviderInstanceID)
            })
        {
            return exact
        }
        if requestedModel == nil,
            requestedProviderInstanceID == nil,
            let projectDefault = candidates.compactMap({ $0 }).first
        {
            return projectDefault
        }
        try await loadProviderCatalogBestEffort()
        if let liveSelection = liveModelSelection(
            requestedModel: requestedModel,
            requestedProviderInstanceID: requestedProviderInstanceID
        ) {
            return liveSelection
        }
        if requestedModel != nil || requestedProviderInstanceID != nil {
            throw T3SessionError.protocolFailure(
                String(localized: "The selected model is no longer available in this T3 project.")
            )
        }
        if let base = candidates.compactMap({ $0 }).first {
            return base
        }
        throw T3SessionError.protocolFailure(
            String(localized: "Configure a model for this project in T3 before starting a task.")
        )
    }

    private func loadProviderCatalogBestEffort() async throws {
        guard providerCatalog == nil else { return }
        do {
            _ = try await loadServerConfig()
        } catch let error as T3SessionError where error == .notPaired {
            throw error
        } catch is CancellationError {
            throw T3SessionError.cancelled
        } catch {
            // Existing persisted selections remain a safe fallback when a
            // host cannot expose its live provider catalog temporarily.
        }
    }

    private func liveModelSelection(
        requestedModel: String?,
        requestedProviderInstanceID: String?
    ) -> T3ModelSelection? {
        let providers = providerCatalog?.providers.filter(\.isPickerReady) ?? []
        let eligible =
            requestedProviderInstanceID.map { instanceID in
                providers.filter { $0.instanceId == instanceID }
            } ?? providers
        for provider in eligible {
            let model: T3ServerProviderModel?
            if let requestedModel {
                model = provider.models.first { $0.slug == requestedModel }
            } else {
                model =
                    provider.models.first { $0.isDefault == true }
                    ?? provider.models.first { !$0.isCustom }
                    ?? provider.models.first
            }
            if let model {
                return T3ModelAdapter.modelSelection(provider: provider, model: model)
            }
        }
        return nil
    }

    private func loadThread(
        _ id: String,
        makeActive: Bool
    ) async throws -> T3ThreadDetailSnapshot {
        // Record selection intent before yielding to the network. If rapid A→B
        // loads complete out of order, the later call remains the poll target.
        if makeActive {
            await activateThread(id)
        }
        let fetched = reconcileRuntimeMode(in: try await fetchThread(id))
        let loaded: T3ThreadDetailSnapshot
        if let cached = threadDetails[id],
            cached.snapshotSequence > fetched.snapshotSequence
        {
            loaded = cached
        } else {
            loaded = fetched
            threadsNeedingDetailRefresh.remove(id)
        }
        if activeThreadID == id {
            applyThreadDetail(loaded, publishingChanges: true)
        }
        return loaded
    }

    private func fetchThread(_ id: String) async throws -> T3ThreadDetailSnapshot {
        let maximumAttempts = 2
        for attempt in 0..<maximumAttempts {
            let loaded = try await fetchThreadResponse(id)
            guard loaded.snapshotSequence >= projectionSequenceFloor else {
                threadsNeedingDetailRefresh.insert(id)
                if let cached = threadDetails[id],
                    cached.snapshotSequence >= projectionSequenceFloor
                {
                    return cached
                }
                if attempt + 1 < maximumAttempts {
                    continue
                }
                throw T3SessionError.protocolFailure(
                    String(localized: "T3 returned a stale thread projection.")
                )
            }
            projectionSequenceFloor = max(
                projectionSequenceFloor,
                loaded.snapshotSequence
            )
            return loaded
        }
        throw T3SessionError.protocolFailure(
            String(localized: "T3 returned a stale thread projection.")
        )
    }

    private func fetchThreadResponse(
        _ id: String
    ) async throws -> T3ThreadDetailSnapshot {
        if let inFlight = inFlightThreadLoads[id] {
            do {
                let loaded = try await inFlight.task.value
                if inFlightThreadLoads[id]?.token == inFlight.token {
                    inFlightThreadLoads.removeValue(forKey: id)
                }
                return loaded
            } catch {
                if inFlightThreadLoads[id]?.token == inFlight.token {
                    inFlightThreadLoads.removeValue(forKey: id)
                }
                throw error
            }
        }
        let token = UUID()
        let task = Task<T3ThreadDetailSnapshot, any Error> { [weak self] in
            guard let self else { throw T3SessionError.cancelled }
            return try await self.get(path: ["api", "orchestration", "threads", id])
        }
        inFlightThreadLoads[id] = T3InFlightThreadLoad(token: token, task: task)
        do {
            let loaded = try await task.value
            if inFlightThreadLoads[id]?.token == token {
                inFlightThreadLoads.removeValue(forKey: id)
            }
            return loaded
        } catch {
            if inFlightThreadLoads[id]?.token == token {
                inFlightThreadLoads.removeValue(forKey: id)
            }
            throw error
        }
    }

    private func loadFullSnapshot() async throws -> T3ReadModelSnapshot {
        var loaded: T3ReadModelSnapshot = try await get(
            path: ["api", "orchestration", "snapshot"]
        )
        projectionSequenceFloor = max(
            projectionSequenceFloor,
            loaded.snapshotSequence
        )
        loaded = reconcileRuntimeModes(in: loaded)
        cacheArchivedSummaries(from: loaded.shellSnapshot)
        return loaded
    }

    private func cacheArchivedSummaries(from fullShell: T3ShellSnapshot) {
        let activeIDs = Set(shell?.threads.map(\.id) ?? [])
        archivedThreadSummaries = Dictionary(
            uniqueKeysWithValues:
                fullShell.threads.compactMap { thread in
                    guard thread.archivedAt != nil, !activeIDs.contains(thread.id) else {
                        return nil
                    }
                    return (thread.id, thread)
                }
        )
    }

    private func shellMergingArchivedSummaries(
        _ activeShell: T3ShellSnapshot
    ) -> T3ShellSnapshot {
        var merged = activeShell
        let activeIDs = Set(activeShell.threads.map(\.id))
        let projectIDs = Set(activeShell.projects.map(\.id))
        let archived = archivedThreadSummaries.values
            .filter {
                $0.archivedAt != nil
                    && !activeIDs.contains($0.id)
                    && projectIDs.contains($0.projectId)
            }
            .sorted {
                let left = $0.updatedAt ?? $0.createdAt ?? ""
                let right = $1.updatedAt ?? $1.createdAt ?? ""
                if left != right { return left > right }
                return $0.id < $1.id
            }
        merged.threads.append(contentsOf: archived)
        return merged
    }

    private func refreshShell() async throws {
        let loaded: T3ShellSnapshot = try await get(path: ["api", "orchestration", "shell"])
        applyShell(loaded, publishingChanges: true)
    }

    @discardableResult
    private func dispatch(_ command: JSONValue) async throws -> T3DispatchResult {
        do {
            return try await request(
                method: "POST",
                path: ["api", "orchestration", "dispatch"],
                body: command
            )
        } catch let error as URLError where error.code != .cancelled {
            return try await request(
                method: "POST",
                path: ["api", "orchestration", "dispatch"],
                body: command
            )
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        guard let pollInterval else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: pollInterval)
                } catch {
                    return
                }
                await self?.pollOnce()
            }
        }
    }

    private func pollOnce() async {
        let generation = sessionGeneration
        let requestEpoch = self.requestEpoch
        await T3SessionRequestContext.$generation.withValue(generation) {
            await T3SessionRequestContext.$requestEpoch.withValue(requestEpoch) {
                await self.pollCurrentSession(
                    generation: generation,
                    requestEpoch: requestEpoch
                )
            }
        }
    }

    private func pollCurrentSession(
        generation: UInt64,
        requestEpoch: UInt64
    ) async {
        guard pollingGeneration != generation,
            wantsConnection, networkAvailable, applicationActive,
            let profile, credential != nil,
            isCurrentRequestContext(
                generation,
                requestEpoch: requestEpoch,
                profileID: profile.id
            )
        else { return }
        pollingGeneration = generation
        defer {
            if pollingGeneration == generation {
                pollingGeneration = nil
            }
        }
        do {
            let priorActiveThread = activeThreadID.flatMap { activeThreadID in
                shell?.threads.first { $0.id == activeThreadID }
            }
            let loaded: T3ShellSnapshot = try await get(path: ["api", "orchestration", "shell"])
            guard
                isCurrentRequestContext(
                    generation,
                    requestEpoch: requestEpoch,
                    profileID: profile.id
                ),
                networkAvailable
            else {
                if isCurrentRequestContext(
                    generation,
                    requestEpoch: requestEpoch,
                    profileID: profile.id
                ) {
                    setPhase(.offline)
                }
                return
            }
            guard networkAvailable else {
                setPhase(.offline)
                return
            }
            applyShell(loaded, publishingChanges: true)
            if let activeThreadID,
                let currentActiveThread = shell?.threads.first(where: {
                    $0.id == activeThreadID
                })
            {
                let needsLiveProjection =
                    currentActiveThread.session?.status == "starting"
                    || currentActiveThread.session?.status == "running"
                    || currentActiveThread.latestTurn?.state == "running"
                    || currentActiveThread.hasPendingApprovals == true
                    || currentActiveThread.hasPendingUserInput == true
                let shouldRefreshDetail =
                    threadDetails[activeThreadID] == nil
                    || priorActiveThread != currentActiveThread
                    || needsLiveProjection
                    || threadsNeedingDetailRefresh.contains(activeThreadID)
                if shouldRefreshDetail {
                    do {
                        let detail = try await fetchThread(activeThreadID)
                        guard
                            isCurrentRequestContext(
                                generation,
                                requestEpoch: requestEpoch,
                                profileID: profile.id
                            ),
                            networkAvailable
                        else {
                            if isCurrentRequestContext(
                                generation,
                                requestEpoch: requestEpoch,
                                profileID: profile.id
                            ) {
                                setPhase(.offline)
                            }
                            return
                        }
                        let cachedSequence =
                            threadDetails[activeThreadID]?.snapshotSequence ?? 0
                        if detail.snapshotSequence >= cachedSequence {
                            threadsNeedingDetailRefresh.remove(activeThreadID)
                        }
                        let reconciled = reconcileRuntimeMode(in: detail)
                        applyThreadDetail(reconciled, publishingChanges: true)
                    } catch {
                        guard
                            isCurrentRequestContext(
                                generation,
                                requestEpoch: requestEpoch,
                                profileID: profile.id
                            )
                        else {
                            return
                        }
                        if (error as? T3SessionError) == .notPaired {
                            return
                        }
                        threadsNeedingDetailRefresh.insert(activeThreadID)
                    }
                }
            }
            guard
                isCurrentRequestContext(
                    generation,
                    requestEpoch: requestEpoch,
                    profileID: profile.id
                ),
                networkAvailable, wantsConnection
            else {
                if isCurrentRequestContext(
                    generation,
                    requestEpoch: requestEpoch,
                    profileID: profile.id
                ),
                    !networkAvailable
                {
                    setPhase(.offline)
                }
                return
            }
            guard networkAvailable else {
                setPhase(.offline)
                return
            }
            if !phase.isOnline {
                setPhase(.connected)
                publishConnectionReady(profile: profile)
            }
            await restoreTerminalSubscriptions()
            await restoreThreadSubscriptionIfNeeded()
        } catch {
            guard
                isCurrentRequestContext(
                    generation,
                    requestEpoch: requestEpoch,
                    profileID: profile.id
                )
            else {
                return
            }
            guard networkAvailable else {
                setPhase(.offline)
                return
            }
            let mapped = mapConnectionError(error)
            if mapped == .notPaired || mapped == .environmentMismatch {
                wantsConnection = false
                setPhase(.blocked(message: mapped.localizedDescription, recovery: .pair))
                pollTask?.cancel()
            } else {
                setPhase(.reconnecting(attempt: 1))
            }
        }
    }

    private func activateThread(_ id: String) async {
        guard activeThreadID != id || threadDetails.keys.contains(where: { $0 != id }) else {
            await restoreThreadSubscriptionIfNeeded()
            return
        }
        let removed = threadDetails.filter { $0.key != id }.map(\.value)
        activeThreadID = id
        threadDetails = threadDetails[id].map { [id: $0] } ?? [:]
        threadsNeedingDetailRefresh =
            threadsNeedingDetailRefresh
            .intersection([id])

        var removedPendingState = false
        for detail in removed {
            for approval in T3ModelAdapter.pendingApprovals(in: detail.thread) {
                removedPendingState = true
                publish(.approvalRemoved(id: approval.id))
            }
            for request in T3ModelAdapter.pendingUserInputs(in: detail.thread) {
                removedPendingState = true
                publish(.userInputRemoved(id: request.id))
            }
        }
        if removedPendingState,
            let shell,
            let tasks = try? T3WorkspaceAdapter.decodeTasks(T3ModelAdapter.tasks(shell))
        {
            // Removal events clear detail-only request cards. Re-publishing the
            // shell tasks keeps their aggregate waiting/running state honest.
            publish(.tasks(tasks))
        }
        await replaceThreadSubscription(for: id)
    }

    private func replaceThreadSubscription(for threadID: String) async {
        if threadSubscription?.threadID != threadID {
            await cancelThreadSubscription()
        }
        await restoreThreadSubscriptionIfNeeded()
    }

    private func restoreThreadSubscriptionIfNeeded() async {
        guard threadSubscription?.requestID == nil,
            !threadSubscriptionIsRestoring,
            wantsConnection,
            networkAvailable,
            applicationActive,
            phase.isOnline,
            providerCatalog != nil,
            let threadID = activeThreadID,
            let profile,
            let credential
        else { return }
        threadSubscriptionIsRestoring = true
        defer { threadSubscriptionIsRestoring = false }

        let attachmentID = UUID()
        threadSubscription = T3ThreadSubscription(
            threadID: threadID,
            requestID: nil,
            attachmentID: attachmentID
        )
        var payload: [String: JSONValue] = ["threadId": .string(threadID)]
        if let sequence = threadDetails[threadID]?.snapshotSequence {
            payload["afterSequence"] = .number(Double(sequence))
        }

        do {
            try await rpcClient.connect(
                baseURL: profile.baseURL,
                bearerToken: credential.accessToken
            )
            let requestID = try await rpcClient.subscribe(
                tag: "orchestration.subscribeThread",
                payload: .object(payload),
                onValue: { [weak self] value in
                    await self?.receiveThreadSubscriptionValue(
                        value,
                        threadID: threadID,
                        attachmentID: attachmentID
                    )
                },
                onTermination: { [weak self] error in
                    await self?.threadSubscriptionEnded(
                        threadID: threadID,
                        attachmentID: attachmentID,
                        error: error
                    )
                }
            )
            guard var current = threadSubscription,
                current.threadID == threadID,
                current.attachmentID == attachmentID,
                current.requestID == nil,
                activeThreadID == threadID
            else {
                await rpcClient.cancelSubscription(requestID)
                return
            }
            current.requestID = requestID
            threadSubscription = current
        } catch {
            if threadSubscription?.attachmentID == attachmentID {
                threadSubscription = nil
            }
            // The HTTP projection poll remains the recovery path for older or
            // temporarily unavailable authenticated thread streams.
        }
    }

    private func cancelThreadSubscription() async {
        let requestID = threadSubscription?.requestID
        threadSubscription = nil
        threadSubscriptionRefreshPending = false
        threadSubscriptionRefreshTask?.cancel()
        threadSubscriptionRefreshTask = nil
        if let requestID {
            await rpcClient.cancelSubscription(requestID)
        }
    }

    private func receiveThreadSubscriptionValue(
        _ value: JSONValue,
        threadID: String,
        attachmentID: UUID
    ) async {
        guard activeThreadID == threadID,
            threadSubscription?.threadID == threadID,
            threadSubscription?.attachmentID == attachmentID
        else { return }

        if value["kind"]?.stringValue == "snapshot",
            let encodedSnapshot = value["snapshot"],
            let snapshot = try? encodedSnapshot.decode(T3ThreadDetailSnapshot.self),
            snapshot.thread.id == threadID
        {
            let reconciled = reconcileRuntimeMode(in: snapshot)
            threadsNeedingDetailRefresh.remove(threadID)
            applyThreadDetail(reconciled, publishingChanges: true)
            return
        }

        if value["kind"]?.stringValue == "synchronized" { return }
        guard value["kind"]?.stringValue == "event",
            let event = value["event"],
            let current = threadDetails[threadID]
        else {
            threadsNeedingDetailRefresh.insert(threadID)
            scheduleSubscribedThreadRefresh(
                threadID: threadID,
                attachmentID: attachmentID
            )
            return
        }

        switch T3ThreadEventReducer.reduce(event, into: current) {
        case .updated(let updated):
            threadsNeedingDetailRefresh.remove(threadID)
            applyThreadDetail(
                reconcileRuntimeMode(in: updated),
                publishingChanges: true
            )
        case .deleted(let sequence):
            projectionSequenceFloor = max(projectionSequenceFloor, sequence)
            threadDetails.removeValue(forKey: threadID)
            threadsNeedingDetailRefresh.remove(threadID)
            do {
                try await refreshShellBestEffort()
            } catch {
                threadsNeedingDetailRefresh.insert(threadID)
            }
        case .unchanged:
            break
        case .requiresSnapshot:
            threadsNeedingDetailRefresh.insert(threadID)
            scheduleSubscribedThreadRefresh(
                threadID: threadID,
                attachmentID: attachmentID
            )
        }
    }

    private func scheduleSubscribedThreadRefresh(
        threadID: String,
        attachmentID: UUID
    ) {
        threadSubscriptionRefreshPending = true
        guard threadSubscriptionRefreshTask == nil else { return }
        threadSubscriptionRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return
            }
            await self?.refreshSubscribedThread(
                threadID: threadID,
                attachmentID: attachmentID
            )
        }
    }

    private func refreshSubscribedThread(
        threadID: String,
        attachmentID: UUID
    ) async {
        guard activeThreadID == threadID,
            threadSubscription?.threadID == threadID,
            threadSubscription?.attachmentID == attachmentID
        else {
            threadSubscriptionRefreshTask = nil
            threadSubscriptionRefreshPending = false
            return
        }
        threadSubscriptionRefreshPending = false
        do {
            let detail = reconcileRuntimeMode(in: try await fetchThread(threadID))
            applyThreadDetail(detail, publishingChanges: true)
            threadsNeedingDetailRefresh.remove(threadID)
        } catch {
            threadsNeedingDetailRefresh.insert(threadID)
        }
        threadSubscriptionRefreshTask = nil
        if threadSubscriptionRefreshPending {
            scheduleSubscribedThreadRefresh(
                threadID: threadID,
                attachmentID: attachmentID
            )
        }
    }

    private func threadSubscriptionEnded(
        threadID: String,
        attachmentID: UUID,
        error: T3RPCError?
    ) async {
        guard threadSubscription?.threadID == threadID,
            threadSubscription?.attachmentID == attachmentID
        else { return }
        threadSubscription = nil
        threadSubscriptionRefreshPending = false
        threadSubscriptionRefreshTask?.cancel()
        threadSubscriptionRefreshTask = nil
        guard error != nil,
            wantsConnection,
            networkAvailable,
            applicationActive,
            phase.isOnline,
            activeThreadID == threadID
        else { return }
        // Avoid a reconnect spin if the transport briefly interrupts WebSocket RPC.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            await self?.restoreThreadSubscriptionIfNeeded()
        }
    }

    private func cacheRuntimeMode(
        _ runtimeMode: String,
        taskID: String,
        dispatchSequence: Int
    ) {
        pendingRuntimeModes[taskID] = T3PendingRuntimeMode(
            value: runtimeMode,
            dispatchSequence: dispatchSequence
        )
        if let index = shell?.threads.firstIndex(where: { $0.id == taskID }) {
            shell?.threads[index].runtimeMode = runtimeMode
        }
        if threadDetails[taskID] != nil {
            threadDetails[taskID]?.thread.runtimeMode = runtimeMode
        }
        if archivedThreadSummaries[taskID] != nil {
            archivedThreadSummaries[taskID]?.runtimeMode = runtimeMode
        }
    }

    private func cacheInteractionMode(
        _ interactionMode: String,
        taskID: String,
        dispatchSequence: Int
    ) {
        pendingInteractionModes[taskID] = T3PendingInteractionMode(
            value: interactionMode,
            dispatchSequence: dispatchSequence
        )
        if let index = shell?.threads.firstIndex(where: { $0.id == taskID }) {
            shell?.threads[index].interactionMode = interactionMode
        }
        if threadDetails[taskID] != nil {
            threadDetails[taskID]?.thread.interactionMode = interactionMode
        }
        if archivedThreadSummaries[taskID] != nil {
            archivedThreadSummaries[taskID]?.interactionMode = interactionMode
        }
    }

    private func reconcileRuntimeModes(
        in updated: T3ShellSnapshot
    ) -> T3ShellSnapshot {
        var reconciled = updated
        for (threadID, pending) in Array(pendingRuntimeModes) {
            guard let index = reconciled.threads.firstIndex(where: { $0.id == threadID }) else {
                if reconciled.snapshotSequence >= pending.dispatchSequence {
                    pendingRuntimeModes.removeValue(forKey: threadID)
                }
                continue
            }
            if reconciled.snapshotSequence >= pending.dispatchSequence {
                pendingRuntimeModes.removeValue(forKey: threadID)
            } else {
                reconciled.threads[index].runtimeMode = pending.value
            }
        }
        for (threadID, pending) in Array(pendingInteractionModes) {
            guard let index = reconciled.threads.firstIndex(where: { $0.id == threadID }) else {
                if reconciled.snapshotSequence >= pending.dispatchSequence {
                    pendingInteractionModes.removeValue(forKey: threadID)
                }
                continue
            }
            if reconciled.snapshotSequence >= pending.dispatchSequence {
                pendingInteractionModes.removeValue(forKey: threadID)
            } else {
                reconciled.threads[index].interactionMode = pending.value
            }
        }
        return reconciled
    }

    private func reconcileRuntimeMode(
        in updated: T3ThreadDetailSnapshot
    ) -> T3ThreadDetailSnapshot {
        var reconciled = updated
        if let pending = pendingRuntimeModes[updated.thread.id],
            updated.snapshotSequence < pending.dispatchSequence
        {
            reconciled.thread.runtimeMode = pending.value
        }
        if let pending = pendingInteractionModes[updated.thread.id],
            updated.snapshotSequence < pending.dispatchSequence
        {
            reconciled.thread.interactionMode = pending.value
        }
        return reconciled
    }

    private func reconcileRuntimeModes(
        in updated: T3ReadModelSnapshot
    ) -> T3ReadModelSnapshot {
        var reconciled = updated
        for (threadID, pending) in Array(pendingRuntimeModes) {
            guard let index = reconciled.threads.firstIndex(where: { $0.id == threadID }) else {
                if reconciled.snapshotSequence >= pending.dispatchSequence {
                    pendingRuntimeModes.removeValue(forKey: threadID)
                }
                continue
            }
            if reconciled.snapshotSequence >= pending.dispatchSequence {
                pendingRuntimeModes.removeValue(forKey: threadID)
                if let shellIndex = shell?.threads.firstIndex(where: { $0.id == threadID }) {
                    shell?.threads[shellIndex].runtimeMode = reconciled.threads[index].runtimeMode
                }
                if threadDetails[threadID] != nil {
                    threadDetails[threadID]?.thread.runtimeMode =
                        reconciled.threads[index].runtimeMode
                }
            } else {
                reconciled.threads[index].runtimeMode = pending.value
            }
        }
        for (threadID, pending) in Array(pendingInteractionModes) {
            guard let index = reconciled.threads.firstIndex(where: { $0.id == threadID }) else {
                if reconciled.snapshotSequence >= pending.dispatchSequence {
                    pendingInteractionModes.removeValue(forKey: threadID)
                }
                continue
            }
            if reconciled.snapshotSequence >= pending.dispatchSequence {
                pendingInteractionModes.removeValue(forKey: threadID)
                if let shellIndex = shell?.threads.firstIndex(where: { $0.id == threadID }) {
                    shell?.threads[shellIndex].interactionMode =
                        reconciled.threads[index].interactionMode
                }
                if threadDetails[threadID] != nil {
                    threadDetails[threadID]?.thread.interactionMode =
                        reconciled.threads[index].interactionMode
                }
            } else {
                reconciled.threads[index].interactionMode = pending.value
            }
        }
        return reconciled
    }

    private func applyShell(
        _ incoming: T3ShellSnapshot,
        publishingChanges: Bool
    ) {
        guard incoming.snapshotSequence >= projectionSequenceFloor else { return }
        projectionSequenceFloor = incoming.snapshotSequence
        let updated = reconcileRuntimeModes(in: incoming)
        let previous = shell
        shell = updated
        guard publishingChanges, previous != updated, let profile else { return }
        if let previous {
            let priorProjectIDs = Set(previous.projects.map(\.id))
            let updatedProjectIDs = Set(updated.projects.map(\.id))
            let priorThreadIDs = Set(previous.threads.map(\.id))
            let updatedThreadIDs = Set(updated.threads.map(\.id))
            if !priorProjectIDs.isSubset(of: updatedProjectIDs)
                || !priorThreadIDs.isSubset(of: updatedThreadIDs)
            {
                if let activeThreadID, !updatedThreadIDs.contains(activeThreadID) {
                    self.activeThreadID = nil
                }
                threadsNeedingDetailRefresh =
                    threadsNeedingDetailRefresh
                    .intersection(updatedThreadIDs)
                threadDetails = threadDetails.filter { threadID, detail in
                    updatedThreadIDs.contains(threadID)
                        && updatedProjectIDs.contains(detail.thread.projectId)
                }
                publish(.snapshotRequired)
                return
            }
        }
        if previous?.projects != updated.projects {
            if let projects = try? T3WorkspaceAdapter.decodeProjects(
                T3ModelAdapter.projects(updated.projects, profileID: profile.id),
                localProfileID: profile.id
            ) {
                publish(.projects(projects))
            }
        }
        if previous?.threads != updated.threads,
            let tasks = try? T3WorkspaceAdapter.decodeTasks(T3ModelAdapter.tasks(updated))
        {
            publish(.tasks(tasks))
        }
    }

    private func applyThreadDetail(
        _ updated: T3ThreadDetailSnapshot,
        publishingChanges: Bool
    ) {
        let id = updated.thread.id
        guard updated.snapshotSequence >= projectionSequenceFloor else {
            threadsNeedingDetailRefresh.insert(id)
            return
        }
        projectionSequenceFloor = max(
            projectionSequenceFloor,
            updated.snapshotSequence
        )
        guard activeThreadID == id else { return }
        let previous = threadDetails[id]
        guard
            previous == nil
                || updated.snapshotSequence >= (previous?.snapshotSequence ?? 0)
        else {
            return
        }
        threadDetails[id] = updated
        guard publishingChanges, previous?.thread != updated.thread, let shell else {
            return
        }
        let project = shell.projects.first { $0.id == updated.thread.projectId }
        let projectedTask = try? T3WorkspaceAdapter.decodeTask(
            T3ModelAdapter.task(updated.thread, project: project)
        )
        if let timeline = try? T3WorkspaceAdapter.decodeTimeline(
            T3ModelAdapter.timeline(updated.thread)
        ) {
            if let previous,
                let previousTimeline = try? T3WorkspaceAdapter.decodeTimeline(
                    T3ModelAdapter.timeline(previous.thread)
                )
            {
                publishTimelineChanges(
                    taskID: id,
                    previous: previousTimeline,
                    updated: timeline
                )
            } else {
                publish(.timelineSnapshot(taskID: id, items: timeline))
            }
        }

        let oldApprovals = Dictionary(
            uniqueKeysWithValues: (previous.map { T3ModelAdapter.pendingApprovals(in: $0.thread) } ?? [])
                .map { ($0.id, $0) }
        )
        let newApprovals = Dictionary(
            uniqueKeysWithValues:
                T3ModelAdapter.pendingApprovals(in: updated.thread).map { ($0.id, $0) }
        )
        for removedID in oldApprovals.keys where newApprovals[removedID] == nil {
            publish(.approvalRemoved(id: removedID))
        }
        for (approvalID, projection) in newApprovals
        where oldApprovals[approvalID] != projection {
            if let decoded = try? T3WorkspaceAdapter.decodeApproval(projection.workspaceObject) {
                publish(.approvalUpsert(decoded))
            }
        }

        let oldInputs = Dictionary(
            uniqueKeysWithValues: (previous.map { T3ModelAdapter.pendingUserInputs(in: $0.thread) } ?? [])
                .map { ($0.id, $0) }
        )
        let newInputs = Dictionary(
            uniqueKeysWithValues:
                T3ModelAdapter.pendingUserInputs(in: updated.thread).map { ($0.id, $0) }
        )
        for removedID in oldInputs.keys where newInputs[removedID] == nil {
            publish(.userInputRemoved(id: removedID))
        }
        for (requestID, request) in newInputs where oldInputs[requestID] != request {
            publish(.userInputUpsert(request))
        }
        // Removal handlers optimistically resume a formerly blocked task.
        // Publish T3's authoritative status last so a completed turn cannot be
        // left falsely running after its approval/input card disappears.
        if let projectedTask {
            publish(.taskUpsert(projectedTask))
        }
    }

    private func publishTimelineChanges(
        taskID: String,
        previous: [TimelineItem],
        updated: [TimelineItem]
    ) {
        guard previous.count <= updated.count else {
            publish(.timelineSnapshot(taskID: taskID, items: updated))
            return
        }
        for index in previous.indices {
            guard previous[index].id == updated[index].id,
                previous[index].createdAt == updated[index].createdAt
            else {
                publish(.timelineSnapshot(taskID: taskID, items: updated))
                return
            }
        }
        for index in updated.indices
        where index >= previous.count || previous[index] != updated[index] {
            publish(.timelineUpsert(updated[index]))
        }
    }

    private func publish(_ event: T3WorkspaceEvent) {
        localSequence += 1
        let packet = SequencedT3WorkspaceEvent(sequence: localSequence, event: event)
        eventContinuations.values.forEach { $0.yield(packet) }
    }

    private func publishUnsequenced(_ event: T3WorkspaceEvent) {
        let packet = SequencedT3WorkspaceEvent(sequence: nil, event: event)
        eventContinuations.values.forEach { $0.yield(packet) }
    }

    private func publishConnectionReady(profile: HostProfile) {
        var capabilities = T3ModelAdapter.capabilities
        capabilities.supportsThreadSettlement = environmentCapabilities?.threadSettlement
        capabilities.supportsThreadSnooze = environmentCapabilities?.threadSnooze
        publishUnsequenced(
            .connectionReady(
                T3ConnectionInfo(
                    capabilities: capabilities
                )))
    }

    private func setPhase(_ updated: T3ConnectionPhase) {
        phase = updated
        connectionContinuations.values.forEach { $0.yield(updated) }
    }

    private func get<T: Decodable & Sendable>(
        path: [String]
    ) async throws -> T {
        try requireCurrentSession()
        guard let profile, let credential else {
            throw T3SessionError.notConnected
        }
        return try await get(path: path, profile: profile, credential: credential)
    }

    private func get<T: Decodable & Sendable>(
        path: [String],
        profile: HostProfile,
        credential: PairingCredential
    ) async throws -> T {
        try await request(
            method: "GET",
            path: path,
            body: nil,
            profile: profile,
            credential: credential
        )
    }

    private func request<T: Decodable & Sendable>(
        method: String,
        path: [String],
        body: JSONValue?,
        profile explicitProfile: HostProfile? = nil,
        credential explicitCredential: PairingCredential? = nil
    ) async throws -> T {
        try requireCurrentSession()
        guard let activeProfile = explicitProfile ?? profile,
            let activeCredential = explicitCredential ?? credential
        else {
            throw T3SessionError.notConnected
        }
        var url = activeProfile.baseURL
        for component in path {
            url.appendPathComponent(component)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(
            "Bearer \(activeCredential.accessToken)",
            forHTTPHeaderField: "Authorization"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let body {
            request.httpBody = try encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await transport(request)
        try requireCurrentSession()
        guard let http = response as? HTTPURLResponse else {
            throw T3SessionError.protocolFailure(
                String(localized: "T3 returned a non-HTTP response.")
            )
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                blockForPairing()
                throw T3SessionError.notPaired
            }
            throw T3HTTPFailure(
                statusCode: http.statusCode,
                message: httpErrorMessage(data: data, statusCode: http.statusCode)
            )
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw T3SessionError.protocolFailure(
                String(localized: "T3 returned an incompatible orchestration response.")
            )
        }
    }

    private func verifyEnvironmentIdentity(profile: HostProfile) async throws {
        try requireCurrentSession()
        guard
            let expected = profile.t3EnvironmentID?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !expected.isEmpty
        else {
            throw T3SessionError.environmentMismatch
        }
        var url = profile.baseURL
        url.appendPathComponent(".well-known")
        url.appendPathComponent("t3")
        url.appendPathComponent("environment")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")

        let (data, response) = try await transport(request)
        try requireCurrentSession()
        guard let http = response as? HTTPURLResponse,
            sameOrigin(http.url ?? url, profile.baseURL)
        else {
            throw T3SessionError.invalidEndpoint
        }
        guard (200..<300).contains(http.statusCode) else {
            throw T3HTTPFailure(
                statusCode: http.statusCode,
                message: httpErrorMessage(data: data, statusCode: http.statusCode)
            )
        }
        let descriptor: T3ConnectionDescriptor
        do {
            descriptor = try decoder.decode(T3ConnectionDescriptor.self, from: data)
        } catch {
            throw T3SessionError.protocolFailure(
                String(localized: "T3 returned an incompatible environment descriptor.")
            )
        }
        guard descriptor.environmentID == expected else {
            throw T3SessionError.environmentMismatch
        }
        environmentCapabilities = descriptor.capabilities
    }

    private func sameOrigin(_ left: URL, _ right: URL) -> Bool {
        guard let lhs = URLComponents(url: left, resolvingAgainstBaseURL: false),
            let rhs = URLComponents(url: right, resolvingAgainstBaseURL: false)
        else {
            return false
        }
        let lhsPort = lhs.port ?? (lhs.scheme?.lowercased() == "https" ? 443 : nil)
        let rhsPort = rhs.port ?? (rhs.scheme?.lowercased() == "https" ? 443 : nil)
        return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && lhsPort == rhsPort
    }

    private func requireCurrentSession(
        _ expectedGeneration: UInt64? = T3SessionRequestContext.generation,
        requestEpoch expectedRequestEpoch: UInt64? =
            T3SessionRequestContext.requestEpoch
    ) throws {
        if let expectedGeneration,
            expectedGeneration != sessionGeneration
        {
            throw T3SessionError.cancelled
        }
        if let expectedRequestEpoch,
            expectedRequestEpoch != requestEpoch
        {
            throw T3SessionError.cancelled
        }
    }

    private func isCurrentSession(
        _ generation: UInt64,
        profileID: UUID
    ) -> Bool {
        generation == sessionGeneration && profile?.id == profileID
    }

    private func isCurrentRequestContext(
        _ generation: UInt64,
        requestEpoch: UInt64,
        profileID: UUID
    ) -> Bool {
        isCurrentSession(generation, profileID: profileID)
            && requestEpoch == self.requestEpoch
    }

    private func httpErrorMessage(data: Data, statusCode: Int) -> String {
        if let value = try? decoder.decode(JSONValue.self, from: data) {
            if let message = value["message"]?.stringValue
                ?? value["detail"]?.stringValue
                ?? value["code"]?.stringValue
            {
                return message
            }
        }
        return String(localized: "T3 request failed (HTTP \(statusCode)).")
    }

    private func mapConnectionError(_ error: any Error) -> T3SessionError {
        if let failure = error as? T3HTTPFailure,
            failure.statusCode == 401 || failure.statusCode == 403
        {
            return .notPaired
        }
        if let remote = error as? T3SessionError { return remote }
        return .protocolFailure(error.localizedDescription)
    }

    private func unsupported(_ feature: String) -> T3SessionError {
        .protocolFailure(
            String(localized: "\(feature) is not available through this T3 connection yet.")
        )
    }

    private func blockForPairing() {
        requestEpoch &+= 1
        wantsConnection = false
        pollTask?.cancel()
        pollTask = nil
        cancelInFlightThreadLoads()
        setPhase(
            .blocked(
                message: T3SessionError.notPaired.localizedDescription,
                recovery: .pair
            ))
    }

    private func identifier() -> String {
        UUID().uuidString.lowercased()
    }

    private func cancelInFlightThreadLoads() {
        inFlightThreadLoads.values.forEach { $0.task.cancel() }
        inFlightThreadLoads.removeAll()
    }

    private func timestamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    private func removeEventContinuation(_ id: UUID) {
        eventContinuations.removeValue(forKey: id)
    }

    private func removeConnectionContinuation(_ id: UUID) {
        connectionContinuations.removeValue(forKey: id)
    }
}
