import Foundation

struct EnvironmentWorkspaceSummary: Identifiable, Equatable, Sendable {
    var profileID: UUID
    var projects: [CodexProject]
    var tasks: [CodexTask]
    var codingHarnesses: [CodingHarness] = []
    var capabilities: HostCapabilities
    var connectionPhase: T3ConnectionPhase
    var updatedAt: Date?
    var errorMessage: String?

    var id: UUID { profileID }
}

struct EnvironmentStreamIdentity: Equatable, Sendable {
    var profileID: UUID
    var sessionGeneration: UUID
    var activationGeneration: UInt64
}

struct EnvironmentRemoteEvent: Sendable {
    var identity: EnvironmentStreamIdentity
    var packet: SequencedT3WorkspaceEvent
}

struct EnvironmentConnectionPhase: Sendable {
    var identity: EnvironmentStreamIdentity
    var phase: T3ConnectionPhase
}

protocol EnvironmentSessionRegistryServicing: T3SessionServicing {
    func configure(
        profiles: [HostProfile],
        credentials: [UUID: PairingCredential]
    ) async
    func catalogStream() async -> AsyncStream<[EnvironmentWorkspaceSummary]>
    func environmentEventStream() async -> AsyncStream<EnvironmentRemoteEvent>
    func environmentConnectionStream() async -> AsyncStream<EnvironmentConnectionPhase>
    func isCurrentEnvironmentStream(_ identity: EnvironmentStreamIdentity) async -> Bool
    func perform(_ command: T3WorkspaceCommand, profileID: UUID) async throws -> JSONValue
    func reconnect(profileID: UUID) async
    func removeEnvironment(profileID: UUID) async
}

private actor T3EnvironmentSession {
    nonisolated let generation: UUID
    let profile: HostProfile
    let credential: PairingCredential

    private let client: any T3SessionServicing
    private var phase: T3ConnectionPhase = .disconnected
    private var connectionTask: Task<Void, any Error>?
    private var codingHarnesses: [CodingHarness] = []
    private var loadedCodingHarnesses = false
    private var nextCodingHarnessLoadAt = Date.distantPast

    init(
        generation: UUID,
        profile: HostProfile,
        credential: PairingCredential,
        client: any T3SessionServicing
    ) {
        self.generation = generation
        self.profile = profile
        self.credential = credential
        self.client = client
    }

    func matches(profile: HostProfile, credential: PairingCredential) -> Bool {
        self.profile.id == profile.id
            && self.profile.baseURL.slopLinkNormalizedBaseURL
                == profile.baseURL.slopLinkNormalizedBaseURL
            && self.profile.t3EnvironmentID == profile.t3EnvironmentID
            && self.credential == credential
    }

    func record(_ phase: T3ConnectionPhase) {
        self.phase = phase
    }

    func currentPhase() -> T3ConnectionPhase {
        phase
    }

    func ensureConnected() async throws {
        if phase.isOnline { return }
        if let connectionTask {
            try await connectionTask.value
            return
        }

        let client = self.client
        let profile = self.profile
        let credential = self.credential
        phase = .connecting
        let task = Task {
            try await client.connect(to: profile, credential: credential)
        }
        connectionTask = task
        do {
            try await task.value
            connectionTask = nil
        } catch {
            connectionTask = nil
            throw error
        }
    }

    func snapshot() async throws -> EnvironmentWorkspaceSummary {
        guard phase.isOnline else { throw T3SessionError.notConnected }
        let codingHarnesses = await loadCodingHarnessesIfNeeded()
        let value = try await client.perform(.snapshot)
        let snapshot = try T3WorkspaceAdapter.decodeSnapshot(
            value,
            localProfileID: profile.id
        )
        let projectIDs = Set(snapshot.projects.map(\.id))
        return EnvironmentWorkspaceSummary(
            profileID: profile.id,
            projects: snapshot.projects,
            tasks: snapshot.tasks.filter { projectIDs.contains($0.projectID) },
            codingHarnesses: codingHarnesses,
            capabilities: profile.capabilities,
            connectionPhase: phase,
            updatedAt: .now,
            errorMessage: nil
        )
    }

    private func loadCodingHarnessesIfNeeded() async -> [CodingHarness] {
        guard !loadedCodingHarnesses, Date.now >= nextCodingHarnessLoadAt else {
            return codingHarnesses
        }
        nextCodingHarnessLoadAt = .now.addingTimeInterval(30)
        do {
            codingHarnesses = try T3WorkspaceAdapter.decodeCodingHarnesses(
                try await client.perform(.listHarnesses)
            )
            loadedCodingHarnesses = true
        } catch {
            // Thread summaries remain usable while an older or degraded T3
            // host temporarily cannot provide its provider catalog.
        }
        return codingHarnesses
    }

    func hasUsableConnection() async -> Bool {
        guard phase.isOnline else { return false }
        do {
            _ = try await client.perform(.snapshot)
            return true
        } catch {
            phase = .disconnected
            return false
        }
    }

    func eventStream() async -> AsyncStream<SequencedT3WorkspaceEvent> {
        await client.eventStream()
    }

    func connectionStream() async -> AsyncStream<T3ConnectionPhase> {
        await client.connectionStream()
    }

    func perform(_ command: T3WorkspaceCommand) async throws -> JSONValue {
        let value = try await client.perform(command)
        switch command {
        case .listHarnesses:
            if let decoded = try? T3WorkspaceAdapter.decodeCodingHarnesses(value) {
                codingHarnesses = decoded
                loadedCodingHarnesses = true
            }
        case .updateHarnessSettings, .refreshHarnesses:
            loadedCodingHarnesses = false
            nextCodingHarnessLoadAt = .distantPast
        default:
            break
        }
        return value
    }

    func disconnect() async {
        connectionTask?.cancel()
        connectionTask = nil
        phase = .disconnected
        await client.disconnect()
    }

    func reconnect() async {
        connectionTask?.cancel()
        connectionTask = nil
        phase = .disconnected
        await client.disconnect()
        do {
            try await ensureConnected()
        } catch {
            // The phase stream carries the environment-specific failure. A
            // failed environment must not invalidate another environment.
        }
    }

    func restartConnection() async {
        await client.restartConnection(ifConnectedTo: profile.id)
    }

    func acknowledge(sequence: Int) async {
        await client.acknowledge(sequence: sequence)
    }

    func adoptSnapshot(sequence: Int) async {
        await client.adoptSnapshot(sequence: sequence)
    }

    func restoreCheckpoint(sequence: Int?) async {
        await client.restoreCheckpoint(sequence: sequence, profileID: profile.id)
    }

    func setNetworkAvailable(_ available: Bool) async {
        if !available { phase = .offline }
        await client.setNetworkAvailable(available)
    }

    func setApplicationActive(_ active: Bool) async {
        await client.setApplicationActive(active)
    }

    func retryNow() async {
        await client.retryNow()
    }
}

/// Keeps every saved T3 environment independently connected, matching T3's
/// mobile connection registry. AppModel still owns one active detail context;
/// this actor scopes transport state and the sidebar shell summaries by local
/// profile ID so equal project or thread IDs can never collide.
actor T3EnvironmentSessionRegistry: EnvironmentSessionRegistryServicing {
    typealias ClientFactory = @Sendable () -> any T3SessionServicing

    private struct Watchers {
        var events: Task<Void, Never>
        var connection: Task<Void, Never>

        func cancel() {
            events.cancel()
            connection.cancel()
        }
    }

    private struct SummaryRefresh: Sendable {
        var profileID: UUID
        var generation: UUID
        var revision: UInt64
        var summary: EnvironmentWorkspaceSummary?
        var errorMessage: String?
    }

    private let clientFactory: ClientFactory
    private let networkObserver: (any NetworkPathObserving)?
    private let summaryRefreshInterval: Duration

    private var sessions: [UUID: T3EnvironmentSession] = [:]
    private var watchers: [UUID: Watchers] = [:]
    private var summaries: [UUID: EnvironmentWorkspaceSummary] = [:]
    private var summaryRevisions: [UUID: UInt64] = [:]
    private var connectionInfo: [UUID: T3ConnectionInfo] = [:]
    private var activeProfileID: UUID?
    private var activeReadyProfileID: UUID?
    private var activationGeneration: UInt64 = 0
    private var applicationActive = true

    private var eventContinuations: [UUID: AsyncStream<SequencedT3WorkspaceEvent>.Continuation] = [:]
    private var connectionContinuations: [UUID: AsyncStream<T3ConnectionPhase>.Continuation] = [:]
    private var catalogContinuations: [UUID: AsyncStream<[EnvironmentWorkspaceSummary]>.Continuation] = [:]
    private var environmentEventContinuations: [UUID: AsyncStream<EnvironmentRemoteEvent>.Continuation] = [:]
    private var environmentConnectionContinuations: [UUID: AsyncStream<EnvironmentConnectionPhase>.Continuation] = [:]

    private var summaryRefreshTask: Task<Void, Never>?
    private var networkTask: Task<Void, Never>?

    init(
        networkObserver: (any NetworkPathObserving)? = nil,
        summaryRefreshInterval: Duration = .seconds(2),
        clientFactory: @escaping ClientFactory = {
            T3SessionClient(pollInterval: .seconds(2))
        }
    ) {
        self.networkObserver = networkObserver
        self.summaryRefreshInterval = summaryRefreshInterval
        self.clientFactory = clientFactory
    }

    func configure(
        profiles: [HostProfile],
        credentials: [UUID: PairingCredential]
    ) async {
        let desiredProfiles = profiles.filter { !$0.isDemo }
        let desiredIDs = Set(desiredProfiles.map(\.id))
        for profileID in Array(sessions.keys) where !desiredIDs.contains(profileID) {
            await removeEnvironment(profileID: profileID)
        }

        var sessionsToConnect: [(UUID, T3EnvironmentSession)] = []
        for profile in desiredProfiles {
            guard let credential = credentials[profile.id] else {
                let prior = summaries[profile.id]
                if sessions[profile.id] != nil {
                    await removeEnvironment(profileID: profile.id)
                }
                summaries[profile.id] = EnvironmentWorkspaceSummary(
                    profileID: profile.id,
                    projects: prior?.projects ?? [],
                    tasks: prior?.tasks ?? [],
                    codingHarnesses: prior?.codingHarnesses ?? [],
                    capabilities: prior?.capabilities ?? profile.capabilities,
                    connectionPhase: .blocked(
                        message: T3SessionError.notPaired.localizedDescription,
                        recovery: .pair
                    ),
                    updatedAt: prior?.updatedAt,
                    errorMessage: T3SessionError.notPaired.localizedDescription
                )
                continue
            }

            if let existing = sessions[profile.id],
                await existing.matches(profile: profile, credential: credential)
            {
                continue
            }

            if sessions[profile.id] != nil {
                await removeEnvironment(profileID: profile.id)
            }
            let session = installSession(profile: profile, credential: credential)
            sessionsToConnect.append((profile.id, session))
        }

        yieldCatalog()
        startNetworkObservationIfNeeded()
        startSummaryRefreshIfNeeded()

        for (profileID, session) in sessionsToConnect {
            Task { [weak self] in
                do {
                    try await session.ensureConnected()
                } catch {
                    // The per-environment phase and summary retain the error.
                }
                await self?.refreshSummary(profileID: profileID)
            }
        }
    }

    func connect(to profile: HostProfile, credential: PairingCredential) async throws {
        if let existing = sessions[profile.id],
            !(await existing.matches(profile: profile, credential: credential))
        {
            await removeEnvironment(profileID: profile.id)
        }
        if sessions[profile.id] == nil {
            _ = installSession(profile: profile, credential: credential)
            yieldCatalog()
            startSummaryRefreshIfNeeded()
        }

        activationGeneration &+= 1
        activeProfileID = profile.id
        activeReadyProfileID = nil
        guard let session = sessions[profile.id] else {
            throw T3SessionError.notConnected
        }

        let currentPhase = await session.currentPhase()
        publishConnection(currentPhase, profileID: profile.id)
        if currentPhase.isOnline,
            await session.hasUsableConnection()
        {
            if let info = connectionInfo[profile.id] {
                activeReadyProfileID = profile.id
                publishEvent(
                    SequencedT3WorkspaceEvent(sequence: nil, event: .connectionReady(info)),
                    profileID: profile.id
                )
            }
            return
        }

        try await session.ensureConnected()
        await refreshSummary(profileID: profile.id)
    }

    func disconnect() async {
        guard let activeProfileID, let session = sessions[activeProfileID] else { return }
        connectionInfo.removeValue(forKey: activeProfileID)
        await session.disconnect()
    }

    func disconnect(ifConnectedTo profileID: UUID) async {
        connectionInfo.removeValue(forKey: profileID)
        await sessions[profileID]?.disconnect()
    }

    func restartConnection(ifConnectedTo profileID: UUID) async {
        connectionInfo.removeValue(forKey: profileID)
        await sessions[profileID]?.restartConnection()
    }

    func reconnect(profileID: UUID) async {
        guard let session = sessions[profileID] else { return }
        connectionInfo.removeValue(forKey: profileID)
        await session.reconnect()
        await refreshSummary(profileID: profileID)
    }

    func removeEnvironment(profileID: UUID) async {
        watchers.removeValue(forKey: profileID)?.cancel()
        if let session = sessions.removeValue(forKey: profileID) {
            await session.disconnect()
        }
        summaries.removeValue(forKey: profileID)
        summaryRevisions.removeValue(forKey: profileID)
        connectionInfo.removeValue(forKey: profileID)
        if activeProfileID == profileID {
            activationGeneration &+= 1
            activeProfileID = nil
            activeReadyProfileID = nil
            publishConnection(.disconnected, profileID: profileID)
        }
        yieldCatalog()
        if sessions.isEmpty {
            summaryRefreshTask?.cancel()
            summaryRefreshTask = nil
        }
    }

    func perform(_ command: T3WorkspaceCommand) async throws -> JSONValue {
        guard let activeProfileID, let session = sessions[activeProfileID] else {
            throw T3SessionError.notConnected
        }
        return try await session.perform(command)
    }

    func perform(_ command: T3WorkspaceCommand, profileID: UUID) async throws -> JSONValue {
        guard let session = sessions[profileID] else {
            throw T3SessionError.notConnected
        }
        return try await session.perform(command)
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
        let initial =
            activeProfileID.flatMap { summaries[$0]?.connectionPhase }
            ?? .disconnected
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            connectionContinuations[id] = continuation
            continuation.yield(initial)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeConnectionContinuation(id) }
            }
        }
    }

    func catalogStream() -> AsyncStream<[EnvironmentWorkspaceSummary]> {
        let id = UUID()
        let initial = sortedSummaries
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            catalogContinuations[id] = continuation
            continuation.yield(initial)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeCatalogContinuation(id) }
            }
        }
    }

    func environmentEventStream() -> AsyncStream<EnvironmentRemoteEvent> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(256)) { continuation in
            environmentEventContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeEnvironmentEventContinuation(id) }
            }
        }
    }

    func environmentConnectionStream() -> AsyncStream<EnvironmentConnectionPhase> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            environmentConnectionContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeEnvironmentConnectionContinuation(id) }
            }
        }
    }

    func isCurrentEnvironmentStream(_ identity: EnvironmentStreamIdentity) -> Bool {
        activeProfileID == identity.profileID
            && activationGeneration == identity.activationGeneration
            && sessions[identity.profileID]?.generation == identity.sessionGeneration
    }

    private func removeEventContinuation(_ id: UUID) {
        eventContinuations.removeValue(forKey: id)
    }

    private func removeConnectionContinuation(_ id: UUID) {
        connectionContinuations.removeValue(forKey: id)
    }

    private func removeCatalogContinuation(_ id: UUID) {
        catalogContinuations.removeValue(forKey: id)
    }

    private func removeEnvironmentEventContinuation(_ id: UUID) {
        environmentEventContinuations.removeValue(forKey: id)
    }

    private func removeEnvironmentConnectionContinuation(_ id: UUID) {
        environmentConnectionContinuations.removeValue(forKey: id)
    }

    func acknowledge(sequence: Int) async {
        guard let activeProfileID else { return }
        await sessions[activeProfileID]?.acknowledge(sequence: sequence)
    }

    func adoptSnapshot(sequence: Int) async {
        guard let activeProfileID else { return }
        await sessions[activeProfileID]?.adoptSnapshot(sequence: sequence)
    }

    func restoreCheckpoint(sequence: Int?, profileID: UUID) async {
        await sessions[profileID]?.restoreCheckpoint(sequence: sequence)
    }

    func setNetworkAvailable(_ available: Bool) async {
        if !available {
            connectionInfo.removeAll()
        }
        await withTaskGroup(of: Void.self) { group in
            for session in sessions.values {
                group.addTask { await session.setNetworkAvailable(available) }
            }
        }
    }

    func setApplicationActive(_ active: Bool) async {
        applicationActive = active
        await withTaskGroup(of: Void.self) { group in
            for session in sessions.values {
                group.addTask { await session.setApplicationActive(active) }
            }
        }
        if active {
            startSummaryRefreshIfNeeded()
            await refreshAllSummaries()
        }
    }

    func retryNow() async {
        guard let activeProfileID else { return }
        await sessions[activeProfileID]?.retryNow()
    }

    @discardableResult
    private func installSession(
        profile: HostProfile,
        credential: PairingCredential
    ) -> T3EnvironmentSession {
        let generation = UUID()
        let session = T3EnvironmentSession(
            generation: generation,
            profile: profile,
            credential: credential,
            client: clientFactory()
        )
        sessions[profile.id] = session
        summaryRevisions[profile.id] = 0
        summaries[profile.id] = EnvironmentWorkspaceSummary(
            profileID: profile.id,
            projects: [],
            tasks: [],
            codingHarnesses: [],
            capabilities: profile.capabilities,
            connectionPhase: .connecting,
            updatedAt: nil,
            errorMessage: nil
        )

        let eventTask = Task { [weak self] in
            let stream = await session.eventStream()
            for await packet in stream {
                guard !Task.isCancelled else { return }
                await self?.receive(
                    packet,
                    profileID: profile.id,
                    generation: generation
                )
            }
        }
        let connectionTask = Task { [weak self] in
            let stream = await session.connectionStream()
            for await phase in stream {
                guard !Task.isCancelled else { return }
                await self?.receive(
                    phase,
                    profileID: profile.id,
                    generation: generation
                )
                await session.record(phase)
            }
        }
        watchers[profile.id] = Watchers(events: eventTask, connection: connectionTask)
        return session
    }

    private func receive(
        _ phase: T3ConnectionPhase,
        profileID: UUID,
        generation: UUID
    ) {
        guard sessions[profileID]?.generation == generation else { return }
        guard var summary = summaries[profileID] else { return }
        summary.connectionPhase = phase
        switch phase {
        case .blocked(let message, _), .failed(let message, _):
            summary.errorMessage = message
            connectionInfo.removeValue(forKey: profileID)
        case .connected:
            summary.errorMessage = nil
        case .disconnected, .offline, .connecting, .reconnecting, .backoff:
            connectionInfo.removeValue(forKey: profileID)
            break
        }
        summaries[profileID] = summary
        yieldCatalog()
        publishConnection(phase, profileID: profileID)
        if phase.isOnline,
            activeProfileID == profileID,
            activeReadyProfileID != profileID,
            let info = connectionInfo[profileID]
        {
            activeReadyProfileID = profileID
            publishEvent(
                SequencedT3WorkspaceEvent(sequence: nil, event: .connectionReady(info)),
                profileID: profileID
            )
        }
    }

    private func receive(
        _ packet: SequencedT3WorkspaceEvent,
        profileID: UUID,
        generation: UUID
    ) {
        guard sessions[profileID]?.generation == generation else { return }
        if case .connectionReady(let info) = packet.event {
            connectionInfo[profileID] = info
            summaries[profileID]?.capabilities = info.capabilities
        }
        updateSummary(with: packet.event, profileID: profileID)
        if activeProfileID == profileID, case .connectionReady = packet.event {
            activeReadyProfileID = profileID
        }
        publishEvent(packet, profileID: profileID)
    }

    private func updateSummary(with event: T3WorkspaceEvent, profileID: UUID) {
        guard var summary = summaries[profileID] else { return }
        var changed = false
        switch event {
        case .projects(let projects):
            summary.projects = projects.filter { $0.profileID == profileID }
            let projectIDs = Set(summary.projects.map(\.id))
            summary.tasks.removeAll { !projectIDs.contains($0.projectID) }
            changed = true
        case .tasks(let tasks):
            let projectIDs = Set(summary.projects.map(\.id))
            summary.tasks = tasks.filter { projectIDs.contains($0.projectID) }
            changed = true
        case .taskUpsert(let task):
            guard summary.projects.contains(where: { $0.id == task.projectID }) else { return }
            summary.tasks.removeAll { $0.id == task.id }
            summary.tasks.append(task)
            changed = true
        case .taskPatch(let id, let title, let status, let currentTurnID):
            guard let index = summary.tasks.firstIndex(where: { $0.id == id }) else { return }
            if let title { summary.tasks[index].title = title }
            if let status { summary.tasks[index].status = status }
            if let currentTurnID { summary.tasks[index].currentTurnID = currentTurnID }
            summary.tasks[index].updatedAt = .now
            changed = true
        case .snapshotRequired:
            // The underlying T3 projection has already changed, but removals
            // are intentionally represented as a full snapshot refresh. Bump
            // the revision so an older in-flight summary cannot restore rows
            // that T3 just removed.
            summaryRevisions[profileID, default: 0] &+= 1
            return
        default:
            break
        }
        guard changed else { return }
        summary.updatedAt = .now
        summaries[profileID] = summary
        summaryRevisions[profileID, default: 0] &+= 1
        yieldCatalog()
    }

    private func refreshSummary(profileID: UUID) async {
        guard let session = sessions[profileID] else { return }
        let revision = summaryRevisions[profileID, default: 0]
        let result: SummaryRefresh
        do {
            result = SummaryRefresh(
                profileID: profileID,
                generation: session.generation,
                revision: revision,
                summary: try await session.snapshot(),
                errorMessage: nil
            )
        } catch {
            result = SummaryRefresh(
                profileID: profileID,
                generation: session.generation,
                revision: revision,
                summary: nil,
                errorMessage: error.localizedDescription
            )
        }
        apply(result)
    }

    private func refreshAllSummaries() async {
        let currentSessions = sessions
        let results = await withTaskGroup(
            of: SummaryRefresh.self,
            returning: [SummaryRefresh].self
        ) { group in
            for (profileID, session) in currentSessions {
                let revision = summaryRevisions[profileID, default: 0]
                group.addTask {
                    do {
                        return SummaryRefresh(
                            profileID: profileID,
                            generation: session.generation,
                            revision: revision,
                            summary: try await session.snapshot(),
                            errorMessage: nil
                        )
                    } catch {
                        return SummaryRefresh(
                            profileID: profileID,
                            generation: session.generation,
                            revision: revision,
                            summary: nil,
                            errorMessage: error.localizedDescription
                        )
                    }
                }
            }
            var results: [SummaryRefresh] = []
            for await result in group { results.append(result) }
            return results
        }
        for result in results { apply(result) }
    }

    private func apply(_ result: SummaryRefresh) {
        guard sessions[result.profileID]?.generation == result.generation,
            summaryRevisions[result.profileID, default: 0] == result.revision
        else { return }
        if var summary = result.summary {
            let prior = summaries[result.profileID]
            summary.connectionPhase = prior?.connectionPhase ?? summary.connectionPhase
            summary.capabilities = prior?.capabilities ?? summary.capabilities
            if let prior {
                let refreshedAt = summary.updatedAt
                summary.updatedAt = prior.updatedAt
                guard summary != prior else { return }
                summary.updatedAt = refreshedAt
            }
            summaries[result.profileID] = summary
        } else if var prior = summaries[result.profileID] {
            guard prior.errorMessage != result.errorMessage else { return }
            prior.errorMessage = result.errorMessage
            summaries[result.profileID] = prior
        } else {
            return
        }
        yieldCatalog()
    }

    private func startSummaryRefreshIfNeeded() {
        guard summaryRefreshTask == nil, !sessions.isEmpty else { return }
        summaryRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: self?.summaryRefreshInterval ?? .seconds(2))
                } catch {
                    return
                }
                guard let self else { return }
                if await self.applicationActive {
                    await self.refreshAllSummaries()
                }
            }
        }
    }

    private func startNetworkObservationIfNeeded() {
        guard networkTask == nil, let networkObserver else { return }
        networkTask = Task { [weak self] in
            for await available in networkObserver.updates() {
                guard !Task.isCancelled else { return }
                await self?.setNetworkAvailable(available)
            }
        }
    }

    private var sortedSummaries: [EnvironmentWorkspaceSummary] {
        summaries.values.sorted { $0.profileID.uuidString < $1.profileID.uuidString }
    }

    private func yieldEvent(_ packet: SequencedT3WorkspaceEvent) {
        for continuation in eventContinuations.values {
            continuation.yield(packet)
        }
    }

    private func yieldConnection(_ phase: T3ConnectionPhase) {
        for continuation in connectionContinuations.values {
            continuation.yield(phase)
        }
    }

    private func yieldCatalog() {
        let values = sortedSummaries
        for continuation in catalogContinuations.values {
            continuation.yield(values)
        }
    }

    private func publishEvent(
        _ packet: SequencedT3WorkspaceEvent,
        profileID: UUID
    ) {
        guard activeProfileID == profileID,
            let session = sessions[profileID]
        else { return }
        let scoped = EnvironmentRemoteEvent(
            identity: EnvironmentStreamIdentity(
                profileID: profileID,
                sessionGeneration: session.generation,
                activationGeneration: activationGeneration
            ),
            packet: packet
        )
        for continuation in environmentEventContinuations.values {
            continuation.yield(scoped)
        }
        yieldEvent(packet)
    }

    private func publishConnection(
        _ phase: T3ConnectionPhase,
        profileID: UUID
    ) {
        guard activeProfileID == profileID,
            let session = sessions[profileID]
        else { return }
        let scoped = EnvironmentConnectionPhase(
            identity: EnvironmentStreamIdentity(
                profileID: profileID,
                sessionGeneration: session.generation,
                activationGeneration: activationGeneration
            ),
            phase: phase
        )
        for continuation in environmentConnectionContinuations.values {
            continuation.yield(scoped)
        }
        yieldConnection(phase)
    }
}
