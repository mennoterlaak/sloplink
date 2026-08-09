import CryptoKit
import Foundation
import Testing

@testable import SlopLink

@MainActor
struct AppModelTests {
    @Test func unavailableHarnessCannotBecomeActiveAndReadyFallbackCanStartAThread() {
        let unavailableCodex = makeCodingHarness(
            instanceID: "codex",
            driver: .codex,
            status: .error,
            availability: .unavailable
        )
        let readyClaude = makeCodingHarness(
            instanceID: "claude-main",
            driver: .claudeAgent
        )

        let explicitlyUnavailable = AppModel.resolveActiveComposerHarness(
            codingHarnesses: [unavailableCodex, readyClaude],
            selectedTaskProviderInstanceID: nil,
            hasSelectedTask: false,
            composerProviderInstanceID: unavailableCodex.instanceID,
            effectiveModelProviderInstanceID: unavailableCodex.instanceID
        )
        #expect(explicitlyUnavailable == nil)

        let existingBoundUnavailable = AppModel.resolveActiveComposerHarness(
            codingHarnesses: [unavailableCodex, readyClaude],
            selectedTaskProviderInstanceID: unavailableCodex.instanceID,
            hasSelectedTask: true,
            composerProviderInstanceID: nil,
            effectiveModelProviderInstanceID: nil
        )
        #expect(existingBoundUnavailable == unavailableCodex)

        let readyFallback = AppModel.resolveActiveComposerHarness(
            codingHarnesses: [unavailableCodex, readyClaude],
            selectedTaskProviderInstanceID: nil,
            hasSelectedTask: false,
            composerProviderInstanceID: nil,
            effectiveModelProviderInstanceID: nil
        )
        #expect(readyFallback?.instanceID == readyClaude.instanceID)
        #expect(
            !AppModel.canStartNewThread(
                usesT3Backend: true,
                activeHarness: unavailableCodex
            ))
        #expect(
            AppModel.canStartNewThread(
                usesT3Backend: true,
                activeHarness: readyFallback
            ))
        #expect(
            AppModel.canStartNewThread(
                usesT3Backend: false,
                activeHarness: nil
            ))
    }

    @Test func newThreadModelFallbackStaysInsideTheSelectedHarness() throws {
        let codex = makeCodingHarness(instanceID: "codex", driver: .codex)
        let claude = makeCodingHarness(instanceID: "claude-main", driver: .claudeAgent)
        var codexTask = try #require(DemoContent.tasks().first)
        codexTask.id = "thread-codex"
        codexTask.model = "gpt-history-only"
        codexTask.providerInstanceID = codex.instanceID
        var claudeTask = codexTask
        claudeTask.id = "thread-claude"
        claudeTask.model = "claude-history-only"
        claudeTask.providerInstanceID = claude.instanceID
        let catalog = [
            CodexModelOption(
                model: "gpt-catalog",
                displayName: "GPT Catalog",
                description: "",
                isDefault: true,
                defaultReasoningEffort: .high,
                supportedReasoningEfforts: [],
                providerInstanceID: codex.instanceID,
                providerDriver: codex.driver
            ),
            CodexModelOption(
                model: "claude-catalog",
                displayName: "Claude Catalog",
                description: "",
                isDefault: false,
                defaultReasoningEffort: .none,
                supportedReasoningEfforts: [],
                providerInstanceID: claude.instanceID,
                providerDriver: claude.driver
            ),
        ]

        let options = AppModel.resolveAvailableComposerModelOptions(
            modelOptions: catalog,
            tasks: [codexTask, claudeTask],
            usesT3Backend: true,
            selectedTask: nil,
            composerProviderInstanceID: claude.instanceID,
            codingHarnesses: [codex, claude]
        )

        #expect(options.map(\.model) == ["claude-catalog", "claude-history-only"])
        #expect(options.allSatisfy { $0.providerInstanceID == claude.instanceID })
        #expect(options.allSatisfy { $0.providerDriver == .claudeAgent })
    }

    @Test func emptySecureStoreOpensHostsWithoutInventingSessions() async {
        let model = AppModel(
            profileStore: InMemoryProfileStore(),
            remote: MockRemoteService()
        )
        await model.start()
        #expect(!model.isDemoMode)
        #expect(model.profiles.isEmpty)
        #expect(model.selectedProfileID == nil)
        #expect(model.projects.isEmpty)
        #expect(model.tasks.isEmpty)
        #expect(model.timeline.isEmpty)
        #expect(model.approvals.isEmpty)
        #expect(model.pendingUserInputRequests.isEmpty)
        #expect(model.connectionPhase == .disconnected)
        #expect(model.rootDestination == .hosts)
        #expect(model.activeSheet == nil)
    }

    @Test func stalePersistedDemoProfileIsRemovedInsteadOfActivated() async {
        let store = InMemoryProfileStore(profiles: [DemoContent.profile])
        let model = AppModel(
            profileStore: store,
            remote: MockRemoteService()
        )

        await model.start()

        #expect(!model.isDemoMode)
        #expect(model.profiles.isEmpty)
        #expect(model.selectedProfileID == nil)
        #expect(model.projects.isEmpty)
        #expect(model.tasks.isEmpty)
        #expect(model.rootDestination == .hosts)
        #expect(model.activeSheet == nil)
        #expect((await store.loadProfiles()).isEmpty)
    }

    @Test func removingTheLastHostReturnsToEmptyHostsWithoutDemoSessions() async throws {
        let fixture = makeRemoteFixture()
        let model = AppModel(profileStore: fixture.store, remote: RecordingRemoteService())
        await model.start()
        let profile = try #require(model.selectedProfile)

        await model.removeProfile(profile, revokeRemote: false)

        #expect(model.profiles.isEmpty)
        #expect(model.selectedProfileID == nil)
        #expect(model.projects.isEmpty)
        #expect(model.tasks.isEmpty)
        #expect(model.connectionPhase == .disconnected)
        #expect(model.rootDestination == .hosts)
        #expect(model.activeSheet == nil)
    }

    @Test func removingAnUnselectedHostPreservesTheActiveWorkspace() async throws {
        let fixture = makeRemoteFixture(includeAlternateProfile: true)
        let remote = RecordingRemoteService()
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let alternateProfileID = try #require(fixture.alternateProfileID)
        let alternateProfile = try #require(model.profiles.first { $0.id == alternateProfileID })
        let projectIDs = model.projects.map(\.id)

        await model.removeProfile(alternateProfile, revokeRemote: false)

        #expect(model.selectedProfileID == fixture.profileID)
        #expect(model.workspaceReadyProfileID == fixture.profileID)
        #expect(model.rootDestination == .workspace)
        #expect(model.projects.map(\.id) == projectIDs)
        #expect(!model.profiles.contains { $0.id == alternateProfileID })
        #expect(await remote.recordedConnectedProfileIDs() == [fixture.profileID])
    }

    @Test func failedRemoteRevocationDoesNotBlockLocalHostRemoval() async throws {
        let fixture = makeRemoteFixture()
        let model = AppModel(
            profileStore: fixture.store,
            remote: RecordingRemoteService(),
            pairingService: FailingHostPairingService()
        )
        await model.start()
        let profile = try #require(model.selectedProfile)

        await model.removeProfile(profile, revokeRemote: true)

        #expect(model.profiles.isEmpty)
        #expect(model.selectedProfileID == nil)
        #expect((await fixture.store.loadProfiles()).isEmpty)
        #expect(model.transientMessage == "Host removed locally. Revoke its access in T3 if needed.")
    }

    @Test func hostManagementIsAnExplicitWorkspaceDestination() async {
        let model = makeDemoModel()
        await model.start()
        #expect(model.rootDestination == .workspace)

        model.isManagingHosts = true
        #expect(model.rootDestination == .hosts)

        model.isManagingHosts = false
        #expect(model.rootDestination == .workspace)
    }

    @Test func openingTheSelectedHostLeavesHostManagementForItsWorkspace() async {
        let model = makeDemoModel()
        await model.start()
        model.isManagingHosts = true

        await model.openProfile(DemoContent.profileID)

        #expect(!model.isManagingHosts)
        #expect(model.selectedProfileID == DemoContent.profileID)
        #expect(model.selectedTaskID == nil)
        #expect(model.rootDestination == .workspace)
    }

    @Test func openingAnotherHostSelectsItBeforeEnteringItsWorkspace() async throws {
        let fixture = makeRemoteFixture(includeAlternateProfile: true)
        let remote = RecordingRemoteService(includeSecondProject: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let alternateProfileID = try #require(fixture.alternateProfileID)
        model.isManagingHosts = true

        await model.openProfile(alternateProfileID)

        #expect(!model.isManagingHosts)
        #expect(model.selectedProfileID == alternateProfileID)
        #expect(model.workspaceReadyProfileID == alternateProfileID)
        #expect(model.selectedTaskID == nil)
        #expect(model.rootDestination == .workspace)
        #expect(await remote.recordedConnectedProfileIDs() == [fixture.profileID, alternateProfileID])
    }

    @Test func demoApprovalCanBeResolvedWithoutNetwork() async throws {
        let model = makeDemoModel()
        await model.start()
        #expect(model.rootDestination == .workspace)
        let approval = try #require(model.approvals.first)
        await model.resolve(approval, decision: .allowOnce)
        #expect(model.approvals.isEmpty)
    }

    @Test func userInputRequestsStayTaskScopedAndSubmitNormalizedAnswers() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let remote = RecordingRemoteService(includeSecondProject: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let selectedTaskID = try #require(model.selectedTaskID)
        let request = UserInputRequest(
            id: "input-selected",
            taskID: selectedTaskID,
            createdAt: .now,
            questions: [
                UserInputQuestion(
                    id: "approach",
                    header: "Approach",
                    question: "Which implementation should I use?",
                    options: [
                        UserInputOption(
                            label: "Smallest change",
                            description: "Preserve the current interface"
                        )
                    ]
                ),
                UserInputQuestion(
                    id: "notes",
                    header: "Notes",
                    question: "Anything else?",
                    options: []
                ),
            ]
        )

        await remote.emit(.userInputUpsert(request))
        let requestDeadline = Date().addingTimeInterval(2)
        while model.pendingUserInputRequests.isEmpty, Date() < requestDeadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.pendingUserInputRequests == [request])
        #expect(model.selectedTaskUserInputRequests == [request])
        #expect(model.selectedTask?.status == .awaitingInput)

        let invalidResult = await model.resolve(
            request,
            answers: ["approach": .text("Smallest change")]
        )
        #expect(!invalidResult)
        #expect(model.pendingUserInputRequests == [request])
        #expect(
            !(await remote.recordedCommands()).contains {
                if case .resolveUserInput = $0 { return true }
                return false
            })

        let resolved = await model.resolve(
            request,
            answers: [
                "approach": .text("  Smallest change  "),
                "notes": .text(" Keep the native iPad layout "),
                "ignored": .text("not forwarded"),
            ]
        )

        #expect(resolved)
        #expect(model.pendingUserInputRequests.isEmpty)
        #expect(model.selectedTaskUserInputRequests.isEmpty)
        #expect(model.selectedTask?.status == .running)
        #expect(
            await remote.recordedCommands().last
                == .resolveUserInput(
                    taskID: selectedTaskID,
                    requestID: request.id,
                    answers: [
                        "approach": .text("Smallest change"),
                        "notes": .text("Keep the native iPad layout"),
                    ]
                ))
    }

    @Test func snapshotRestoresPendingUserInputRequests() async {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let request = UserInputRequest(
            id: "snapshot-input",
            taskID: "thread-project-test",
            createdAt: Date(timeIntervalSince1970: 1_000),
            questions: [
                UserInputQuestion(
                    id: "choice",
                    header: "Choice",
                    question: "Which direction?",
                    options: [
                        UserInputOption(label: "Native", description: "Keep the iPad layout")
                    ]
                )
            ]
        )
        let model = AppModel(
            profileStore: fixture.store,
            remote: RecordingRemoteService(
                includeSecondProject: true,
                snapshotUserInputRequests: [request]
            )
        )

        await model.start()

        #expect(model.pendingUserInputRequests == [request])
        #expect(model.selectedTaskUserInputRequests == [request])
    }

    @Test func userInputRemovalDoesNotResumeTaskWhileApprovalRemains() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let remote = RecordingRemoteService(includeSecondProject: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let selectedTaskID = try #require(model.selectedTaskID)
        let request = UserInputRequest(
            id: "input-with-approval",
            taskID: selectedTaskID,
            createdAt: .now,
            questions: [
                UserInputQuestion(
                    id: "answer",
                    header: "Answer",
                    question: "Continue?",
                    options: [],
                    multiSelect: false
                )
            ]
        )
        let approval = ApprovalRequest(
            id: "approval-with-input",
            taskID: selectedTaskID,
            kind: .command,
            title: "Approve command",
            detail: "Run the next command",
            command: nil,
            workingDirectory: nil,
            createdAt: .now,
            expiresAt: nil
        )

        await remote.emit(.approvalUpsert(approval))
        await remote.emit(.userInputUpsert(request))
        let requestDeadline = Date().addingTimeInterval(2)
        while model.pendingUserInputRequests.isEmpty, Date() < requestDeadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await remote.emit(.userInputRemoved(id: request.id))
        let removalDeadline = Date().addingTimeInterval(2)
        while !model.pendingUserInputRequests.isEmpty, Date() < removalDeadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.pendingUserInputRequests.isEmpty)
        #expect(model.approvals == [approval])
        #expect(model.selectedTask?.status == .waitingForApproval)
    }

    @Test func transportRecoveryImmediatelyRemovesHostWorkspaceState() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService()
        let model = AppModel(profileStore: fixture.store, remote: remote)

        #expect(model.rootDestination == .loading)
        await model.start()
        #expect(model.rootDestination == .workspace)
        #expect(model.workspaceReadyProfileID == fixture.profileID)
        #expect(!model.projects.isEmpty)

        await remote.emitConnectionPhase(.reconnecting(attempt: 1))
        let deadline = Date().addingTimeInterval(2)
        while model.workspaceReadyProfileID != nil, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.rootDestination == .hosts)
        #expect(!model.canDisplayWorkspace)
        #expect(!model.canUseWorkspace)
        #expect(model.workspaceReadyProfileID == nil)
        #expect(model.projects.isEmpty)
        #expect(model.tasks.isEmpty)
        #expect(model.timeline.isEmpty)
        #expect(model.modelOptions.isEmpty)
        await remote.emit(
            .projects([
                CodexProject(
                    id: "late-project",
                    profileID: fixture.profileID,
                    name: "Late stale event",
                    rootPath: "/srv/late",
                    taskCount: 0,
                    isFavorite: false
                )
            ]))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.projects.isEmpty)
        #expect(!(await model.createTask(prompt: "must stay local")))
        #expect((await remote.recordedMutatingCommands()).isEmpty)
    }

    @Test func failedInitialSelectedTaskReadRestartsWithFreshHostState() async {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(
            includeSecondProject: true,
            failingCommand: .listTimeline,
            failingWireError: T3WorkspaceError(
                code: "fetch_failed",
                message: "Selected task history is unavailable",
                retryable: true
            )
        )
        let model = AppModel(
            profileStore: fixture.store,
            remote: remote
        )

        await model.start()
        let deadline = Date().addingTimeInterval(1)
        while model.connectionPhase.isOnline, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.rootDestination == .hosts)
        #expect(model.workspaceReadyProfileID == nil)
        #expect(model.projects.isEmpty)
        #expect(model.tasks.isEmpty)
        #expect(model.timeline.isEmpty)
        #expect(model.modelOptions.isEmpty)
        #expect(await remote.recordedDisconnectCount() == 0)
        #expect(await remote.recordedRestartCount() == 1)
        guard case .reconnecting = model.connectionPhase else {
            Issue.record("Expected the unusable host to restart its supervised connection")
            return
        }
    }

    @Test func foregroundResumeReusesHealthyTransportAndAdoptsFreshHostState() async {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let remote = RecordingRemoteService(includeSecondProject: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        #expect(await remote.recordedConnectedProfileIDs() == [fixture.profileID])
        let initialSnapshotCount = await remote.recordedSnapshotCount()
        model.isManagingHosts = true
        await model.openProfile(fixture.profileID)
        model.selectNewThreadLocation(.newWorktree(baseBranch: "develop"))
        model.composerText = "Keep this new-thread draft"
        #expect(model.selectedTaskID == nil)
        #expect(model.newThreadLocation == .newWorktree(baseBranch: "develop"))
        let initialTaskDetailCount = await remote.recordedCommands().filter {
            if case .loadTask = $0 { true } else { false }
        }.count

        await model.resumeFromBackground()

        #expect(await remote.recordedConnectedProfileIDs() == [fixture.profileID])
        let commands = await remote.recordedCommands()
        #expect(await remote.recordedSnapshotCount() == initialSnapshotCount + 1)
        #expect(commands.filter(\.hasSideEffects).isEmpty)
        #expect(model.workspaceReadyProfileID == fixture.profileID)
        #expect(model.selectedTaskID == nil)
        #expect(model.newThreadLocation == .newWorktree(baseBranch: "develop"))
        #expect(model.composerText == "Keep this new-thread draft")
        #expect(
            commands.filter {
                if case .loadTask = $0 { true } else { false }
            }.count == initialTaskDetailCount)
    }

    @Test func unknownHostNotificationIsAcknowledgedWithoutRebuildingWorkspace() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService()
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        let projects = model.projects
        let initialSnapshotCount = await remote.recordedSnapshotCount()
        await remote.emit(
            SequencedT3WorkspaceEvent(
                sequence: 1,
                event: .unknown(
                    method: "app/list/updated",
                    payload: .object([
                        "method": .string("app/list/updated"),
                        "params": .string(String(repeating: "x", count: 3_000_000)),
                    ])
                )
            ))

        let deadline = Date().addingTimeInterval(2)
        while !(await remote.recordedAcknowledgedSequences()).contains(1), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(await remote.recordedAcknowledgedSequences() == [1])
        #expect(await remote.recordedSnapshotCount() == initialSnapshotCount)
        #expect(await remote.recordedDisconnectCount() == 0)
        #expect(model.workspaceSyncPhase == .live)
        #expect(model.projects == projects)
    }

    @Test func eventBurstAcknowledgesOnlyTheLatestAppliedSequence() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService()
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        for sequence in 1...24 {
            await remote.emit(
                SequencedT3WorkspaceEvent(
                    sequence: sequence,
                    event: .notice("event-\(sequence)")
                ))
        }

        let deadline = Date().addingTimeInterval(2)
        while (await remote.recordedAcknowledgedSequences()).last != 24, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let acknowledgements = await remote.recordedAcknowledgedSequences()
        #expect(acknowledgements.last == 24)
        #expect(acknowledgements.count < 24)
        #expect(model.transientMessage == "event-24")
    }

    @Test func terminalChunksRenderInBoundedBatches() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(includeTerminalSession: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let terminalID = try #require(model.selectedTerminal?.id)
        let initialRevision = model.terminalOutputRevision

        for sequence in 1...24 {
            await remote.emit(
                SequencedT3WorkspaceEvent(
                    sequence: sequence,
                    event: .terminalChunk(
                        TerminalChunk(
                            sessionID: terminalID,
                            sequence: sequence,
                            text: "\(sequence),"
                        ))
                ))
        }

        let expected = (1...24).map { "\($0)," }.joined()
        let deadline = Date().addingTimeInterval(2)
        while model.terminalBuffers[terminalID] != expected, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.terminalBuffers[terminalID] == expected)
        #expect(model.terminalEmulatorBuffers[terminalID]?.text == expected)
        #expect(model.terminalOutputRevision - initialRevision < 24)
    }

    @Test func timelineHistoriesStayTaskScopedAndEvictOnlyQuiescentUnrelatedTasks() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let remote = RecordingRemoteService(includeSecondProject: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let selectedTaskID = try #require(model.selectedTaskID)

        func item(_ id: String, taskID: String, sequence: Int) -> TimelineItem {
            TimelineItem(
                id: id,
                taskID: taskID,
                sequence: sequence,
                kind: .assistantMessage,
                body: id,
                createdAt: Date(timeIntervalSince1970: TimeInterval(sequence)),
                state: .succeeded,
                metadata: [:]
            )
        }

        await remote.emit(.timelineUpsert(item("later", taskID: selectedTaskID, sequence: 20)))
        await remote.emit(.timelineUpsert(item("earlier", taskID: selectedTaskID, sequence: 10)))
        await remote.emit(.timelineUpsert(item("idle", taskID: "idle-unrelated", sequence: 1)))
        await remote.emit(
            .taskPatch(
                id: "thread-project-other",
                title: nil,
                status: .running,
                currentTurnID: "turn-running"
            ))
        await remote.emit(.timelineUpsert(item("running", taskID: "thread-project-other", sequence: 1)))
        let approval = ApprovalRequest(
            id: "approval-retained",
            taskID: "approval-task",
            kind: .command,
            title: "Approval",
            detail: "Keep its history while awaiting input",
            command: nil,
            workingDirectory: nil,
            createdAt: .now,
            expiresAt: nil
        )
        await remote.emit(.approvalUpsert(approval))
        await remote.emit(.timelineUpsert(item("approval", taskID: approval.taskID, sequence: 1)))

        let deadline = Date().addingTimeInterval(2)
        while model.timelineItems(for: approval.taskID).isEmpty, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.timelineItems(for: selectedTaskID).map(\.id) == ["earlier", "later"])
        #expect(model.timelineItems(for: "idle-unrelated").isEmpty)
        #expect(model.timelineItems(for: "thread-project-other").map(\.id) == ["running"])
        #expect(model.timelineItems(for: approval.taskID).map(\.id) == ["approval"])

        await remote.emit(
            .taskPatch(
                id: "thread-project-other",
                title: nil,
                status: .completed,
                currentTurnID: nil
            ))
        let evictionDeadline = Date().addingTimeInterval(2)
        while !model.timelineItems(for: "thread-project-other").isEmpty, Date() < evictionDeadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.timelineItems(for: "thread-project-other").isEmpty)
        #expect(model.timelineItems(for: approval.taskID).map(\.id) == ["approval"])
    }

    @Test func malformedKnownHostEventRequiresAFreshSnapshot() async {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService()
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        let initialSnapshotCount = await remote.recordedSnapshotCount()
        await remote.emit(
            SequencedT3WorkspaceEvent(
                sequence: 1,
                event: .malformed(method: "thread.updated")
            ))

        let deadline = Date().addingTimeInterval(2)
        while await remote.recordedSnapshotCount() == initialSnapshotCount, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        while model.workspaceSyncPhase != .live, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(await remote.recordedSnapshotCount() == initialSnapshotCount + 1)
        #expect(await remote.recordedAcknowledgedSequences().isEmpty)
        #expect(await remote.recordedDisconnectCount() == 0)
        #expect(model.workspaceSyncPhase == .live)
    }

    @Test func authenticatedHelloDoesNotRegressToAStaleConnectingPhase() async {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(readyBeforeConnectedPhase: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)

        await model.start()

        #expect(model.connectionPhase == .connected)
        #expect(model.workspaceReadyProfileID == fixture.profileID)
        #expect(model.workspaceSyncPhase == .live)
        #expect(await remote.recordedSnapshotCount() == 1)
    }

    @Test func eventArrivingDuringSnapshotIsAppliedOnce() async throws {
        let fixture = makeRemoteFixture()
        let liveProject = CodexProject(
            id: "project-during-snapshot",
            profileID: fixture.profileID,
            name: "Arrived During Snapshot",
            rootPath: "/srv/project-during-snapshot",
            taskCount: 0,
            isFavorite: false
        )
        let remote = RecordingRemoteService(
            eventDuringSnapshot: SequencedT3WorkspaceEvent(
                sequence: 1,
                event: .projects([liveProject])
            ))
        let model = AppModel(profileStore: fixture.store, remote: remote)

        await model.start()
        let deadline = Date().addingTimeInterval(2)
        while !(await remote.recordedAcknowledgedSequences()).contains(1), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.projects.filter { $0.id == liveProject.id }.count == 1)
        #expect(await remote.recordedAcknowledgedSequences() == [1])
    }

    @Test func burstArrivingDuringSnapshotCoalescesToLatestTimelineRevision() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let taskID = "thread-project-test"
        let itemID = "assistant-during-snapshot"
        let burst = (1...120).map { sequence in
            SequencedT3WorkspaceEvent(
                sequence: sequence,
                event: .timelineUpsert(
                    TimelineItem(
                        id: itemID,
                        taskID: taskID,
                        sequence: sequence,
                        kind: .assistantMessage,
                        body: String(repeating: "x", count: sequence),
                        createdAt: Date(timeIntervalSince1970: 1),
                        state: sequence == 120 ? .succeeded : .streaming,
                        metadata: [:]
                    ))
            )
        }
        let remote = RecordingRemoteService(
            includeSecondProject: true,
            eventsDuringSnapshot: burst
        )
        let model = AppModel(profileStore: fixture.store, remote: remote)

        await model.start()
        let deadline = Date().addingTimeInterval(2)
        while (await remote.recordedAcknowledgedSequences()).last != 120, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let item = try #require(model.timelineItems(for: taskID).first { $0.id == itemID })
        #expect(item.body == String(repeating: "x", count: 120))
        #expect(item.state == .succeeded)
        #expect(await remote.recordedAcknowledgedSequences().last == 120)
        #expect(await remote.recordedDisconnectCount() == 0)
        #expect(await remote.recordedRestartCount() == 0)
        #expect(model.connectionPhase == .connected)
        #expect(model.workspaceSyncPhase == .live)
    }

    @Test func connectionReadyDoesNotSynchronizeAfterProfileChangesDuringProfileSave() async throws {
        let fixture = makeRemoteFixture(includeAlternateProfile: true)
        let alternateProfileID = try #require(fixture.alternateProfileID)
        let profiles = await fixture.store.loadProfiles()
        let loadedPrimaryCredential = await fixture.store.credential(for: fixture.profileID)
        let loadedAlternateCredential = await fixture.store.credential(for: alternateProfileID)
        let primaryCredential = try #require(loadedPrimaryCredential)
        let alternateCredential = try #require(loadedAlternateCredential)
        let store = PausingProfileStore(
            profiles: profiles,
            credentials: [
                fixture.profileID: primaryCredential,
                alternateProfileID: alternateCredential,
            ],
            pausedSaveOrdinal: 1
        )
        let remote = FreshHostRaceRemoteService()
        let model = AppModel(profileStore: store, remote: remote)

        await model.start()
        await store.waitForPausedProfileSave()
        await model.selectProfile(alternateProfileID)
        #expect(await remote.connectedProfileIDs() == [fixture.profileID, alternateProfileID])

        await store.resumePausedProfileSave()
        let deadline = Date().addingTimeInterval(2)
        while model.workspaceReadyProfileID != alternateProfileID, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.selectedProfileID == alternateProfileID)
        #expect(model.workspaceReadyProfileID == alternateProfileID)
        #expect(model.workspaceSyncPhase == .live)
        #expect(await remote.snapshotCount() == 1)
    }

    @Test func staleSameProfileSnapshotCannotMarkNewGenerationLiveOrSuppressItsSync() async throws {
        let fixture = makeRemoteFixture()
        let remote = FreshHostRaceRemoteService(pausesFirstSnapshotAdoption: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)

        await model.start()
        await remote.waitForFirstSnapshotAdoption()
        await model.resumeFromBackground()
        #expect(await remote.connectedProfileIDs() == [fixture.profileID])
        #expect(model.workspaceReadyProfileID == fixture.profileID)
        #expect(model.workspaceSyncPhase == .live)
        #expect(await remote.snapshotCount() == 2)

        await remote.resumeFirstSnapshotAdoption()
        try? await Task.sleep(for: .milliseconds(30))

        #expect(model.workspaceReadyProfileID == fixture.profileID)
        #expect(model.workspaceSyncPhase == .live)
        #expect(await remote.snapshotCount() == 2)
    }

    @Test func latestRapidHostSelectionWinsWithoutConnectingTheSupersededHost() async throws {
        let fixture = makeRemoteFixture(includeAlternateProfile: true)
        let remote = RecordingRemoteService(disconnectDelay: .milliseconds(150))
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let alternateProfileID = try #require(fixture.alternateProfileID)

        let firstSelection = Task { await model.selectProfile(alternateProfileID) }
        let deadline = Date().addingTimeInterval(2)
        while await remote.recordedDisconnectCount() == 0, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await remote.recordedDisconnectCount() == 1)

        let latestSelection = Task { await model.selectProfile(fixture.profileID) }
        await firstSelection.value
        await latestSelection.value

        #expect(model.selectedProfileID == fixture.profileID)
        #expect(model.workspaceReadyProfileID == fixture.profileID)
        #expect(model.rootDestination == .workspace)
        #expect(await remote.recordedConnectedProfileIDs() == [fixture.profileID, fixture.profileID])
    }

    @Test func lateOldHostEventCannotRepopulateStateDuringProfileTransition() async throws {
        let fixture = makeRemoteFixture(includeAlternateProfile: true)
        let remote = RecordingRemoteService(disconnectDelay: .milliseconds(150))
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let alternateProfileID = try #require(fixture.alternateProfileID)

        let transition = Task { await model.selectProfile(alternateProfileID) }
        let deadline = Date().addingTimeInterval(2)
        while await remote.recordedDisconnectCount() == 0, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await remote.recordedDisconnectCount() == 1)

        await remote.emit(.notice("late old-host notice"))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(model.transientMessage != "late old-host notice")

        await transition.value
        #expect(model.selectedProfileID == alternateProfileID)
        #expect(model.workspaceReadyProfileID == alternateProfileID)
        #expect(model.transientMessage != "late old-host notice")
    }

    @Test func selectedHostIsRestoredAfterAColdModelRelaunch() async throws {
        let fixture = makeRemoteFixture(includeAlternateProfile: true)
        let alternateProfileID = try #require(fixture.alternateProfileID)
        let firstLaunch = AppModel(
            profileStore: fixture.store,
            remote: RecordingRemoteService()
        )
        await firstLaunch.start()
        await firstLaunch.selectProfile(alternateProfileID)
        #expect(firstLaunch.selectedProfileID == alternateProfileID)

        let relaunched = AppModel(
            profileStore: fixture.store,
            remote: RecordingRemoteService()
        )
        await relaunched.start()

        #expect(relaunched.selectedProfileID == alternateProfileID)
        #expect(relaunched.workspaceReadyProfileID == alternateProfileID)
        #expect(relaunched.rootDestination == .workspace)
    }

    @Test func relatedSubagentThreadsStayOutOfThePrimaryTaskList() async throws {
        let model = makeDemoModel()
        await model.start()
        let parentID = try #require(model.selectedTaskID)

        #expect(model.filteredTasks.count == 3)
        #expect(model.filteredTasks.allSatisfy { !$0.isSubagent })
        let subagents = model.tasks.filter { $0.parentTaskID == parentID }
        #expect(subagents.count == 2)
        #expect(subagents.allSatisfy { $0.status == .idle })
        #expect(model.selectedTaskSubagentStatuses["thread-demo-agent-active"] == .running)
        #expect(model.selectedTaskSubagentStatuses["thread-demo-agent-done"] == .completed)
        let active = try #require(subagents.first { $0.id == "thread-demo-agent-active" })
        let done = try #require(subagents.first { $0.id == "thread-demo-agent-done" })
        #expect(model.subagentLifecycleStatus(for: active) == .running)
        #expect(model.subagentLifecycleStatus(for: done) == .completed)
        #expect(model.timelineItems(for: active.id).map(\.taskID).allSatisfy { $0 == active.id })
        #expect(
            model.timelineItems(for: active.id).contains {
                $0.kind == .assistantMessage && $0.body.contains("Inspector findings")
            })

        try await model.loadSubagentOutput(taskID: active.id)

        #expect(model.selectedTaskID == parentID)
        #expect(model.selectedTaskSubagents.map(\.id).contains(active.id))
    }

    @Test func subagentOutputLoadsFromItsRemoteThreadWithoutChangingParentSelection() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let remote = RecordingRemoteService(
            includeSecondProject: true,
            includeSubagentOutput: true
        )
        let model = AppModel(profileStore: fixture.store, remote: remote)

        await model.start()

        let parentTaskID = try #require(model.selectedTaskID)
        let subagent = try #require(model.selectedTaskSubagents.first)
        #expect(model.timelineItems(for: subagent.id).isEmpty)

        try await model.loadSubagentOutput(taskID: subagent.id)

        #expect(model.selectedTaskID == parentTaskID)
        #expect(model.selectedTask?.id == parentTaskID)
        #expect(
            model.timelineItems(for: subagent.id).map(\.body) == [
                "Remote child-thread output loaded without selecting the child."
            ])
        #expect(await remote.recordedCommands().contains(.listTimeline(taskID: subagent.id)))
    }

    @Test func switchingTasksRestoresEachComposerDraftAndAttachments() async throws {
        let model = makeDemoModel()
        await model.start()
        let selectedTaskID = try #require(model.selectedTaskID)
        let otherTask = try #require(model.tasks.first { $0.id != selectedTaskID })

        model.composerText = "Keep this draft task-scoped"
        #expect(
            model.addComposerAttachment(
                name: "notes.txt",
                data: Data("draft attachment".utf8),
                mimeType: "text/plain"
            ))

        await model.selectTask(otherTask.id)

        #expect(model.composerText.isEmpty)
        #expect(model.composerAttachments.isEmpty)

        model.composerText = "Other task draft"
        await model.selectTask(selectedTaskID)

        #expect(model.composerText == "Keep this draft task-scoped")
        #expect(model.composerAttachments.map(\.name) == ["notes.txt"])

        await model.selectTask(otherTask.id)
        #expect(model.composerText == "Other task draft")
    }

    @Test func composerDraftCacheEvictsTheLeastRecentlyUsedInactiveDraft() async throws {
        let model = AppModel(
            profileStore: InMemoryProfileStore(),
            remote: MockRemoteService(),
            usesDemoContent: true,
            composerDraftCacheLimit: 2
        )
        await model.start()

        let firstTaskID = try #require(model.selectedTaskID)
        let taskIDs = model.tasks
            .filter { $0.projectID == model.selectedProjectID && !$0.isSubagent }
            .map(\.id)
        let secondTaskID = try #require(taskIDs.first { $0 != firstTaskID })
        let thirdTaskID = try #require(
            taskIDs.first {
                $0 != firstTaskID && $0 != secondTaskID
            })

        model.composerText = "First draft"
        #expect(
            model.addComposerAttachment(
                name: "first.txt",
                data: Data("first attachment".utf8),
                mimeType: "text/plain"
            ))
        await model.selectTask(secondTaskID)

        model.composerText = "Second draft"
        #expect(
            model.addComposerAttachment(
                name: "second.txt",
                data: Data("second attachment".utf8),
                mimeType: "text/plain"
            ))
        await model.selectTask(firstTaskID)
        #expect(model.composerText == "First draft")

        await model.selectTask(thirdTaskID)
        model.composerText = "Third draft"
        #expect(
            model.addComposerAttachment(
                name: "third.txt",
                data: Data("third attachment".utf8),
                mimeType: "text/plain"
            ))
        await model.selectTask(firstTaskID)

        #expect(model.composerText == "First draft")
        #expect(model.composerAttachments.map(\.name) == ["first.txt"])

        await model.selectTask(secondTaskID)
        #expect(model.composerText.isEmpty)
        #expect(model.composerAttachments.isEmpty)

        await model.selectTask(thirdTaskID)
        #expect(model.composerText == "Third draft")
        #expect(model.composerAttachments.map(\.name) == ["third.txt"])
    }

    @Test func composerRunSelectionsUseTaskModelAndSafeDefaults() async throws {
        let model = makeDemoModel()
        await model.start()
        let selectedTask = try #require(model.selectedTask)

        #expect(model.composerModel == nil)
        #expect(model.effectiveComposerModel == selectedTask.model)
        #expect(model.effectiveComposerReasoningEffort == .high)
        #expect(model.availableComposerReasoningEfforts == [.low, .medium, .high, .xhigh, .ultra])
        #expect(model.selectedTaskTokenUsage?.percentUsed == 16)
        #expect(model.composerSandboxMode == .workspaceWrite)
        #expect(model.composerApprovalPolicy == .onRequest)
        #expect(model.composerPermissionMode == .askForApproval)
        #expect(model.composerSupportsFastMode)
        #expect(!model.composerFastModeEnabled)

        model.setComposerFastMode(true)
        #expect(model.composerFastModeEnabled)
        #expect(model.effectiveComposerServiceTier == "priority")

        model.composerModel = "gpt-5.4"
        model.composerReasoningEffort = .xhigh
        model.composerSandboxMode = .readOnly
        model.composerApprovalPolicy = .untrusted

        #expect(model.effectiveComposerModel == "gpt-5.4")
        #expect(model.effectiveComposerReasoningEffort == .xhigh)
        #expect(model.composerSandboxMode == .readOnly)
        #expect(model.composerApprovalPolicy == .untrusted)

        model.composerReasoningEffort = .ultra
        model.selectComposerModel("gpt-5.6-terra")
        #expect(model.effectiveComposerModel == "gpt-5.6-terra")
        #expect(model.effectiveComposerReasoningEffort == .high)
        #expect(model.composerFastModeEnabled)
    }

    @Test func missingModelCatalogDoesNotInventReasoningChoices() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(includeModelCatalog: false)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        #expect(model.modelOptions.isEmpty)
        #expect(model.effectiveComposerReasoningEffort == nil)
        #expect(model.availableComposerReasoningEfforts.isEmpty)
        #expect(await remote.recordedDisconnectCount() == 0)
        #expect(await remote.recordedRestartCount() == 0)
        #expect(model.rootDestination == .workspace)
    }

    @Test func authoritativeEmptyReasoningCatalogDoesNotExposeFallbackOverrides() async {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(
            includeModelCatalog: true,
            modelReasoningEfforts: []
        )
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        #expect(model.modelOptions.count == 1)
        #expect(model.availableComposerReasoningEfforts.isEmpty)

        model.selectComposerModel("gpt-5.4")
        #expect(model.composerReasoningEffort == nil)
    }

    @Test func selectingModelExplicitlyAdoptsItsCatalogReasoningDefault() async {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let remote = RecordingRemoteService(includeSecondProject: true, includeModelCatalog: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        #expect(model.selectedTask != nil)
        #expect(model.composerReasoningEffort == nil)

        model.selectComposerModel("gpt-5.4")
        model.composerServiceTier = "priority"

        #expect(model.composerModel == "gpt-5.4")
        #expect(model.composerReasoningEffort == .high)

        model.clearComposerModelOverride()

        #expect(model.composerModel == nil)
        #expect(model.composerReasoningEffort == .high)
        #expect(model.composerServiceTier == nil)
    }

    @Test func permissionModesMapToConservativeBackendOverrides() async {
        let model = makeDemoModel()
        await model.start()

        model.selectComposerPermissionMode(.approveForMe)
        #expect(model.composerSandboxOverride == .workspaceWrite)
        #expect(model.composerApprovalOverride == .untrusted)

        model.selectComposerPermissionMode(.fullAccess)
        #expect(model.composerSandboxOverride == .dangerFullAccess)
        #expect(model.composerApprovalOverride == .never)

        model.selectComposerPermissionMode(.custom)
        #expect(model.composerSandboxOverride == nil)
        #expect(model.composerApprovalOverride == nil)
    }

    @Test func t3BackendOffersAndEnforcesTheFourProviderNeutralRuntimeModes() {
        let model = AppModel(
            profileStore: InMemoryProfileStore(),
            remote: T3SessionClient(pollInterval: nil)
        )

        #expect(
            model.availableComposerPermissionModes == [
                .supervised,
                .autoAcceptEdits,
                .automatic,
                .fullAccess,
            ])
        #expect(model.composerPermissionMode == .autoAcceptEdits)

        model.selectComposerPermissionMode(.supervised)
        #expect(model.composerSandboxOverride == .readOnly)
        #expect(model.composerApprovalOverride == .onRequest)

        model.selectComposerPermissionMode(.automatic)
        #expect(model.composerSandboxOverride == .workspaceWrite)
        #expect(model.composerApprovalOverride == .untrusted)

        model.selectComposerPermissionMode(.custom)

        #expect(model.composerPermissionMode == .autoAcceptEdits)
        #expect(model.composerSandboxOverride == .workspaceWrite)
        #expect(model.composerApprovalOverride == .onRequest)
    }

    @Test func t3SameProjectNewThreadBindsTheDefaultHarnessBeforeFilteringModels() async throws {
        let model = AppModel(
            profileStore: InMemoryProfileStore(),
            remote: T3SessionClient(pollInterval: nil),
            usesDemoContent: true
        )
        await model.start()

        await model.selectComposerContext(try #require(model.selectedProjectID))

        #expect(model.selectedTaskID == nil)
        #expect(model.activeComposerHarness?.instanceID == "codex")
        #expect(
            model.availableComposerModelOptions.map(\.displayName) == [
                "5.6 Sol", "5.6 Terra", "5.6 Luna",
            ])
        #expect(model.effectiveComposerModelOption?.displayName == "5.6 Sol")
    }

    @Test func t3BackendAdvertisesWiredPlanActions() async {
        let live = AppModel(
            profileStore: InMemoryProfileStore(),
            remote: T3SessionClient(pollInterval: nil)
        )
        let demo = makeDemoModel()
        await demo.start()

        #expect(live.supportsPlanActions)
        #expect(demo.supportsPlanActions)
    }

    @Test func t3BackendRejectsNonImageAttachmentsBeforeSending() {
        let model = AppModel(
            profileStore: InMemoryProfileStore(),
            remote: T3SessionClient(pollInterval: nil)
        )

        #expect(
            !model.addComposerAttachment(
                name: "notes.txt",
                data: Data("not an image".utf8),
                mimeType: "text/plain"
            ))
        #expect(model.composerAttachments.isEmpty)
        #expect(model.alert?.title == String(localized: "Image required"))

        #expect(
            model.addComposerAttachment(
                name: "diagram.png",
                data: Data([0x89, 0x50, 0x4E, 0x47]),
                mimeType: "image/png"
            ))
        #expect(model.composerAttachments.map(\.name) == ["diagram.png"])
    }

    @Test func customPermissionModeForwardsNullOverridesToTheHost() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService()
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        model.selectComposerPermissionMode(.custom)
        model.composerText = "Use config.toml permissions"
        await model.sendComposer()

        #expect(
            await remote.recordedMutatingCommands().first
                == .createTask(
                    projectID: fixture.projectID,
                    prompt: "Use config.toml permissions",
                    model: nil,
                    reasoningEffort: .high,
                    serviceTier: nil,
                    sandboxMode: nil,
                    approvalPolicy: nil,
                    baseBranch: "main",
                    createWorktree: false,
                    attachments: []
                ))
    }

    @Test func customPermissionModeSurvivesAComposerContextChange() async throws {
        let model = makeDemoModel()
        await model.start()
        let selectedTaskID = try #require(model.selectedTaskID)
        let otherTask = try #require(model.tasks.first { $0.id != selectedTaskID })

        model.selectComposerPermissionMode(.fullAccess)
        model.selectComposerPermissionMode(.custom)
        await model.selectTask(otherTask.id)

        #expect(model.composerPermissionMode == .custom)
        #expect(model.composerSandboxOverride == nil)
        #expect(model.composerApprovalOverride == nil)
    }

    @Test func fullAccessDoesNotCarryIntoAnotherComposerContext() async throws {
        let model = makeDemoModel()
        await model.start()
        let selectedTaskID = try #require(model.selectedTaskID)
        let otherTask = try #require(model.tasks.first { $0.id != selectedTaskID })

        model.composerSandboxMode = .dangerFullAccess
        await model.selectTask(otherTask.id)

        #expect(model.composerSandboxMode == .workspaceWrite)
    }

    @Test func explicitReasoningSelectionIsRememberedAndSentForItsThread() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let remote = RecordingRemoteService(includeSecondProject: true, includeModelCatalog: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let selectedTaskID = try #require(model.selectedTaskID)

        #expect(model.composerReasoningEffort == nil)
        model.selectComposerReasoningEffort(.xhigh)

        await model.beginNewThread()

        #expect(model.selectedTaskID == nil)
        #expect(model.composerReasoningEffort == .high)

        await model.selectTask(selectedTaskID)
        #expect(model.composerReasoningEffort == .xhigh)

        model.composerText = "Continue with the remembered effort"
        await model.sendComposer()

        #expect(
            await remote.recordedMutatingCommands().last
                == .sendMessage(
                    taskID: selectedTaskID,
                    text: "Continue with the remembered effort",
                    model: nil,
                    reasoningEffort: .xhigh,
                    serviceTier: nil,
                    sandboxMode: .workspaceWrite,
                    approvalPolicy: .onRequest,
                    attachments: []
                ))
    }

    @Test func selectingComposerContextPreservesDraftAndRunSelectionsForNewTask() async throws {
        let model = makeDemoModel()
        await model.start()
        let projectID = try #require(model.selectedProjectID)

        model.composerText = "Continue in this project"
        #expect(
            model.addComposerAttachment(
                name: "context.txt",
                data: Data("context".utf8),
                mimeType: "text/plain"
            ))
        model.composerModel = "gpt-5.4"
        model.composerReasoningEffort = .xhigh
        model.composerSandboxMode = .readOnly
        model.composerApprovalPolicy = .untrusted

        await model.selectComposerContext(projectID)

        #expect(model.selectedProjectID == projectID)
        #expect(model.selectedTaskID == nil)
        #expect(model.composerText == "Continue in this project")
        #expect(model.composerAttachments.map(\.name) == ["context.txt"])
        #expect(model.composerModel == "gpt-5.4")
        #expect(model.composerSandboxMode == .readOnly)
        #expect(model.composerApprovalPolicy == .untrusted)
    }

    @Test func newThreadActionStashesTheSelectedTaskDraft() async throws {
        let model = makeDemoModel()
        await model.start()
        let selectedTaskID = try #require(model.selectedTaskID)

        model.composerText = "Keep this task draft"
        await model.beginNewThread()

        #expect(model.selectedTaskID == nil)
        #expect(model.composerText.isEmpty)
        #expect(model.newThreadLocation == .currentBranch("main"))
        #expect(model.newThreadBaseBranch == "main")

        await model.selectTask(selectedTaskID)
        #expect(model.composerText == "Keep this task draft")
    }

    @Test func worktreeSelectionIsForwardedWhenTheFirstMessageCreatesAThread() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService()
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        model.selectNewThreadLocation(.newWorktree(baseBranch: "develop"))
        model.composerText = "Build in isolation"
        await model.sendComposer()

        #expect(model.selectedProjectID == "project-worktree")
        #expect(model.selectedTask?.isWorktree == true)
        #expect(model.selectedTask?.gitBranch == "develop")
        #expect(
            await remote.recordedMutatingCommands().first
                == .createTask(
                    projectID: fixture.projectID,
                    prompt: "Build in isolation",
                    model: nil,
                    reasoningEffort: .high,
                    serviceTier: nil,
                    sandboxMode: .workspaceWrite,
                    approvalPolicy: .onRequest,
                    baseBranch: "develop",
                    createWorktree: true,
                    attachments: []
                ))
        #expect(model.newThreadLocation == .currentBranch("main"))
    }

    @Test func explicitNewThreadRefreshesAndResetsToTheHostsCurrentBranch() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(gitContexts: [
            ProjectGitContext(
                projectID: fixture.projectID,
                currentBranch: "main",
                branches: ["main", "develop"],
                supportsWorktrees: true
            ),
            ProjectGitContext(
                projectID: fixture.projectID,
                currentBranch: "release",
                branches: ["release", "develop"],
                supportsWorktrees: true
            ),
        ])
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        model.selectNewThreadLocation(.newWorktree(baseBranch: "develop"))
        #expect(model.newThreadLocation == .newWorktree(baseBranch: "develop"))

        await model.beginNewThread()

        #expect(model.projectGitContext?.currentBranch == "release")
        #expect(model.newThreadLocation == .currentBranch("release"))
        #expect(model.newThreadBaseBranch == "release")
        #expect(!model.newThreadUsesWorktree)
    }

    @Test func newThreadLocationRejectsUnavailableBranchesAndUsesProjectDirectoryWithoutGit() async {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(gitContexts: [
            ProjectGitContext(
                projectID: fixture.projectID,
                currentBranch: nil,
                branches: [],
                supportsWorktrees: false
            )
        ])
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        #expect(model.newThreadLocation == .projectDirectory)
        #expect(model.newThreadBaseBranch == nil)
        #expect(!model.newThreadUsesWorktree)

        model.selectNewThreadLocation(.newWorktree(baseBranch: "missing"))
        #expect(model.newThreadLocation == .projectDirectory)
        model.selectNewThreadLocation(.currentBranch("missing"))
        #expect(model.newThreadLocation == .projectDirectory)
    }

    @Test func archivingRemovesTheThreadFromTheActiveSidebar() async throws {
        let model = makeDemoModel()
        await model.start()
        let task = try #require(model.tasks.first(where: { $0.id == "thread-demo-2" }))
        await model.selectTask(task.id)

        await model.setArchived(true, task: task)

        #expect(!model.filteredTasks.contains(where: { $0.id == task.id }))
        #expect(model.selectedTaskID == nil)
    }

    @Test func reselectingTheCurrentSidebarProjectKeepsTheCurrentTask() async throws {
        let model = makeDemoModel()
        await model.start()
        let projectID = try #require(model.selectedProjectID)
        let taskID = try #require(model.selectedTaskID)

        await model.selectProject(projectID)

        #expect(model.selectedTaskID == taskID)
    }

    @Test func sendingComposerWithoutTaskCreatesExactlyOneConfiguredRemoteTask() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(includeModelCatalog: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        #expect(model.selectedTaskID == nil)

        model.composerText = "  Build the iPad interaction  "
        #expect(
            model.addComposerAttachment(
                name: "interaction.txt",
                data: Data("temporary controls".utf8),
                mimeType: "text/plain"
            ))
        model.selectComposerModel("gpt-5.4")
        model.selectComposerReasoningEffort(.xhigh)
        model.setComposerFastMode(true)
        model.composerSandboxMode = .readOnly
        model.composerApprovalPolicy = .untrusted

        await model.sendComposer()

        #expect(model.selectedTaskID == "thread-created")
        #expect(model.composerText.isEmpty)
        #expect(model.composerAttachments.isEmpty)
        let mutatingCommands = await remote.recordedMutatingCommands()
        #expect(
            mutatingCommands == [
                .createTask(
                    projectID: fixture.projectID,
                    prompt: "Build the iPad interaction",
                    model: "gpt-5.4",
                    reasoningEffort: .xhigh,
                    serviceTier: "priority",
                    sandboxMode: .readOnly,
                    approvalPolicy: .untrusted,
                    baseBranch: "main",
                    createWorktree: false,
                    attachments: [
                        T3Attachment(
                            name: "interaction.txt",
                            mimeType: "text/plain",
                            base64: Data("temporary controls".utf8).base64URLEncodedString()
                        )
                    ]
                )
            ])
    }

    @Test func newlyCreatedTaskHydratesItsConversationWithoutReselection() async {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(
            createdTaskTimelineText: "Build the iPad interaction"
        )
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        model.composerText = "Build the iPad interaction"
        await model.sendComposer()

        #expect(model.selectedTaskID == "thread-created")
        #expect(model.selectedTaskDetailsState == .loaded)
        #expect(model.selectedTaskTimeline.map(\.body) == ["Build the iPad interaction"])
        let commands = await remote.recordedCommands()
        #expect(commands.contains(.loadTask(taskID: "thread-created")))
        #expect(commands.contains(.listTimeline(taskID: "thread-created")))
    }

    @Test func failedAutoCreateRestoresComposerDraftAndAttachments() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(failTaskCreation: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        model.selectNewThreadLocation(.newWorktree(baseBranch: "develop"))
        model.composerText = "  Preserve this draft  "
        model.composerSandboxMode = .dangerFullAccess
        #expect(
            model.addComposerAttachment(
                name: "draft.txt",
                data: Data("keep me".utf8),
                mimeType: "text/plain"
            ))

        await model.sendComposer()

        #expect(model.selectedTaskID == nil)
        #expect(model.composerText == "Preserve this draft")
        #expect(model.composerAttachments.map(\.name) == ["draft.txt"])
        #expect(model.composerSandboxMode == .dangerFullAccess)
        #expect(model.newThreadLocation == .newWorktree(baseBranch: "develop"))
        #expect(model.alert?.title == String(localized: "Could not create task"))
    }

    @Test func successfulCreateConsumesOneTurnFullAccess() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService()
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        model.composerText = "Use full access once"
        model.selectComposerPermissionMode(.fullAccess)
        await model.sendComposer()

        #expect(model.selectedTaskID == "thread-created")
        #expect(model.composerPermissionMode == .askForApproval)
        #expect(model.composerSandboxMode == .workspaceWrite)
        #expect(model.composerApprovalPolicy == .onRequest)
        #expect(
            await remote.recordedMutatingCommands().first
                == .createTask(
                    projectID: fixture.projectID,
                    prompt: "Use full access once",
                    model: nil,
                    reasoningEffort: .high,
                    serviceTier: nil,
                    sandboxMode: .dangerFullAccess,
                    approvalPolicy: .never,
                    baseBranch: "main",
                    createWorktree: false,
                    attachments: []
                ))
    }

    @Test func failedSendKeepsOneTurnFullAccessAndDraftForRetry() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(failMessageSend: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        model.composerText = "Create first"
        await model.sendComposer()

        model.composerText = "Retry this turn"
        model.composerSandboxMode = .dangerFullAccess
        await model.sendComposer()

        #expect(model.composerText == "Retry this turn")
        #expect(model.composerSandboxMode == .dangerFullAccess)
        #expect(model.alert?.title == String(localized: "Message was not sent"))
    }

    @Test func successfulSendConsumesOneTurnFullAccess() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService()
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        model.composerText = "Create first"
        await model.sendComposer()

        model.composerText = "Use full access once"
        model.composerSandboxMode = .dangerFullAccess
        await model.sendComposer()

        #expect(model.composerSandboxMode == .workspaceWrite)
        #expect(
            await remote.recordedMutatingCommands().last
                == .sendMessage(
                    taskID: "thread-created",
                    text: "Use full access once",
                    model: nil,
                    reasoningEffort: .high,
                    serviceTier: nil,
                    sandboxMode: .dangerFullAccess,
                    approvalPolicy: .onRequest,
                    attachments: []
                ))
    }

    @Test func sendingExistingTaskForwardsExplicitRunSelections() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(includeModelCatalog: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        model.composerText = "Create the task"
        await model.sendComposer()
        #expect(model.selectedTaskID == "thread-created")

        model.composerText = "Continue with restricted access"
        model.selectComposerModel("gpt-5.4")
        model.selectComposerReasoningEffort(.xhigh)
        model.setComposerFastMode(true)
        model.composerSandboxMode = .readOnly
        model.composerApprovalPolicy = .untrusted
        await model.sendComposer()

        let commands = await remote.recordedMutatingCommands()
        #expect(
            commands.last
                == .sendMessage(
                    taskID: "thread-created",
                    text: "Continue with restricted access",
                    model: "gpt-5.4",
                    reasoningEffort: .xhigh,
                    serviceTier: "priority",
                    sandboxMode: .readOnly,
                    approvalPolicy: .untrusted,
                    attachments: []
                ))
        #expect(model.composerText.isEmpty)
        #expect(model.selectedTask?.currentTurnID == "turn-created")
    }

    @Test func newThreadFirstTurnReasoningBecomesThatThreadsRememberedChoice() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let remote = RecordingRemoteService(includeSecondProject: true, includeModelCatalog: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let originalTaskID = try #require(model.selectedTaskID)

        await model.beginNewThread()
        model.selectComposerReasoningEffort(.xhigh)
        model.composerText = "Create with extra high reasoning"
        await model.sendComposer()

        #expect(model.selectedTaskID == "thread-created")
        #expect(model.composerReasoningEffort == .xhigh)

        await model.selectTask(originalTaskID)
        #expect(model.composerReasoningEffort == nil)

        await model.selectTask("thread-created")
        #expect(model.composerReasoningEffort == .xhigh)
    }

    @Test func latestThreadReasoningSurvivesAppModelAndPreferenceStoreRecreation() async throws {
        let suiteName = "SlopLinkTests.reasoning.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fixture = makeRemoteFixture(includeSecondProject: true)

        let firstRemote = RecordingRemoteService(
            includeSecondProject: true,
            includeModelCatalog: true
        )
        let firstModel = AppModel(
            profileStore: fixture.store,
            remote: firstRemote,
            composerReasoningPreferences: ComposerReasoningPreferenceStore(defaults: defaults)
        )
        await firstModel.start()
        let taskID = try #require(firstModel.selectedTaskID)
        firstModel.selectComposerReasoningEffort(.xhigh)
        #expect(firstModel.composerReasoningEffort == .xhigh)

        let replacementRemote = RecordingRemoteService(
            includeSecondProject: true,
            includeModelCatalog: true
        )
        let replacementModel = AppModel(
            profileStore: fixture.store,
            remote: replacementRemote,
            composerReasoningPreferences: ComposerReasoningPreferenceStore(defaults: defaults)
        )
        await replacementModel.start()

        #expect(replacementModel.selectedTaskID == taskID)
        #expect(replacementModel.composerReasoningEffort == .xhigh)
        replacementModel.composerText = "Continue with the remembered effort"
        await replacementModel.sendComposer()
        #expect(
            await replacementRemote.recordedMutatingCommands().last
                == .sendMessage(
                    taskID: taskID,
                    text: "Continue with the remembered effort",
                    model: nil,
                    reasoningEffort: .xhigh,
                    serviceTier: nil,
                    sandboxMode: .workspaceWrite,
                    approvalPolicy: .onRequest,
                    attachments: []
                ))
    }

    @Test func completedNewThreadDoesNotLeakItsReasoningIntoTheNextNewThread() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(includeModelCatalog: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        model.selectComposerReasoningEffort(.xhigh)
        model.composerText = "First new thread"
        await model.sendComposer()

        await model.beginNewThread()
        #expect(model.composerReasoningEffort == .high)
        await remote.setModelCatalogDefaultReasoningEffort(.high)
        model.composerText = "Second new thread"
        await model.sendComposer()

        let creations = await remote.recordedMutatingCommands().filter {
            if case .createTask = $0 { return true }
            return false
        }
        #expect(creations.count == 2)
        #expect(
            creations.last
                == .createTask(
                    projectID: fixture.projectID,
                    prompt: "Second new thread",
                    model: nil,
                    reasoningEffort: .high,
                    serviceTier: nil,
                    sandboxMode: .workspaceWrite,
                    approvalPolicy: .onRequest,
                    baseBranch: "main",
                    createWorktree: false,
                    attachments: []
                ))
    }

    @Test func planFollowUpSendsTheCustomPromptWithCurrentRunSelections() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let remote = RecordingRemoteService(includeSecondProject: true, includeModelCatalog: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        #expect(model.selectedTaskID == "thread-project-test")
        model.selectComposerModel("gpt-5.4")
        model.selectComposerReasoningEffort(.xhigh)
        model.setComposerFastMode(true)
        model.composerSandboxMode = .readOnly
        model.composerApprovalPolicy = .untrusted

        let succeeded = await model.sendPlanFollowUp(
            "  Add rollback verification.  ",
            planAction: .implement(planID: "plan-1")
        )

        #expect(succeeded)
        #expect(
            await remote.recordedMutatingCommands().last
                == .sendMessage(
                    taskID: "thread-project-test",
                    text: "Add rollback verification.",
                    model: "gpt-5.4",
                    reasoningEffort: .xhigh,
                    serviceTier: "priority",
                    sandboxMode: .readOnly,
                    approvalPolicy: .untrusted,
                    attachments: []
                ))
        #expect(model.selectedTask?.status == .running)
        #expect(model.selectedTask?.currentTurnID == "turn-created")
    }

    @Test func restoredTaskDoesNotOverrideUnknownRunSettingsWithCatalogDefaults() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let remote = RecordingRemoteService(includeSecondProject: true, includeModelCatalog: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        #expect(model.selectedTaskID == "thread-project-test")
        #expect(model.selectedTask?.model.isEmpty == true)
        #expect(model.baseComposerModel == "gpt-5.4")
        #expect(model.effectiveComposerModel == "gpt-5.4")
        #expect(model.composerReasoningEffort == nil)

        model.composerText = "Continue the restored task"
        await model.sendComposer()

        #expect(
            await remote.recordedMutatingCommands().last
                == .sendMessage(
                    taskID: "thread-project-test",
                    text: "Continue the restored task",
                    model: nil,
                    reasoningEffort: nil,
                    serviceTier: nil,
                    sandboxMode: .workspaceWrite,
                    approvalPolicy: .onRequest,
                    attachments: []
                ))
    }

    @Test func synchronizedCatalogIsUsedWithoutASecondReadDuringSubmission() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(includeModelCatalog: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        #expect(model.selectedTask == nil)
        #expect(model.effectiveComposerModel == "gpt-5.4")
        #expect(model.effectiveComposerReasoningEffort == .high)
        #expect(model.composerReasoningEffort == .high)
        let initialModelListCount = await remote.recordedCommands().filter {
            $0.matches(.listModels)
        }.count

        await remote.setModelCatalogDefaultReasoningEffort(.xhigh)
        model.composerText = "Use host defaults"
        await model.sendComposer()

        #expect(
            await remote.recordedMutatingCommands().first
                == .createTask(
                    projectID: fixture.projectID,
                    prompt: "Use host defaults",
                    model: nil,
                    reasoningEffort: .high,
                    serviceTier: nil,
                    sandboxMode: .workspaceWrite,
                    approvalPolicy: .onRequest,
                    baseBranch: "main",
                    createWorktree: false,
                    attachments: []
                ))
        #expect(
            await remote.recordedCommands().filter { $0.matches(.listModels) }.count
                == initialModelListCount)

        await remote.setModelCatalogDefaultReasoningEffort(.high)
        model.composerText = "Use the same reasoning next turn"
        await model.sendComposer()

        #expect(
            await remote.recordedMutatingCommands().last
                == .sendMessage(
                    taskID: "thread-created",
                    text: "Use the same reasoning next turn",
                    model: nil,
                    reasoningEffort: .high,
                    serviceTier: nil,
                    sandboxMode: .workspaceWrite,
                    approvalPolicy: .onRequest,
                    attachments: []
                ))
        #expect(
            await remote.recordedCommands().filter { $0.matches(.listModels) }.count
                == initialModelListCount)
    }

    @Test func submissionDoesNotReconnectForAnUnrelatedCatalogFailure() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(includeModelCatalog: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        let initialModelListCount = await remote.recordedCommands().filter {
            $0.matches(.listModels)
        }.count
        model.composerText = "Send this on the established connection"
        await remote.setModelCatalogFailureEnabled(true)
        await model.sendComposer()

        #expect(model.composerText.isEmpty)
        #expect(
            await remote.recordedMutatingCommands().last
                == .createTask(
                    projectID: fixture.projectID,
                    prompt: "Send this on the established connection",
                    model: nil,
                    reasoningEffort: .high,
                    serviceTier: nil,
                    sandboxMode: .workspaceWrite,
                    approvalPolicy: .onRequest,
                    baseBranch: "main",
                    createWorktree: false,
                    attachments: []
                ))
        #expect(
            await remote.recordedCommands().filter { $0.matches(.listModels) }.count
                == initialModelListCount)
        #expect(await remote.recordedDisconnectCount() == 0)
        #expect(model.workspaceSyncPhase == .live)
    }

    @Test func selectedTaskApprovalsStayScopedWithoutRemovingOtherTaskState() async throws {
        let model = makeDemoModel()
        await model.start()
        let approval = try #require(model.approvals.first)
        #expect(model.selectedTaskApprovals == [approval])

        let otherTask = try #require(model.tasks.first { $0.id != approval.taskID })
        await model.selectTask(otherTask.id)

        #expect(model.selectedTaskApprovals.isEmpty)
        #expect(model.approvals == [approval])

        await model.selectTask(approval.taskID)
        #expect(model.selectedTaskApprovals == [approval])

        await model.selectComposerContext(try #require(model.selectedProjectID))
        #expect(model.selectedTaskID == nil)
        #expect(model.selectedTaskApprovals.isEmpty)
        #expect(model.approvals == [approval])
    }

    @Test func composerDraftsAreIsolatedAndRestoredPerProfile() async throws {
        let fixture = makeRemoteFixture(includeAlternateProfile: true)
        let model = AppModel(profileStore: fixture.store, remote: RecordingRemoteService())
        await model.start()

        model.composerText = "Lab profile draft"
        await model.selectProfile(try #require(fixture.alternateProfileID))
        #expect(model.composerText.isEmpty)

        model.composerText = "Studio profile draft"
        await model.selectProfile(fixture.profileID)
        #expect(model.composerText == "Lab profile draft")

        await model.selectProfile(try #require(fixture.alternateProfileID))
        #expect(model.composerText == "Studio profile draft")
    }

    @Test func unsavedFileDraftSurvivesFileAndProjectNavigation() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let model = AppModel(profileStore: fixture.store, remote: RecordingRemoteService(includeSecondProject: true))
        await model.start()
        let firstProjectID = try #require(model.selectedProjectID)
        let secondProjectID = try #require(fixture.alternateProjectID)
        let firstFile = RemoteFile(path: "Sources/First.swift", name: "First.swift", kind: .file, byteCount: 24)
        let secondFile = RemoteFile(path: "Sources/Second.swift", name: "Second.swift", kind: .file, byteCount: 24)

        await model.openFile(firstFile)
        model.fileDraft = "local unsaved first draft"
        await model.openFile(secondFile)
        await model.openFile(firstFile)
        #expect(model.fileDraft == "local unsaved first draft")
        #expect(model.hasUnsavedFileChanges)

        await model.selectProject(secondProjectID)
        #expect(model.fileDocument == nil)
        await model.selectProject(firstProjectID)

        #expect(model.selectedFilePath == firstFile.path)
        #expect(model.fileDocument?.path == firstFile.path)
        #expect(model.fileDraft == "local unsaved first draft")
        #expect(model.hasUnsavedFileChanges)
    }

    @Test func fileDraftCacheEvictsTheLeastRecentlyUsedInactiveDraft() async throws {
        let fixture = makeRemoteFixture()
        let model = AppModel(
            profileStore: fixture.store,
            remote: RecordingRemoteService(),
            fileDraftCacheLimit: 2
        )
        await model.start()

        let firstFile = RemoteFile(path: "Sources/A.swift", name: "A.swift", kind: .file, byteCount: 24)
        let secondFile = RemoteFile(path: "Sources/B.swift", name: "B.swift", kind: .file, byteCount: 24)
        let thirdFile = RemoteFile(path: "Sources/C.swift", name: "C.swift", kind: .file, byteCount: 24)

        await model.openFile(firstFile)
        model.fileDraft = "local A draft"
        await model.openFile(secondFile)
        model.fileDraft = "local B draft"

        await model.openFile(firstFile)
        #expect(model.fileDraft == "local A draft")

        await model.openFile(thirdFile)
        model.fileDraft = "local C draft"
        await model.openFile(firstFile)

        #expect(model.fileDraft == "local A draft")

        await model.openFile(secondFile)
        #expect(model.fileDraft == "remote content for Sources/B.swift")

        await model.openFile(thirdFile)
        #expect(model.fileDraft == "local C draft")
    }

    @Test func projectSwitchNeverShowsAnotherProjectsFiles() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let model = AppModel(profileStore: fixture.store, remote: RecordingRemoteService(includeSecondProject: true))
        await model.start()
        #expect(model.fileEntries.allSatisfy { $0.path.hasPrefix("project-test/") })

        let secondProjectID = try #require(fixture.alternateProjectID)
        await model.selectProject(secondProjectID)

        #expect(model.selectedTaskID == nil)
        #expect(model.diffs.isEmpty)
        #expect(model.fileEntries.allSatisfy { $0.path.hasPrefix("project-other/") })
        #expect(model.filesState == .loaded)
    }

    @Test func remoteFileChangeDoesNotOverwriteAnUnsavedDraft() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService()
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let file = try #require(model.fileEntries.first)
        await model.openFile(file)
        model.fileDraft = "local unsaved draft"

        var changed = file
        changed.contentHash = String(repeating: "c", count: 64)
        await remote.emit(.fileChanged(projectID: fixture.projectID, file: changed))
        try? await Task.sleep(for: .milliseconds(50))

        #expect(model.fileDraft == "local unsaved draft")
        #expect(model.hasUnsavedFileChanges)
        let reads = await remote.recordedCommands().filter {
            if case .readFile = $0 { return true }
            return false
        }
        #expect(reads.count == 1)
    }

    @Test func retainedFileDraftKeepsItsOriginalHashWhenTheHostChanged() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let remote = RecordingRemoteService(includeSecondProject: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        let originalProjectID = fixture.projectID
        let otherProjectID = try #require(fixture.alternateProjectID)
        let file = try #require(model.fileEntries.first)
        await model.openFile(file)
        model.fileDraft = "local unsaved draft"

        await model.selectProject(otherProjectID)
        await remote.replaceRemoteFile(
            content: "newer host content",
            hash: String(repeating: "c", count: 64)
        )
        await model.selectProject(originalProjectID)

        #expect(model.fileDocument?.text == "newer host content")
        #expect(model.fileDraft == "local unsaved draft")
        #expect(model.alert?.title == String(localized: "File changed on host"))
        #expect(!(await model.saveFile()))

        let writes = await remote.recordedCommands().compactMap { command -> String? in
            guard case .writeFile(_, _, _, let expectedHash) = command else { return nil }
            return expectedHash
        }
        #expect(writes.last == String(repeating: "b", count: 64))
        #expect(model.rootDestination == .workspace)
    }

    @Test func failedRequiredReadAfterFileSaveRestartsWithFreshHostState() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(
            requiredReadFailureEnabled: false,
            failingCommand: .readFile,
            failingWireError: T3WorkspaceError(
                code: "fetch_failed",
                message: "Saved file could not be refreshed",
                retryable: true
            )
        )
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        await model.openFile(try #require(model.fileEntries.first))
        model.fileDraft = "saved content"
        await remote.setRequiredReadFailureEnabled(true)

        #expect(await model.saveFile())
        #expect(model.rootDestination == .hosts)
        #expect(model.projects.isEmpty)
        #expect(model.fileDocument == nil)
        #expect(await remote.recordedDisconnectCount() == 0)
        #expect(await remote.recordedRestartCount() == 1)
        guard case .reconnecting = model.connectionPhase else {
            Issue.record("A failed required post-save read must restart the host connection")
            return
        }
    }

    @Test func loadingThreadsForAnotherProjectRetainsTheFirstProjectsThreads() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let model = AppModel(
            profileStore: fixture.store,
            remote: RecordingRemoteService(includeSecondProject: true)
        )
        await model.start()

        let secondProjectID = try #require(fixture.alternateProjectID)
        #expect(model.sidebarTasks(for: fixture.projectID).map(\.id) == ["thread-project-test"])

        await model.refreshTasks(projectID: secondProjectID)

        #expect(model.sidebarTasks(for: fixture.projectID).map(\.id) == ["thread-project-test"])
        #expect(model.sidebarTasks(for: secondProjectID).map(\.id) == ["thread-project-other"])
        #expect(Set(model.tasks.map(\.projectID)) == [fixture.projectID, secondProjectID])
    }

    @Test func selectingNestedThreadSwitchesProjectsWithoutDroppingOtherProjectThreads() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let model = AppModel(
            profileStore: fixture.store,
            remote: RecordingRemoteService(includeSecondProject: true)
        )
        await model.start()

        let secondProjectID = try #require(fixture.alternateProjectID)
        await model.refreshTasks(projectID: secondProjectID)
        await model.selectTask("thread-project-other")

        #expect(model.selectedProjectID == secondProjectID)
        #expect(model.selectedTaskID == "thread-project-other")
        #expect(model.selectedTask?.projectID == secondProjectID)
        #expect(model.sidebarTasks(for: fixture.projectID).map(\.id) == ["thread-project-test"])
        #expect(model.sidebarTasks(for: secondProjectID).map(\.id) == ["thread-project-other"])
    }

    @Test(arguments: [
        TestCommandKind.listTasks,
        .listModels,
        .listFiles,
        .listTimeline,
    ])
    func requiredHostReadFailureRestartsAndClearsEveryHostSurface(
        command: TestCommandKind
    ) async {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(
            includeSecondProject: true,
            requiredReadFailureEnabled: command != .listTasks,
            failingCommand: command,
            failingWireError: T3WorkspaceError(
                code: "fetch_failed",
                message: "Required host data is unavailable",
                retryable: true
            )
        )
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        if command == .listTasks {
            await remote.setRequiredReadFailureEnabled(true)
            await model.refreshTasks()
        }
        let deadline = Date().addingTimeInterval(1)
        while model.connectionPhase.isOnline, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.rootDestination == .hosts)
        #expect(model.workspaceReadyProfileID == nil)
        #expect(model.projects.isEmpty)
        #expect(model.tasks.isEmpty)
        #expect(model.timeline.isEmpty)
        #expect(model.modelOptions.isEmpty)
        #expect(model.fileEntries.isEmpty)
        #expect(await remote.recordedDisconnectCount() == 0)
        #expect(await remote.recordedRestartCount() == 1)
        guard case .reconnecting = model.connectionPhase else {
            Issue.record("Expected required read failure to restart the host connection")
            return
        }
    }

    @Test func emptyModelCatalogKeepsTheWorkspaceAvailable() async {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(includeModelCatalog: false)
        let model = AppModel(profileStore: fixture.store, remote: remote)

        await model.start()

        #expect(model.rootDestination == .workspace)
        #expect(!model.projects.isEmpty)
        #expect(model.modelOptions.isEmpty)
        #expect(await remote.recordedDisconnectCount() == 0)
        #expect(await remote.recordedRestartCount() == 0)
        #expect(model.connectionPhase == .connected)
    }

    @Test func capabilityUnavailableFileReadRestartsTheHost() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(failFileListAsCapabilityUnavailable: true)
        let model = AppModel(
            profileStore: fixture.store,
            remote: remote
        )

        await model.start()

        #expect(model.rootDestination == .hosts)
        #expect(model.workspaceReadyProfileID == nil)
        guard case .reconnecting = model.connectionPhase else {
            Issue.record("Expected an unavailable project root to restart the host connection")
            return
        }
        #expect(model.projects.isEmpty)
        #expect(model.fileEntries.isEmpty)
        #expect(await remote.recordedDisconnectCount() == 0)
        #expect(await remote.recordedRestartCount() == 1)
        #expect(model.alert == nil)
    }

    @Test func missingCredentialDuringReconnectDisconnectsTheExistingTransport() async throws {
        let fixture = makeRemoteFixture(includeSecondProject: true)
        let remote = RecordingRemoteService(includeSecondProject: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let profile = try #require(model.selectedProfile)
        #expect(model.connectionPhase.isOnline)

        await fixture.store.removeProfile(id: profile.id)
        await fixture.store.saveProfiles([profile])
        await model.reconnect()

        #expect(await remote.recordedDisconnectCount() == 1)
        #expect(model.rootDestination == .hosts)
        #expect(model.workspaceReadyProfileID == nil)
        #expect(model.projects.isEmpty)
        #expect(model.tasks.isEmpty)
        #expect(
            model.connectionPhase
                == .blocked(
                    message: T3SessionError.notPaired.localizedDescription,
                    recovery: .pair
                ))
    }

    @Test func hostWideUnavailableDuringInitialFileLoadRoutesToReconnect() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(
            failingCommand: .listFiles,
            failingWireError: T3WorkspaceError(
                code: "unavailable",
                message: "Host is restarting",
                retryable: true
            )
        )
        let model = AppModel(
            profileStore: fixture.store,
            remote: remote
        )

        await model.start()

        #expect(model.workspaceReadyProfileID == nil)
        guard case .reconnecting = model.connectionPhase else {
            Issue.record("Expected a host-wide initial read failure to restart the connection")
            return
        }
        #expect(await remote.recordedRestartCount() == 1)
        #expect(await remote.recordedDisconnectCount() == 0)
        #expect(model.alert == nil)
    }

    @Test(arguments: ["unsupported", "method_not_supported", "capability_unavailable"])
    func scopedWireFailuresDoNotTakeTheHostOffline(code: String) async {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(
            failingCommand: .openTerminal,
            failingWireError: T3WorkspaceError(
                code: code,
                message: "Terminal is unavailable for this host",
                retryable: code == "capability_unavailable",
                details: .object([
                    "scope": .string(code == "method_not_supported" ? "method" : "capability"),
                    "capability": .string("terminals"),
                    "method": .string("terminals.open"),
                ])
            )
        )
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        await model.openTerminal()

        #expect(model.connectionPhase == .connected)
        #expect(model.rootDestination == .workspace)
        #expect(model.alert?.message == "Terminal is unavailable for this host")
    }

    @Test func hostWideUnavailableWireFailureRoutesToReconnect() async {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(
            failingCommand: .openTerminal,
            failingWireError: T3WorkspaceError(
                code: "unavailable",
                message: "Host is restarting",
                retryable: true,
                details: .object(["scope": .string("host")])
            )
        )
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        await model.openTerminal()
        let restartDeadline = Date().addingTimeInterval(1)
        while await remote.recordedRestartCount() == 0, Date() < restartDeadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        guard case .reconnecting = model.connectionPhase else {
            Issue.record("Expected a host-wide operation failure to restart the connection")
            return
        }
        #expect(model.rootDestination == .hosts)
        #expect(!model.canDisplayWorkspace)
        #expect(!model.canUseWorkspace)
        #expect(model.projects.isEmpty)
        #expect(await remote.recordedRestartCount() == 1)
        #expect(await remote.recordedDisconnectCount() == 0)
        #expect(model.alert == nil)
    }

    @Test func idempotencyConflictStaysActionableWithoutTakingTheHostOffline() async {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(
            failingCommand: .openTerminal,
            failingWireError: T3WorkspaceError(
                code: "idempotency_conflict",
                message: "This request key was already used for different input",
                retryable: false
            )
        )
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()

        await model.openTerminal()

        #expect(model.connectionPhase == .connected)
        #expect(model.rootDestination == .workspace)
        #expect(model.alert?.message == "This request key was already used for different input")
    }

    @Test func failedTerminalClosePreservesSessionAndInputFailureIsReported() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(
            failTerminalInput: true,
            failTerminalClose: true,
            includeTerminalSession: true
        )
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let terminal = try #require(model.selectedTerminal)

        #expect(!(await model.sendTerminalInput("pwd\n")))
        #expect(model.alert?.title == String(localized: "Terminal input failed"))
        #expect(!(await model.closeTerminal(terminal)))
        #expect(model.terminalSessions == [terminal])
        #expect(model.alert?.title == String(localized: "Could not close terminal"))
    }

    @Test func directTerminalInputPreservesOrderAndFlushesBeforeClose() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(includeTerminalSession: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let terminal = try #require(model.selectedTerminal)

        model.enqueueTerminalInput("printf ")
        model.enqueueTerminalInput("SLOPLINK_DIRECT_INPUT")
        model.enqueueTerminalInput("\n")
        #expect(await model.closeTerminal(terminal))

        let terminalCommands = (await remote.recordedCommands()).filter {
            switch $0 {
            case .terminalInput, .closeTerminal: true
            default: false
            }
        }
        let terminalWrites: [(sessionID: String, text: String)] = terminalCommands.compactMap {
            guard case .terminalInput(let sessionID, let text) = $0 else { return nil }
            return (sessionID, text)
        }

        #expect(!terminalWrites.isEmpty)
        #expect(terminalWrites.allSatisfy { $0.sessionID == terminal.id })
        #expect(terminalWrites.map(\.text).joined() == "printf SLOPLINK_DIRECT_INPUT\n")
        #expect(terminalCommands.last == .closeTerminal(sessionID: terminal.id))
    }

    @Test func terminalResizeTargetsTheMeasuredSession() async throws {
        let fixture = makeRemoteFixture()
        let remote = RecordingRemoteService(includeTerminalSession: true)
        let model = AppModel(profileStore: fixture.store, remote: remote)
        await model.start()
        let terminal = try #require(model.selectedTerminal)

        model.selectedTerminalID = "another-terminal"
        await model.resizeTerminal(sessionID: terminal.id, rows: 48, columns: 132)
        await model.resizeTerminal(sessionID: "missing-terminal", rows: 24, columns: 80)

        let resizeCommands = (await remote.recordedCommands()).filter {
            if case .resizeTerminal = $0 { return true }
            return false
        }
        #expect(
            resizeCommands == [
                .resizeTerminal(sessionID: terminal.id, rows: 48, columns: 132)
            ])
    }

    @Test func failedPairingDoesNotPersistOrSelectTheCandidateProfile() async throws {
        let fixture = makeRemoteFixture()
        let model = AppModel(profileStore: fixture.store, remote: RecordingRemoteService())
        await model.start()
        let candidate = HostProfile(
            name: "Candidate Host",
            baseURL: URL(string: "https://candidate.sloplink.test")!
        )
        #expect(
            !(await model.completePairing(
                profile: candidate,
                code: "00000"
            )))
        #expect(model.selectedProfileID == fixture.profileID)
        #expect(!model.profiles.contains { $0.id == candidate.id })
        #expect(!(await fixture.store.loadProfiles()).contains { $0.id == candidate.id })
    }

    @Test func failedExistingProfileRepairRestoresItsOriginalCredential() async throws {
        let profile = HostProfile(
            name: "Original T3",
            baseURL: URL(string: "https://original-t3.example.test")!
        )
        let originalCredential = PairingCredential(
            profileID: profile.id,
            accessToken: "original-origin-token",
            expiresAt: Date().addingTimeInterval(3_600)
        )
        let replacementCredential = PairingCredential(
            profileID: profile.id,
            accessToken: "different-origin-token",
            expiresAt: Date().addingTimeInterval(3_600)
        )
        let store = RejectingPairingCommitProfileStore(
            profiles: [profile],
            credentials: [profile.id: originalCredential],
            selectedProfileID: profile.id
        )
        let pairing = CredentialReplacingHostPairingService(
            profileStore: store,
            replacementCredential: replacementCredential,
            replacementURL: URL(string: "https://different-t3.example.test")!
        )
        let model = AppModel(
            profileStore: store,
            remote: RecordingRemoteService(),
            pairingService: pairing
        )
        await model.start()

        let succeeded = await model.completePairing(
            profile: profile,
            code: "23456789ABCD"
        )

        #expect(!succeeded)
        #expect(await store.credential(for: profile.id) == originalCredential)
        #expect(await store.loadProfiles() == [profile])
        #expect(model.profiles.count == 1)
        let liveProfile = try #require(model.profiles.first)
        #expect(liveProfile.id == profile.id)
        #expect(liveProfile.name == profile.name)
        #expect(liveProfile.baseURL == profile.baseURL)
        #expect(liveProfile.t3EnvironmentID == profile.t3EnvironmentID)
        #expect(model.selectedProfileID == profile.id)
    }
}

@MainActor
private func makeDemoModel() -> AppModel {
    AppModel(
        profileStore: InMemoryProfileStore(),
        remote: MockRemoteService(),
        usesDemoContent: true
    )
}

private func makeCodingHarness(
    instanceID: String,
    driver: CodingHarnessDriver,
    status: CodingHarnessStatus = .ready,
    availability: CodingHarnessAvailability = .available
) -> CodingHarness {
    CodingHarness(
        instanceID: instanceID,
        driver: driver,
        configuredDisplayName: nil,
        accentColor: nil,
        badgeLabel: nil,
        continuationGroupKey: nil,
        showInteractionModeToggle: false,
        requiresNewThreadForModelChange: false,
        enabled: true,
        installed: availability == .available,
        version: nil,
        status: status,
        authentication: CodingHarnessAuthentication(status: .authenticated),
        checkedAt: nil,
        message: nil,
        availability: availability,
        unavailableReason: availability == .unavailable ? "Unavailable" : nil,
        models: []
    )
}

private struct RemoteFixture {
    var profileID: UUID
    var alternateProfileID: UUID?
    var projectID: String
    var alternateProjectID: String?
    var store: InMemoryProfileStore
}

private func makeRemoteFixture(
    includeAlternateProfile: Bool = false,
    includeSecondProject: Bool = false,
    supportsFiles: Bool = true
) -> RemoteFixture {
    let profileID = UUID(uuidString: "4A133D29-EC03-4F25-A983-E2B3F6196335")!
    let alternateProfileID = UUID(uuidString: "174FF85C-4707-46B1-B756-5841242E6993")!
    let profile = HostProfile(
        id: profileID,
        name: "Test Host",
        baseURL: URL(string: "https://sloplink.test")!,
        capabilities: HostCapabilities(
            supportsFiles: supportsFiles
        )
    )
    let credential = PairingCredential(
        profileID: profileID,
        accessToken: "test-token",
        expiresAt: Date().addingTimeInterval(3_600)
    )
    let alternateProfile = HostProfile(
        id: alternateProfileID,
        name: "Other Test Host",
        baseURL: URL(string: "https://alternate.sloplink.test")!
    )
    let alternateCredential = PairingCredential(
        profileID: alternateProfileID,
        accessToken: "alternate-test-token",
        expiresAt: Date().addingTimeInterval(3_600)
    )
    let profiles = includeAlternateProfile ? [profile, alternateProfile] : [profile]
    var credentials = [profileID: credential]
    if includeAlternateProfile { credentials[alternateProfileID] = alternateCredential }
    return RemoteFixture(
        profileID: profileID,
        alternateProfileID: includeAlternateProfile ? alternateProfileID : nil,
        projectID: "project-test",
        alternateProjectID: includeSecondProject ? "project-other" : nil,
        store: InMemoryProfileStore(profiles: profiles, credentials: credentials)
    )
}

private enum RecordingRemoteError: Error {
    case taskCreationFailed
    case messageSendFailed
    case taskListFailed
    case modelListFailed
    case fileListFailed
    case terminalInputFailed
    case terminalCloseFailed
}

private actor FailingHostPairingService: T3PairingServicing {
    func claimAndComplete(
        profile: HostProfile,
        confirmationCode: String
    ) async throws -> HostProfile {
        _ = confirmationCode
        return profile
    }

    func revoke(profile: HostProfile, credential: PairingCredential) async throws {
        _ = profile
        _ = credential
        throw T3PairingError.rejected("Injected revoke failure")
    }
}

private actor CredentialReplacingHostPairingService: T3PairingServicing {
    private let profileStore: any ProfileStoring
    private let replacementCredential: PairingCredential
    private let replacementURL: URL

    init(
        profileStore: any ProfileStoring,
        replacementCredential: PairingCredential,
        replacementURL: URL
    ) {
        self.profileStore = profileStore
        self.replacementCredential = replacementCredential
        self.replacementURL = replacementURL
    }

    func claimAndComplete(
        profile: HostProfile,
        confirmationCode: String
    ) async throws -> HostProfile {
        _ = confirmationCode
        try await profileStore.saveCredential(replacementCredential)
        var paired = profile
        paired.name = "Different T3"
        paired.baseURL = replacementURL
        return paired
    }

    func revoke(profile: HostProfile, credential: PairingCredential) async throws {
        _ = profile
        _ = credential
    }
}

private enum PairingCommitTestError: Error {
    case rejected
}

private actor RejectingPairingCommitProfileStore: ProfileStoring {
    private var profiles: [HostProfile]
    private var credentials: [UUID: PairingCredential]
    private var selectedProfileID: UUID?

    init(
        profiles: [HostProfile],
        credentials: [UUID: PairingCredential],
        selectedProfileID: UUID?
    ) {
        self.profiles = profiles
        self.credentials = credentials
        self.selectedProfileID = selectedProfileID
    }

    func loadProfiles() -> [HostProfile] { profiles }
    func saveProfiles(_ profiles: [HostProfile]) throws {
        _ = profiles
        throw PairingCommitTestError.rejected
    }
    func loadSelectedProfileID() -> UUID? { selectedProfileID }
    func saveSelectedProfileID(_ profileID: UUID?) { selectedProfileID = profileID }
    func credential(for profileID: UUID) -> PairingCredential? { credentials[profileID] }
    func saveCredential(_ credential: PairingCredential) {
        credentials[credential.profileID] = credential
    }
    func removeCredential(for profileID: UUID) {
        credentials.removeValue(forKey: profileID)
    }
    func removeProfile(id: UUID) {
        profiles.removeAll { $0.id == id }
        credentials.removeValue(forKey: id)
    }
}

private actor RecordingRemoteService: T3SessionServicing {
    private var commands: [T3WorkspaceCommand] = []
    private var acknowledgedSequences: [Int] = []
    private var restoredCheckpoints: [(profileID: UUID, sequence: Int?)] = []
    private var connectedProfileIDs: [UUID] = []
    private var connectedProfile: HostProfile?
    private var eventContinuations: [UUID: AsyncStream<SequencedT3WorkspaceEvent>.Continuation] = [:]
    private var connectionContinuations: [UUID: AsyncStream<T3ConnectionPhase>.Continuation] = [:]
    private var connectionWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var connectionCompletionsBeforeWait: Set<UUID> = []
    private var disconnectCount = 0
    private var restartCount = 0
    private var modelCatalogFailureEnabled = false
    private var remoteFileContent: String?
    private var remoteFileHash = String(repeating: "b", count: 64)
    private let failTaskCreation: Bool
    private let failMessageSend: Bool
    private let failTaskList: Bool
    private let failFileList: Bool
    private let failFileListAsCapabilityUnavailable: Bool
    private let failTerminalInput: Bool
    private let failTerminalClose: Bool
    private let includeSecondProject: Bool
    private let includeTerminalSession: Bool
    private let includeModelCatalog: Bool
    private let modelReasoningEfforts: [ReasoningEffort]
    private var modelCatalogDefaultReasoningEffort: ReasoningEffort = .high
    private let includeSubagentOutput: Bool
    private let disconnectDelay: Duration?
    private let readyBeforeConnectedPhase: Bool
    private var eventsDuringSnapshot: [SequencedT3WorkspaceEvent]
    private let snapshotUserInputRequests: [UserInputRequest]
    private var gitContexts: [ProjectGitContext]
    private let createdTaskTimelineText: String?
    private var createdTaskResponse: JSONValue?
    private let failingCommand: TestCommandKind?
    private let failingWireError: T3WorkspaceError?
    private var requiredReadFailureEnabled: Bool
    private var nextEventSequence = 1

    init(
        failTaskCreation: Bool = false,
        failMessageSend: Bool = false,
        failTaskList: Bool = false,
        failFileList: Bool = false,
        failFileListAsCapabilityUnavailable: Bool = false,
        failTerminalInput: Bool = false,
        failTerminalClose: Bool = false,
        includeSecondProject: Bool = false,
        includeTerminalSession: Bool = false,
        includeModelCatalog: Bool = true,
        modelReasoningEfforts: [ReasoningEffort] = [.high, .xhigh],
        includeSubagentOutput: Bool = false,
        eventDuringSnapshot: SequencedT3WorkspaceEvent? = nil,
        eventsDuringSnapshot: [SequencedT3WorkspaceEvent] = [],
        snapshotUserInputRequests: [UserInputRequest] = [],
        disconnectDelay: Duration? = nil,
        readyBeforeConnectedPhase: Bool = false,
        requiredReadFailureEnabled: Bool = true,
        createdTaskTimelineText: String? = nil,
        failingCommand: TestCommandKind? = nil,
        failingWireError: T3WorkspaceError? = nil,
        gitContexts: [ProjectGitContext] = [
            ProjectGitContext(
                projectID: "project-test",
                currentBranch: "main",
                branches: ["main", "develop"],
                supportsWorktrees: true
            )
        ]
    ) {
        self.failTaskCreation = failTaskCreation
        self.failMessageSend = failMessageSend
        self.failTaskList = failTaskList
        self.failFileList = failFileList
        self.failFileListAsCapabilityUnavailable = failFileListAsCapabilityUnavailable
        self.failTerminalInput = failTerminalInput
        self.failTerminalClose = failTerminalClose
        self.includeSecondProject = includeSecondProject
        self.includeTerminalSession = includeTerminalSession
        self.includeModelCatalog = includeModelCatalog
        self.modelReasoningEfforts = modelReasoningEfforts
        self.includeSubagentOutput = includeSubagentOutput
        self.eventsDuringSnapshot = eventDuringSnapshot.map { [$0] } ?? eventsDuringSnapshot
        self.snapshotUserInputRequests = snapshotUserInputRequests
        self.disconnectDelay = disconnectDelay
        self.readyBeforeConnectedPhase = readyBeforeConnectedPhase
        self.requiredReadFailureEnabled = requiredReadFailureEnabled
        self.createdTaskTimelineText = createdTaskTimelineText
        self.failingCommand = failingCommand
        self.failingWireError = failingWireError
        self.gitContexts = gitContexts
    }

    func connect(to profile: HostProfile, credential: PairingCredential) async throws {
        connectionCompletionsBeforeWait.remove(profile.id)
        connectedProfileIDs.append(profile.id)
        connectedProfile = profile
        let packet = SequencedT3WorkspaceEvent(
            sequence: nil,
            event: .connectionReady(Self.connectionInfo(for: profile))
        )
        if readyBeforeConnectedPhase {
            eventContinuations.values.forEach { $0.yield(packet) }
            try? await Task.sleep(for: .milliseconds(30))
            connectionContinuations.values.forEach { $0.yield(.connected) }
        } else {
            connectionContinuations.values.forEach { $0.yield(.connected) }
            eventContinuations.values.forEach { $0.yield(packet) }
        }
        if connectionCompletionsBeforeWait.remove(profile.id) != nil {
            return
        }
        await withCheckedContinuation { continuation in
            connectionWaiters[profile.id] = continuation
        }
    }

    func disconnect() async {
        disconnectCount += 1
        if let disconnectDelay {
            try? await Task.sleep(for: disconnectDelay)
        }
        releaseConnectionWaiters()
    }

    func disconnect(ifConnectedTo profileID: UUID) async {
        guard connectedProfile?.id == profileID else { return }
        await disconnect()
    }

    func restartConnection(ifConnectedTo profileID: UUID) async {
        guard connectedProfile?.id == profileID else { return }
        restartCount += 1
        connectionContinuations.values.forEach { $0.yield(.reconnecting(attempt: restartCount)) }
        releaseConnectionWaiters()
    }

    func perform(_ command: T3WorkspaceCommand) async throws -> JSONValue {
        commands.append(command)
        if requiredReadFailureEnabled,
            command.matches(failingCommand),
            let failingWireError
        {
            throw failingWireError
        }
        switch command {
        case .snapshot:
            if !eventsDuringSnapshot.isEmpty {
                let packets = eventsDuringSnapshot
                eventsDuringSnapshot.removeAll()
                for packet in packets {
                    eventContinuations.values.forEach { $0.yield(packet) }
                }
                // Keep the request suspended briefly so the event consumer
                // deterministically observes this as an in-snapshot burst.
                try? await Task.sleep(for: .milliseconds(30))
            }
            var projects = [Self.project("project-test", name: "Test Project")]
            if includeSecondProject { projects.append(Self.project("project-other", name: "Other Project")) }
            var snapshotThreads =
                includeSecondProject
                ? [Self.thread("project-test"), Self.thread("project-other")]
                : []
            if includeSubagentOutput {
                snapshotThreads.append(Self.subagentThread("project-test"))
            }
            let userInputRequests = try snapshotUserInputRequests.map {
                try JSONValue.encode($0)
            }
            return .object([
                "sequence": .number(0),
                "projects": .array(projects),
                "threads": .array(snapshotThreads),
                "pending_approvals": .array([]),
                "user_input_requests": .array(userInputRequests),
                "terminal_sessions": .array(includeTerminalSession ? [Self.terminal("project-test")] : []),
            ])
        case .listProjects:
            return .array([
                Self.project("project-test", name: "Test Project"),
                Self.project("project-worktree", name: "Created Worktree"),
            ])
        case .listTasks(let projectID):
            if failTaskList {
                releaseConnectionWaiters()
                throw RecordingRemoteError.taskListFailed
            }
            var threads = includeSecondProject ? [Self.thread(projectID)] : []
            if includeSubagentOutput, projectID == "project-test" {
                threads.append(Self.subagentThread(projectID))
            }
            return .array(threads)
        case .loadTask(let taskID):
            if taskID == "thread-created", let createdTaskResponse {
                return createdTaskResponse
            }
            let projectID =
                taskID.hasPrefix("thread-")
                ? String(taskID.dropFirst("thread-".count))
                : "project-test"
            return Self.thread(projectID)
        case .listTimeline(let taskID):
            if taskID == "thread-created", let createdTaskTimelineText {
                return .array([
                    Self.createdThreadTimelineItem(
                        taskID,
                        text: createdTaskTimelineText
                    )
                ])
            }
            if includeSubagentOutput, taskID == "thread-project-test-agent" {
                return .array([Self.subagentTimelineItem(taskID)])
            }
            return .array([])
        case .loadTaskDiff, .loadTurnDiff:
            return .object([
                "threadId": .string("thread-project-test"),
                "fromTurnCount": .number(0),
                "toTurnCount": .number(0),
                "diff": .string(""),
            ])
        case .listModels:
            if modelCatalogFailureEnabled { throw RecordingRemoteError.modelListFailed }
            guard includeModelCatalog else { return .array([]) }
            return .array([
                .object([
                    "model": .string("gpt-5.4"),
                    "display_name": .string("GPT-5.4"),
                    "description": .string("Test model"),
                    "is_default": .bool(true),
                    "default_reasoning_effort": .string(modelCatalogDefaultReasoningEffort.rawValue),
                    "supported_reasoning_efforts": .array(
                        modelReasoningEfforts.map { .string($0.rawValue) }
                    ),
                    "default_service_tier": .null,
                    "service_tiers": .array([
                        .object([
                            "id": .string("priority"),
                            "name": .string("Fast"),
                            "description": .string("1.5x speed, increased usage"),
                        ])
                    ]),
                ])
            ])
        case .listGitBranches:
            let context: ProjectGitContext
            if gitContexts.count > 1 {
                context = gitContexts.removeFirst()
            } else {
                context =
                    gitContexts.first
                    ?? ProjectGitContext(
                        projectID: "project-test",
                        currentBranch: nil,
                        branches: [],
                        supportsWorktrees: false
                    )
            }
            return .object([
                "current_branch": context.currentBranch.map(JSONValue.string) ?? .null,
                "branches": .array(context.branches.map(JSONValue.string)),
                "supports_worktrees": .bool(context.supportsWorktrees),
            ])
        case .listFiles(let projectID, _):
            if failFileListAsCapabilityUnavailable {
                throw T3WorkspaceError(
                    code: "capability_unavailable",
                    message: "project root is unavailable: /srv/\(projectID)",
                    retryable: true,
                    details: .object([
                        "scope": .string("capability"),
                        "capability": .string("files.read"),
                        "method": .string("files.list"),
                    ])
                )
            }
            if failFileList { throw RecordingRemoteError.fileListFailed }
            return .array([
                .object([
                    "path": .string("\(projectID)/README.md"),
                    "kind": .string("file"),
                    "byte_size": .number(42),
                    "sha256": .string(String(repeating: "a", count: 64)),
                ])
            ])
        case .readFile(_, let path, _):
            let content = remoteFileContent ?? "remote content for \(path)"
            return .object([
                "path": .string(path),
                "content": .string(content),
                "sha256": .string(remoteFileHash),
                "byte_size": .number(Double(content.utf8.count)),
            ])
        case .writeFile(_, _, let text, let expectedHash):
            guard expectedHash == remoteFileHash else {
                throw T3WorkspaceError(
                    code: "conflict",
                    message: "The host file changed",
                    retryable: true
                )
            }
            remoteFileContent = text
            remoteFileHash = String(repeating: "d", count: 64)
            return .object([:])
        case .createTask(let projectID, _, _, _, _, _, _, let baseBranch, let createWorktree, _, _, _):
            if failTaskCreation { throw RecordingRemoteError.taskCreationFailed }
            let returnedProjectID = createWorktree ? "project-worktree" : projectID
            let response = Self.createdThread(
                projectID: returnedProjectID,
                baseBranch: baseBranch,
                createWorktree: createWorktree
            )
            createdTaskResponse = response
            return response
        case .sendMessage(let taskID, _, _, _, _, _, _, _, _, _):
            if failMessageSend { throw RecordingRemoteError.messageSendFailed }
            return .object([
                "thread_id": .string(taskID),
                "turn_id": .string("turn-created"),
                "status": .string("running"),
            ])
        case .terminalInput:
            if failTerminalInput { throw RecordingRemoteError.terminalInputFailed }
            return .object([:])
        case .closeTerminal:
            if failTerminalClose { throw RecordingRemoteError.terminalCloseFailed }
            return .object([:])
        default:
            return .object([:])
        }
    }

    func recordedMutatingCommands() -> [T3WorkspaceCommand] {
        commands.filter(\.hasSideEffects)
    }

    func recordedCommands() -> [T3WorkspaceCommand] { commands }

    func recordedConnectedProfileIDs() -> [UUID] {
        connectedProfileIDs
    }

    func recordedDisconnectCount() -> Int {
        disconnectCount
    }

    func recordedRestartCount() -> Int {
        restartCount
    }

    func setModelCatalogFailureEnabled(_ enabled: Bool) {
        modelCatalogFailureEnabled = enabled
    }

    func setRequiredReadFailureEnabled(_ enabled: Bool) {
        requiredReadFailureEnabled = enabled
    }

    func replaceRemoteFile(content: String, hash: String) {
        remoteFileContent = content
        remoteFileHash = hash
    }

    func setModelCatalogDefaultReasoningEffort(_ effort: ReasoningEffort) {
        modelCatalogDefaultReasoningEffort = effort
    }

    func emit(_ event: T3WorkspaceEvent) {
        let sequenced = SequencedT3WorkspaceEvent(sequence: nextEventSequence, event: event)
        nextEventSequence += 1
        emit(sequenced)
    }

    func recordedSnapshotCount() -> Int {
        commands.reduce(into: 0) { count, command in
            if case .snapshot = command { count += 1 }
        }
    }

    func recordedAcknowledgedSequences() -> [Int] {
        acknowledgedSequences
    }

    func recordedRestoredCheckpoints() -> [Int?] {
        restoredCheckpoints.map(\.sequence)
    }

    func emit(_ packet: SequencedT3WorkspaceEvent) {
        eventContinuations.values.forEach { $0.yield(packet) }
    }

    func emitConnectionPhase(_ phase: T3ConnectionPhase) {
        connectionContinuations.values.forEach { $0.yield(phase) }
    }

    func eventStream() async -> AsyncStream<SequencedT3WorkspaceEvent> {
        let id = UUID()
        let connectedProfile = self.connectedProfile
        return AsyncStream { continuation in
            eventContinuations[id] = continuation
            if let connectedProfile {
                continuation.yield(
                    SequencedT3WorkspaceEvent(
                        sequence: nil,
                        event: .connectionReady(Self.connectionInfo(for: connectedProfile))
                    ))
            }
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeEventContinuation(id) }
            }
        }
    }
    func connectionStream() async -> AsyncStream<T3ConnectionPhase> {
        let id = UUID()
        return AsyncStream { continuation in
            connectionContinuations[id] = continuation
            continuation.yield(readyBeforeConnectedPhase ? .connecting : .connected)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeConnectionContinuation(id) }
            }
        }
    }
    func acknowledge(sequence: Int) async {
        acknowledgedSequences.append(sequence)
    }
    func restoreCheckpoint(sequence: Int?, profileID: UUID) async {
        restoredCheckpoints.append((profileID, sequence))
    }
    func adoptSnapshot(sequence: Int) async {
        releaseConnectionWaiters()
    }

    private func releaseConnectionWaiters() {
        let waiters = Array(connectionWaiters.values)
        connectionWaiters.removeAll()
        if waiters.isEmpty, let profileID = connectedProfile?.id {
            connectionCompletionsBeforeWait.insert(profileID)
            return
        }
        waiters.forEach { $0.resume() }
    }

    private func removeEventContinuation(_ id: UUID) {
        eventContinuations.removeValue(forKey: id)
    }

    private func removeConnectionContinuation(_ id: UUID) {
        connectionContinuations.removeValue(forKey: id)
    }

    private static func connectionInfo(for profile: HostProfile) -> T3ConnectionInfo {
        T3ConnectionInfo(
            capabilities: profile.capabilities
        )
    }

    private static func project(_ id: String, name: String) -> JSONValue {
        .object([
            "id": .string(id),
            "profile_id": .string("profile-test"),
            "name": .string(name),
            "display_path": .string("/srv/\(id)"),
            "writable": .bool(true),
        ])
    }

    private static func thread(_ projectID: String) -> JSONValue {
        .object([
            "id": .string("thread-\(projectID)"),
            "project_id": .string(projectID),
            "title": .string("Thread for \(projectID)"),
            "status": .string("idle"),
            "created_at": .string("2026-07-13T20:00:00Z"),
            "updated_at": .string("2026-07-14T08:00:00Z"),
            "cwd": .string("/srv/\(projectID)"),
            "git_branch": .string("main"),
            "is_worktree": .bool(false),
        ])
    }

    private static func createdThread(
        projectID: String,
        baseBranch: String? = nil,
        createWorktree: Bool = false
    ) -> JSONValue {
        .object([
            "id": .string("thread-created"),
            "project_id": .string(projectID),
            "title": .string("Build the iPad interaction"),
            "status": .string("running"),
            "created_at": .string("2026-07-13T20:00:00Z"),
            "updated_at": .string("2026-07-13T20:00:00Z"),
            "current_turn_id": .string("turn-created"),
            "cwd": .string(
                createWorktree ? "/srv/worktrees/thread-created" : "/srv/\(projectID)"
            ),
            "git_branch": baseBranch.map(JSONValue.string) ?? .string("main"),
            "is_worktree": .bool(createWorktree),
        ])
    }

    private static func createdThreadTimelineItem(
        _ taskID: String,
        text: String
    ) -> JSONValue {
        .object([
            "id": .string("created-user-message"),
            "thread_id": .string(taskID),
            "turn_id": .string("turn-created"),
            "kind": .string("user_message"),
            "created_at": .string("2026-07-13T20:00:00Z"),
            "content": .string(text),
            "state": .string("completed"),
            "metadata": .object([:]),
        ])
    }

    private static func subagentThread(_ projectID: String) -> JSONValue {
        .object([
            "id": .string("thread-\(projectID)-agent"),
            "project_id": .string(projectID),
            "title": .string("Inspect the child timeline"),
            "status": .string("running"),
            "created_at": .string("2026-07-13T21:00:00Z"),
            "updated_at": .string("2026-07-14T08:01:00Z"),
            "cwd": .string("/srv/\(projectID)"),
            "parent_thread_id": .string("thread-\(projectID)"),
            "agent_nickname": .string("Ada"),
            "agent_role": .string("Protocol review"),
            "source_kind": .string("subAgent"),
        ])
    }

    private static func subagentTimelineItem(_ taskID: String) -> JSONValue {
        .object([
            "id": .string("subagent-response"),
            "thread_id": .string(taskID),
            "turn_id": .string("turn-subagent"),
            "kind": .string("assistant_message"),
            "created_at": .string("2026-07-14T08:01:00Z"),
            "content": .string("Remote child-thread output loaded without selecting the child."),
            "state": .string("completed"),
            "metadata": .object([:]),
        ])
    }

    private static func terminal(_ projectID: String) -> JSONValue {
        .object([
            "id": .string("terminal-existing"),
            "project_id": .string(projectID),
            "title": .string("Existing Terminal"),
            "cwd": .string("/srv/\(projectID)"),
            "rows": .number(36),
            "columns": .number(120),
            "state": .string("open"),
        ])
    }

}

private actor PausingProfileStore: ProfileStoring {
    private var profiles: [HostProfile]
    private var credentials: [UUID: PairingCredential]
    private var selectedProfileID: UUID?
    private let pausedSaveOrdinal: Int
    private var profileSaveCount = 0
    private var pausedProfileSaveReached = false
    private var pausedProfileSaveContinuation: CheckedContinuation<Void, Never>?
    private var pausedProfileSaveWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        profiles: [HostProfile],
        credentials: [UUID: PairingCredential],
        selectedProfileID: UUID? = nil,
        pausedSaveOrdinal: Int
    ) {
        self.profiles = profiles
        self.credentials = credentials
        self.selectedProfileID = selectedProfileID
        self.pausedSaveOrdinal = pausedSaveOrdinal
    }

    func loadProfiles() -> [HostProfile] { profiles }

    func saveProfiles(_ profiles: [HostProfile]) async {
        profileSaveCount += 1
        if profileSaveCount == pausedSaveOrdinal {
            pausedProfileSaveReached = true
            let waiters = pausedProfileSaveWaiters
            pausedProfileSaveWaiters.removeAll()
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { continuation in
                pausedProfileSaveContinuation = continuation
            }
        }
        self.profiles = profiles
    }

    func loadSelectedProfileID() -> UUID? { selectedProfileID }
    func saveSelectedProfileID(_ profileID: UUID?) { selectedProfileID = profileID }
    func credential(for profileID: UUID) -> PairingCredential? { credentials[profileID] }
    func saveCredential(_ credential: PairingCredential) { credentials[credential.profileID] = credential }
    func removeCredential(for profileID: UUID) { credentials.removeValue(forKey: profileID) }
    func removeProfile(id: UUID) {
        profiles.removeAll { $0.id == id }
        credentials.removeValue(forKey: id)
    }

    func waitForPausedProfileSave() async {
        guard !pausedProfileSaveReached else { return }
        await withCheckedContinuation { continuation in
            pausedProfileSaveWaiters.append(continuation)
        }
    }

    func resumePausedProfileSave() {
        pausedProfileSaveContinuation?.resume()
        pausedProfileSaveContinuation = nil
    }
}

private actor FreshHostRaceRemoteService: T3SessionServicing {
    private let pausesFirstSnapshotAdoption: Bool
    private var eventContinuation: AsyncStream<SequencedT3WorkspaceEvent>.Continuation?
    private var queuedEvents: [SequencedT3WorkspaceEvent] = []
    private var connectionContinuations: [UUID: AsyncStream<T3ConnectionPhase>.Continuation] = [:]
    private var recordedProfileIDs: [UUID] = []
    private var snapshots = 0
    private var firstSnapshotAdoptionReached = false
    private var firstSnapshotAdoptionContinuation: CheckedContinuation<Void, Never>?
    private var firstSnapshotAdoptionWaiters: [CheckedContinuation<Void, Never>] = []

    init(pausesFirstSnapshotAdoption: Bool = false) {
        self.pausesFirstSnapshotAdoption = pausesFirstSnapshotAdoption
    }

    func connect(to profile: HostProfile, credential: PairingCredential) async throws {
        recordedProfileIDs.append(profile.id)
        connectionContinuations.values.forEach { $0.yield(.connected) }
        emit(
            SequencedT3WorkspaceEvent(
                sequence: nil,
                event: .connectionReady(Self.connectionInfo(for: profile))
            ))
    }

    func disconnect() async {}

    func perform(_ command: T3WorkspaceCommand) async throws -> JSONValue {
        guard case .snapshot = command else { return .object([:]) }
        snapshots += 1
        return .object([
            "sequence": .number(Double(snapshots)),
            "projects": .array([]),
            "threads": .array([]),
            "pending_approvals": .array([]),
            "terminal_sessions": .array([]),
        ])
    }

    func eventStream() async -> AsyncStream<SequencedT3WorkspaceEvent> {
        AsyncStream { continuation in
            eventContinuation = continuation
            queuedEvents.forEach { continuation.yield($0) }
            queuedEvents.removeAll()
        }
    }

    func connectionStream() async -> AsyncStream<T3ConnectionPhase> {
        let id = UUID()
        return AsyncStream { continuation in
            connectionContinuations[id] = continuation
            continuation.yield(.connected)
        }
    }

    func acknowledge(sequence: Int) async {}

    func adoptSnapshot(sequence: Int) async {
        guard pausesFirstSnapshotAdoption, !firstSnapshotAdoptionReached else { return }
        firstSnapshotAdoptionReached = true
        let waiters = firstSnapshotAdoptionWaiters
        firstSnapshotAdoptionWaiters.removeAll()
        waiters.forEach { $0.resume() }
        await withCheckedContinuation { continuation in
            firstSnapshotAdoptionContinuation = continuation
        }
    }

    func waitForFirstSnapshotAdoption() async {
        guard !firstSnapshotAdoptionReached else { return }
        await withCheckedContinuation { continuation in
            firstSnapshotAdoptionWaiters.append(continuation)
        }
    }

    func resumeFirstSnapshotAdoption() {
        firstSnapshotAdoptionContinuation?.resume()
        firstSnapshotAdoptionContinuation = nil
    }

    func connectedProfileIDs() -> [UUID] { recordedProfileIDs }
    func snapshotCount() -> Int { snapshots }

    private func emit(_ packet: SequencedT3WorkspaceEvent) {
        if let eventContinuation {
            eventContinuation.yield(packet)
        } else {
            queuedEvents.append(packet)
        }
    }

    private static func connectionInfo(for profile: HostProfile) -> T3ConnectionInfo {
        T3ConnectionInfo(
            capabilities: profile.capabilities
        )
    }
}

private actor MockRemoteService: T3SessionServicing {
    func connect(to profile: HostProfile, credential: PairingCredential) async throws {}
    func disconnect() async {}
    func perform(_ command: T3WorkspaceCommand) async throws -> JSONValue { .object([:]) }
    func eventStream() async -> AsyncStream<SequencedT3WorkspaceEvent> { AsyncStream { $0.finish() } }
    func connectionStream() async -> AsyncStream<T3ConnectionPhase> {
        AsyncStream { continuation in
            continuation.yield(.disconnected)
            continuation.finish()
        }
    }
    func acknowledge(sequence: Int) async {}
    func adoptSnapshot(sequence: Int) async {}
}

private actor ReplayRemoteService: T3SessionServicing {
    private let info: T3ConnectionInfo
    private let replay: SequencedT3WorkspaceEvent
    private let snapshotResult: JSONValue?
    private var continuation: AsyncStream<SequencedT3WorkspaceEvent>.Continuation?
    private var queuedPackets: [SequencedT3WorkspaceEvent] = []
    private var connectWaiter: CheckedContinuation<Void, Never>?
    private var restoredSequence: Int?
    private var snapshots = 0
    private var acknowledgements: [Int] = []

    init(
        info: T3ConnectionInfo,
        replay: SequencedT3WorkspaceEvent,
        snapshotResult: JSONValue? = nil
    ) {
        self.info = info
        self.replay = replay
        self.snapshotResult = snapshotResult
    }

    func connect(to profile: HostProfile, credential: PairingCredential) async throws {
        let packets = [
            SequencedT3WorkspaceEvent(sequence: nil, event: .connectionReady(info)),
            replay,
        ]
        if let continuation {
            packets.forEach { continuation.yield($0) }
        } else {
            queuedPackets.append(contentsOf: packets)
        }
        await withCheckedContinuation { continuation in
            connectWaiter = continuation
        }
    }

    func disconnect() async {
        connectWaiter?.resume()
        connectWaiter = nil
    }

    func perform(_ command: T3WorkspaceCommand) async throws -> JSONValue {
        if case .snapshot = command {
            snapshots += 1
            if let snapshotResult { return snapshotResult }
        }
        return .object([:])
    }

    func eventStream() async -> AsyncStream<SequencedT3WorkspaceEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
            queuedPackets.forEach { continuation.yield($0) }
            queuedPackets.removeAll()
        }
    }

    func connectionStream() async -> AsyncStream<T3ConnectionPhase> {
        AsyncStream { continuation in
            continuation.yield(.connected)
            continuation.finish()
        }
    }

    func acknowledge(sequence: Int) async {
        acknowledgements.append(sequence)
        connectWaiter?.resume()
        connectWaiter = nil
    }

    func adoptSnapshot(sequence: Int) async {
        connectWaiter?.resume()
        connectWaiter = nil
    }

    func restoreCheckpoint(sequence: Int?, profileID: UUID) async {
        restoredSequence = sequence
    }

    func restoredCheckpoint() -> Int? { restoredSequence }
    func snapshotCount() -> Int { snapshots }
    func acknowledgedSequences() -> [Int] { acknowledgements }
}

@MainActor
private func waitForWorkspaceError(_ model: AppModel, timeout: TimeInterval = 2) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if case .error = model.workspaceSyncPhase { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    if case .error = model.workspaceSyncPhase { return true }
    return false
}

enum TestCommandKind: Equatable, Sendable {
    case listTasks
    case listModels
    case listFiles
    case listTimeline
    case readFile
    case openTerminal
}

private extension T3WorkspaceCommand {
    var hasSideEffects: Bool {
        switch self {
        case .updateHarnessSettings,
            .refreshHarnesses,
            .createTask,
            .sendMessage,
            .interruptTask,
            .archiveTask,
            .setTaskSettled,
            .resolveApproval,
            .resolveUserInput,
            .writeFile,
            .openTerminal,
            .terminalInput,
            .resizeTerminal,
            .closeTerminal:
            true
        default:
            false
        }
    }

    func matches(_ kind: TestCommandKind?) -> Bool {
        guard let kind else { return false }
        return switch (self, kind) {
        case (.listTasks, .listTasks),
            (.listModels, .listModels),
            (.listFiles, .listFiles),
            (.listTimeline, .listTimeline),
            (.readFile, .readFile),
            (.openTerminal, .openTerminal):
            true
        default:
            false
        }
    }
}
