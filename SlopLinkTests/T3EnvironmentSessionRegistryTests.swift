import Foundation
import Testing

@testable import SlopLink

struct T3EnvironmentSessionRegistryTests {
    @Test func configuringTwoProfilesConnectsBothIndependentClients() async throws {
        let fixture = makeFixture()
        let catalog = await fixture.registry.catalogStream()

        await fixture.registry.configure(
            profiles: fixture.profiles,
            credentials: fixture.credentials
        )
        _ = try await firstValue(from: catalog) { summaries in
            summaries.count == 2
                && summaries.allSatisfy { $0.connectionPhase == .connected }
        }

        let studioClient = try #require(
            await fixture.factory.latestClient(profileID: fixture.studio.id)
        )
        let labClient = try #require(
            await fixture.factory.latestClient(profileID: fixture.lab.id)
        )

        #expect(studioClient !== labClient)
        #expect(await studioClient.connectCount() == 1)
        #expect(await labClient.connectCount() == 1)
        #expect(await studioClient.connectedProfileID() == fixture.studio.id)
        #expect(await labClient.connectedProfileID() == fixture.lab.id)
    }

    @Test func activatingAnotherProfileInvalidatesIdentityAndFiltersInactiveTraffic() async throws {
        let fixture = makeFixture()
        try await configureAndWait(fixture)

        try await fixture.registry.connect(
            to: fixture.studio,
            credential: fixture.credentials[fixture.studio.id]!
        )
        let studioStream = await fixture.registry.environmentEventStream()
        let studioClient = try #require(
            await fixture.factory.latestClient(profileID: fixture.studio.id)
        )
        await studioClient.emit(.notice("studio-active"))
        let studioEvent = try await firstValue(from: studioStream) {
            $0.packet.event == .notice("studio-active")
        }

        #expect(await fixture.registry.isCurrentEnvironmentStream(studioEvent.identity))

        try await fixture.registry.connect(
            to: fixture.lab,
            credential: fixture.credentials[fixture.lab.id]!
        )
        #expect(!(await fixture.registry.isCurrentEnvironmentStream(studioEvent.identity)))

        let labStream = await fixture.registry.environmentEventStream()
        let labClient = try #require(
            await fixture.factory.latestClient(profileID: fixture.lab.id)
        )
        await studioClient.emit(.notice("inactive-studio"))
        await labClient.emit(.notice("lab-active"))
        let nextEvent = try await firstValue(from: labStream) {
            if case .notice = $0.packet.event { return true }
            return false
        }

        #expect(nextEvent.identity.profileID == fixture.lab.id)
        #expect(nextEvent.packet.event == .notice("lab-active"))
        #expect(await fixture.registry.isCurrentEnvironmentStream(nextEvent.identity))
    }

    @Test func replacingAnActiveProfileSessionInvalidatesItsPriorStreamGeneration() async throws {
        let fixture = makeFixture()
        try await configureAndWait(fixture)
        try await fixture.registry.connect(
            to: fixture.studio,
            credential: fixture.credentials[fixture.studio.id]!
        )

        let oldStream = await fixture.registry.environmentEventStream()
        let oldClient = try #require(
            await fixture.factory.latestClient(profileID: fixture.studio.id)
        )
        await oldClient.emit(.notice("before-reconfigure"))
        let oldEvent = try await firstValue(from: oldStream) {
            $0.packet.event == .notice("before-reconfigure")
        }
        #expect(await fixture.registry.isCurrentEnvironmentStream(oldEvent.identity))

        var replacementCredentials = fixture.credentials
        replacementCredentials[fixture.studio.id] = credential(
            profileID: fixture.studio.id,
            token: "replacement-studio-token"
        )
        let refreshedCatalog = await fixture.registry.catalogStream()
        await fixture.registry.configure(
            profiles: fixture.profiles,
            credentials: replacementCredentials
        )
        _ = try await firstValue(from: refreshedCatalog) { summaries in
            summaries.first { $0.profileID == fixture.studio.id }?.connectionPhase == .connected
        }

        #expect(!(await fixture.registry.isCurrentEnvironmentStream(oldEvent.identity)))
        #expect(await oldClient.disconnectCount() == 1)

        try await fixture.registry.connect(
            to: fixture.studio,
            credential: replacementCredentials[fixture.studio.id]!
        )
        let newStream = await fixture.registry.environmentEventStream()
        let newClient = try #require(
            await fixture.factory.latestClient(profileID: fixture.studio.id)
        )
        await newClient.emit(.notice("after-reconfigure"))
        let newEvent = try await firstValue(from: newStream) {
            $0.packet.event == .notice("after-reconfigure")
        }

        #expect(newClient !== oldClient)
        #expect(newEvent.identity.sessionGeneration != oldEvent.identity.sessionGeneration)
        #expect(await fixture.registry.isCurrentEnvironmentStream(newEvent.identity))
    }

    @Test func explicitReconnectTargetsOnlyTheRequestedEnvironment() async throws {
        let fixture = makeFixture()
        try await configureAndWait(fixture)
        let studioClient = try #require(
            await fixture.factory.latestClient(profileID: fixture.studio.id)
        )
        let labClient = try #require(
            await fixture.factory.latestClient(profileID: fixture.lab.id)
        )

        await fixture.registry.reconnect(profileID: fixture.lab.id)
        try await waitUntil {
            await labClient.connectCount() == 2
        }

        #expect(await labClient.disconnectCount() == 1)
        #expect(await labClient.connectCount() == 2)
        #expect(await studioClient.disconnectCount() == 0)
        #expect(await studioClient.connectCount() == 1)
    }

    @Test func unchangedSummaryPollDoesNotRepublishCatalog() async throws {
        let fixture = makeFixture(summaryRefreshInterval: .milliseconds(40))
        try await configureAndWait(fixture)
        try await Task.sleep(for: .milliseconds(100))

        let catalog = await fixture.registry.catalogStream()
        let receivedDuplicate = await receivesValueAfterInitial(
            from: catalog,
            within: .milliseconds(180)
        )

        #expect(!receivedDuplicate)
    }

    private func configureAndWait(_ fixture: RegistryFixture) async throws {
        let catalog = await fixture.registry.catalogStream()
        await fixture.registry.configure(
            profiles: fixture.profiles,
            credentials: fixture.credentials
        )
        _ = try await firstValue(from: catalog) { summaries in
            summaries.count == 2
                && summaries.allSatisfy { $0.connectionPhase == .connected }
        }
    }

    private func makeFixture(
        summaryRefreshInterval: Duration = .seconds(3_600)
    ) -> RegistryFixture {
        let studio = profile(
            id: UUID(uuidString: "5386126F-B2CB-47B6-AB2C-A8E9E4175201")!,
            name: "Studio",
            host: "studio.registry.test"
        )
        let lab = profile(
            id: UUID(uuidString: "5386126F-B2CB-47B6-AB2C-A8E9E4175202")!,
            name: "Lab",
            host: "lab.registry.test"
        )
        let factory = RegistryRemoteSpyFactory()
        let registry = T3EnvironmentSessionRegistry(
            summaryRefreshInterval: summaryRefreshInterval,
            clientFactory: { factory.makeClient() }
        )
        return RegistryFixture(
            registry: registry,
            factory: factory,
            studio: studio,
            lab: lab,
            credentials: [
                studio.id: credential(profileID: studio.id, token: "studio-token"),
                lab.id: credential(profileID: lab.id, token: "lab-token"),
            ]
        )
    }

    private func profile(id: UUID, name: String, host: String) -> HostProfile {
        HostProfile(
            id: id,
            name: name,
            baseURL: URL(string: "https://\(host)")!,
            capabilities: HostCapabilities(
                supportsThreadSettlement: true,
                supportsThreadSnooze: true
            )
        )
    }

    private func credential(profileID: UUID, token: String) -> PairingCredential {
        PairingCredential(
            profileID: profileID,
            accessToken: token,
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
        )
    }

    private func firstValue<Value: Sendable>(
        from stream: AsyncStream<Value>,
        timeout: Duration = .seconds(2),
        matching predicate: @escaping @Sendable (Value) -> Bool
    ) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask {
                for await value in stream where predicate(value) {
                    return value
                }
                throw RegistryTestError.streamEnded
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw RegistryTestError.timedOut
            }
            guard let value = try await group.next() else {
                throw RegistryTestError.streamEnded
            }
            group.cancelAll()
            return value
        }
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @escaping @Sendable () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !(await condition()) {
            guard clock.now < deadline else { throw RegistryTestError.timedOut }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func receivesValueAfterInitial<Value: Sendable>(
        from stream: AsyncStream<Value>,
        within timeout: Duration
    ) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                var iterator = stream.makeAsyncIterator()
                guard await iterator.next() != nil else { return false }
                return await iterator.next() != nil
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let receivedValue = await group.next() ?? false
            group.cancelAll()
            return receivedValue
        }
    }
}

private struct RegistryFixture: Sendable {
    var registry: T3EnvironmentSessionRegistry
    var factory: RegistryRemoteSpyFactory
    var studio: HostProfile
    var lab: HostProfile
    var credentials: [UUID: PairingCredential]

    var profiles: [HostProfile] { [studio, lab] }
}

private enum RegistryTestError: Error {
    case streamEnded
    case timedOut
}

private final class RegistryRemoteSpyFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var clients: [RegistryRemoteSpy] = []

    func makeClient() -> any T3SessionServicing {
        let client = RegistryRemoteSpy()
        lock.lock()
        clients.append(client)
        lock.unlock()
        return client
    }

    func latestClient(profileID: UUID) async -> RegistryRemoteSpy? {
        for client in clientSnapshot().reversed()
        where await client.connectedProfileID() == profileID {
            return client
        }
        return nil
    }

    private func clientSnapshot() -> [RegistryRemoteSpy] {
        lock.lock()
        defer { lock.unlock() }
        return clients
    }
}

private actor RegistryRemoteSpy: T3SessionServicing {
    private var profileID: UUID?
    private var phase: T3ConnectionPhase = .disconnected
    private var connects = 0
    private var disconnects = 0
    private var commands: [T3WorkspaceCommand] = []
    private var eventContinuations: [UUID: AsyncStream<SequencedT3WorkspaceEvent>.Continuation] = [:]
    private var connectionContinuations: [UUID: AsyncStream<T3ConnectionPhase>.Continuation] = [:]

    func connect(to profile: HostProfile, credential: PairingCredential) async throws {
        #expect(credential.profileID == profile.id)
        profileID = profile.id
        connects += 1
        setPhase(.connecting)
        setPhase(.connected)
        emit(
            SequencedT3WorkspaceEvent(
                sequence: nil,
                event: .connectionReady(
                    T3ConnectionInfo(
                        capabilities: profile.capabilities
                    ))
            ))
    }

    func disconnect() {
        disconnects += 1
        setPhase(.disconnected)
    }

    func disconnect(ifConnectedTo profileID: UUID) {
        guard self.profileID == profileID else { return }
        disconnect()
    }

    func restartConnection(ifConnectedTo profileID: UUID) {
        guard self.profileID == profileID else { return }
        setPhase(.reconnecting(attempt: 1))
    }

    func perform(_ command: T3WorkspaceCommand) throws -> JSONValue {
        commands.append(command)
        switch command {
        case .listHarnesses:
            return .array([])
        case .snapshot:
            return .object([
                "sequence": .number(0),
                "projects": .array([]),
                "threads": .array([]),
                "pending_approvals": .array([]),
                "terminal_sessions": .array([]),
                "browser_sessions": .array([]),
                "automations": .array([]),
            ])
        default:
            return .object([:])
        }
    }

    func eventStream() -> AsyncStream<SequencedT3WorkspaceEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            eventContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeEventContinuation(id) }
            }
        }
    }

    func connectionStream() -> AsyncStream<T3ConnectionPhase> {
        let id = UUID()
        let initial = phase
        return AsyncStream { continuation in
            connectionContinuations[id] = continuation
            continuation.yield(initial)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeConnectionContinuation(id) }
            }
        }
    }

    func acknowledge(sequence: Int) {}
    func adoptSnapshot(sequence: Int) {}

    func emit(_ event: T3WorkspaceEvent) {
        emit(SequencedT3WorkspaceEvent(sequence: nil, event: event))
    }

    func connectedProfileID() -> UUID? { profileID }
    func connectCount() -> Int { connects }
    func disconnectCount() -> Int { disconnects }

    private func emit(_ packet: SequencedT3WorkspaceEvent) {
        eventContinuations.values.forEach { $0.yield(packet) }
    }

    private func setPhase(_ newPhase: T3ConnectionPhase) {
        phase = newPhase
        connectionContinuations.values.forEach { $0.yield(newPhase) }
    }

    private func removeEventContinuation(_ id: UUID) {
        eventContinuations.removeValue(forKey: id)
    }

    private func removeConnectionContinuation(_ id: UUID) {
        connectionContinuations.removeValue(forKey: id)
    }
}
