import Combine
import Foundation
import SwiftUI
import UIKit

enum InspectorTab: String, Identifiable {
    case changes
    case files
    case terminal
    case subagents
    case sources
    case plans

    static let workspaceTools: [InspectorTab] = [.changes, .files, .terminal]
    static let taskDetails: [InspectorTab] = [.subagents, .sources, .plans]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .changes: String(localized: "Changes")
        case .files: String(localized: "Files")
        case .terminal: String(localized: "Terminal")
        case .subagents: String(localized: "Subagents")
        case .sources: String(localized: "Sources")
        case .plans: String(localized: "Plans")
        }
    }

    var systemImage: String {
        switch self {
        case .changes: "arrow.left.arrow.right"
        case .files: "doc.on.doc"
        case .terminal: "terminal"
        case .subagents: "person.2"
        case .sources: "link"
        case .plans: "list.bullet.clipboard"
        }
    }
}

enum AppSheet: String, Identifiable {
    case pairing
    case addHost
    case settings

    var id: String { rawValue }
}

enum AppRootDestination: Equatable {
    case loading
    case hosts
    case workspace
}

enum WorkspaceSyncPhase: Equatable, Sendable {
    case empty
    case synchronizing
    case live
    case error(message: String)
}

struct AppAlert: Identifiable, Equatable {
    var id = UUID()
    var title: String
    var message: String
}

private struct ProjectContextKey: Hashable {
    var profileID: UUID
    var projectID: String
}

private struct ComposerContextKey: Hashable {
    var project: ProjectContextKey
    var taskID: String?
}

private struct PersistedComposerReasoningKey: Codable, Hashable {
    var profileID: UUID
    var projectID: String
    var taskID: String
}

private struct PersistedComposerReasoningRecord: Codable {
    var key: PersistedComposerReasoningKey
    var effort: ReasoningEffort
    var updatedAt: Date
}

/// Stores only a thread's latest UI reasoning preference. The value is not a
/// task setting: AppModel still includes it explicitly on every submitted
/// turn. Passing no UserDefaults creates an isolated in-memory store for tests
/// and previews; the live app supplies its standard preferences domain.
final class ComposerReasoningPreferenceStore {
    private static let defaultsKey = "sloplink.composerReasoningPreferences.v1"
    private static let maximumRecordCount = 256

    private let defaults: UserDefaults?
    private var records: [PersistedComposerReasoningKey: PersistedComposerReasoningRecord]

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        guard let data = defaults?.data(forKey: Self.defaultsKey),
            let decoded = try? JSONDecoder().decode(
                [PersistedComposerReasoningRecord].self,
                from: data
            )
        else {
            records = [:]
            return
        }
        records = Dictionary(
            decoded
                .sorted { $0.updatedAt < $1.updatedAt }
                .suffix(Self.maximumRecordCount)
                .map { ($0.key, $0) },
            uniquingKeysWith: { _, newest in newest }
        )
    }

    func effort(profileID: UUID, projectID: String, taskID: String) -> ReasoningEffort? {
        records[
            PersistedComposerReasoningKey(
                profileID: profileID,
                projectID: projectID,
                taskID: taskID
            )]?.effort
    }

    func set(
        _ effort: ReasoningEffort?,
        profileID: UUID,
        projectID: String,
        taskID: String
    ) {
        let key = PersistedComposerReasoningKey(
            profileID: profileID,
            projectID: projectID,
            taskID: taskID
        )
        if let effort {
            records[key] = PersistedComposerReasoningRecord(
                key: key,
                effort: effort,
                updatedAt: .now
            )
        } else {
            records.removeValue(forKey: key)
        }
        persist()
    }

    func remove(profileID: UUID) {
        records = records.filter { $0.key.profileID != profileID }
        persist()
    }

    private func persist() {
        guard let defaults else { return }
        if records.count > Self.maximumRecordCount {
            let retained = records.values
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(Self.maximumRecordCount)
            records = Dictionary(
                retained.map { ($0.key, $0) },
                uniquingKeysWith: { current, _ in current }
            )
        }
        guard let data = try? JSONEncoder().encode(Array(records.values)) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

private struct ComposerDraft {
    var text: String
    var attachments: [ComposerAttachment]
}

private struct FileDraftSnapshot {
    var document: RemoteFileContent
    var text: String
}

private struct FileDraftCacheKey: Hashable {
    var project: ProjectContextKey
    var path: String
}

private struct ReportedSubagentState: Decodable {
    var status: SubagentLifecycleStatus
}

/// Task-local, sequence-ordered timeline storage. Snapshots pay the sorting
/// cost once; subsequent item updates never scan histories belonging to other
/// tasks.
private struct TimelineHistory {
    private(set) var items: [TimelineItem]
    private var itemIndices: [String: Int]
    private(set) var activeItemCount: Int

    init(_ incomingItems: [TimelineItem] = []) {
        var itemsByID: [String: TimelineItem] = [:]
        itemsByID.reserveCapacity(incomingItems.count)
        for item in incomingItems {
            itemsByID[item.id] = item
        }
        items = itemsByID.values.sorted(by: Self.isOrderedBefore)
        itemIndices = [:]
        activeItemCount = items.reduce(into: 0) { count, item in
            if Self.isActive(item) { count += 1 }
        }
        rebuildIndices(startingAt: 0)
    }

    var containsActiveItems: Bool { activeItemCount > 0 }

    @discardableResult
    mutating func upsert(_ item: TimelineItem) -> Bool {
        if let existingIndex = itemIndices[item.id] {
            let existing = items[existingIndex]
            guard existing != item else { return false }
            if Self.isActive(existing) { activeItemCount -= 1 }
            if Self.isActive(item) { activeItemCount += 1 }
            if existing.sequence == item.sequence {
                items[existingIndex] = item
                return true
            }
            items.remove(at: existingIndex)
            itemIndices.removeValue(forKey: item.id)
            rebuildIndices(startingAt: existingIndex)
        } else if Self.isActive(item) {
            activeItemCount += 1
        }

        let insertionIndex = orderedInsertionIndex(for: item)
        items.insert(item, at: insertionIndex)
        rebuildIndices(startingAt: insertionIndex)
        return true
    }

    @discardableResult
    mutating func remove(itemID: String) -> Bool {
        guard let index = itemIndices.removeValue(forKey: itemID) else { return false }
        if Self.isActive(items[index]) { activeItemCount -= 1 }
        items.remove(at: index)
        rebuildIndices(startingAt: index)
        return true
    }

    private mutating func rebuildIndices(startingAt start: Int) {
        guard start < items.count else { return }
        for index in start..<items.count {
            itemIndices[items[index].id] = index
        }
    }

    private func orderedInsertionIndex(for item: TimelineItem) -> Int {
        var lowerBound = 0
        var upperBound = items.count
        while lowerBound < upperBound {
            let middle = lowerBound + (upperBound - lowerBound) / 2
            if Self.isOrderedBefore(items[middle], item) {
                lowerBound = middle + 1
            } else {
                upperBound = middle
            }
        }
        return lowerBound
    }

    private static func isOrderedBefore(_ lhs: TimelineItem, _ rhs: TimelineItem) -> Bool {
        if lhs.sequence != rhs.sequence { return lhs.sequence < rhs.sequence }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id < rhs.id
    }

    private static func isActive(_ item: TimelineItem) -> Bool {
        item.state == .pending || item.state == .streaming
    }
}

private struct PendingAcknowledgement {
    var profileID: UUID
    var stateGeneration: UUID
    var intentGeneration: UUID
    var sequence: Int
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var profiles: [HostProfile] = []
    @Published private(set) var projects: [CodexProject] = []
    @Published private(set) var projectGitContext: ProjectGitContext?
    @Published private(set) var modelOptions: [CodexModelOption] = []
    @Published private(set) var codingHarnesses: [CodingHarness] = []
    @Published private(set) var codingHarnessSettings: CodingHarnessSettings?
    @Published private(set) var codingHarnessesState: SurfaceLoadState = .idle
    @Published private(set) var tasks: [CodexTask] = []
    @Published private(set) var environmentWorkspaces: [UUID: EnvironmentWorkspaceSummary] = [:]
    @Published private var timelineRevision: UInt64 = 0
    @Published private(set) var approvals: [ApprovalRequest] = []
    @Published private(set) var pendingUserInputRequests: [UserInputRequest] = []
    @Published private(set) var diffs: [FileDiff] = []
    @Published private(set) var fileEntries: [RemoteFile] = []
    @Published private(set) var terminalSessions: [TerminalSession] = []
    private(set) var terminalBuffers: [String: String] = [:]
    private(set) var terminalEmulatorBuffers: [String: TerminalEmulatorBuffer] = [:]
    @Published private(set) var terminalOutputRevision: UInt64 = 0
    @Published private(set) var threadTokenUsage: [String: ThreadTokenUsage] = [:]
    @Published private(set) var tasksState: SurfaceLoadState = .idle
    @Published private(set) var selectedTaskDetailsState: SurfaceLoadState = .idle
    @Published private(set) var isLoadingTaskDiff = false
    @Published private(set) var filesState: SurfaceLoadState = .idle
    @Published private(set) var projectTaskStates: [String: SurfaceLoadState] = [:]
    @Published private(set) var currentFileDirectory = ""
    @Published private(set) var hasLoadedProfiles = false
    @Published private(set) var workspaceReadyProfileID: UUID?
    @Published private(set) var workspaceSyncPhase: WorkspaceSyncPhase = .empty

    @Published var selectedProfileID: UUID?
    @Published var selectedProjectID: String?
    @Published var selectedTaskID: String?
    @Published var selectedTerminalID: String?
    @Published var selectedFilePath: String?
    @Published var activeSheet: AppSheet?
    @Published var pairingTargetProfileID: UUID?
    @Published var isManagingHosts = false
    @Published var connectionPhase: T3ConnectionPhase = .disconnected
    @Published var composerText = ""
    @Published var composerAttachments: [ComposerAttachment] = []
    @Published var composerModel: String?
    @Published private(set) var composerProviderInstanceID: String?
    @Published private(set) var composerProviderOptions: [String: CodingHarnessOptionValue] = [:]
    @Published var composerReasoningEffort: ReasoningEffort?
    @Published var composerServiceTier: String?
    @Published var composerSandboxMode: SandboxMode = .workspaceWrite
    @Published var composerApprovalPolicy: CodexApprovalPolicy = .onRequest
    @Published private(set) var composerPermissionMode: ComposerPermissionMode = .askForApproval
    @Published private(set) var newThreadLocation: NewThreadLocation = .projectDirectory
    @Published var fileDocument: RemoteFileContent?
    @Published var fileDraft = ""
    @Published var searchText = ""
    @Published var alert: AppAlert?
    @Published var transientMessage: String?
    @Published private(set) var isLoading = false
    @Published private(set) var isSendingComposer = false

    private let profileStore: any ProfileStoring
    private let remote: any T3SessionServicing
    private let pairingService: any T3PairingServicing
    private let usesT3Backend: Bool
    private let usesDemoContent: Bool
    private let maximumComposerDraftCount: Int
    private let maximumFileDraftCount: Int
    private let composerReasoningPreferences: ComposerReasoningPreferenceStore
    private var eventTask: Task<Void, Never>?
    private var connectionTask: Task<Void, Never>?
    private var environmentCatalogTask: Task<Void, Never>?
    private var started = false
    private var timelineHistories: [String: TimelineHistory] = [:]
    private var timelineTaskIDsByItemID: [String: String] = [:]
    private var selectedSubagentOutputTaskID: String?
    private var terminalRenderers: [String: TerminalStreamRenderer] = [:]
    private var pendingTerminalChunks: [String: String] = [:]
    private var pendingTerminalChunkByteCount = 0
    private var terminalOutputFlushTask: Task<Void, Never>?
    private var queuedTerminalInput: [String: String] = [:]
    private var terminalInputTasks: [String: Task<Void, Never>] = [:]
    private var composerDrafts: [ComposerContextKey: ComposerDraft] = [:]
    private var composerDraftRecency: [ComposerContextKey] = []
    private var composerReasoningEfforts: [ComposerContextKey: ReasoningEffort] = [:]
    private var fileDrafts: [ProjectContextKey: [String: FileDraftSnapshot]] = [:]
    private var fileDraftRecency: [FileDraftCacheKey] = []
    private var fileDirectories: [ProjectContextKey: String] = [:]
    private var selectedFilePaths: [ProjectContextKey: String] = [:]
    private var terminalSessionsByProject: [ProjectContextKey: [TerminalSession]] = [:]
    private var selectedTerminalIDs: [ProjectContextKey: String] = [:]
    private var taskLoadGenerations: [String: UUID] = [:]
    private var taskDiffLoadID: UUID?
    private var subagentOutputLoadGenerations: [String: UUID] = [:]
    private var taskMutationVersions: [String: Int] = [:]
    private var explicitlyUnselectedTaskContext: ProjectContextKey?
    private var synchronizingProfileID: UUID?
    private var synchronizingHostStateGeneration: UUID?
    private var synchronizingConnectionIntentGeneration: UUID?
    private var profileCheckpointSequences: [UUID: Int] = [:]
    private var pendingAcknowledgement: PendingAcknowledgement?
    private var acknowledgementFlushTask: Task<Void, Never>?
    private var acknowledgementFlushGeneration: UUID?
    private var pendingLiveRemotePackets: [SequencedT3WorkspaceEvent] = []
    private var liveRemotePacketDrainTask: Task<Void, Never>?
    private var liveRemotePacketDrainGeneration: UUID?
    private var bufferedSynchronizationPackets: [SequencedT3WorkspaceEvent] = []
    private var profilesRequiringFreshSnapshot: Set<UUID> = []
    private var replayTargetSequence: Int?
    private var profileTransitionTask: Task<Void, Never>?
    private var pendingEnvironmentThreadSelection: PendingEnvironmentThreadSelection?
    private var profileTransitionGeneration = UUID()
    private var connectionIntentGeneration = UUID()
    private var hostStateGeneration = UUID()

    init(
        profileStore: any ProfileStoring,
        remote: any T3SessionServicing,
        pairingService: (any T3PairingServicing)? = nil,
        usesDemoContent: Bool = false,
        composerDraftCacheLimit: Int = 8,
        fileDraftCacheLimit: Int = 8,
        composerReasoningPreferences: ComposerReasoningPreferenceStore = .init()
    ) {
        self.profileStore = profileStore
        self.remote = remote
        self.usesT3Backend =
            remote is T3SessionClient
            || remote is T3EnvironmentSessionRegistry
        self.pairingService = pairingService ?? T3PairingService(profileStore: profileStore)
        self.usesDemoContent = usesDemoContent
        self.maximumComposerDraftCount = max(1, composerDraftCacheLimit)
        self.maximumFileDraftCount = max(1, fileDraftCacheLimit)
        self.composerReasoningPreferences = composerReasoningPreferences
        if self.usesT3Backend {
            self.composerPermissionMode = .autoAcceptEdits
            self.composerSandboxMode = .workspaceWrite
            self.composerApprovalPolicy = .onRequest
        }
    }

    static func live() -> AppModel {
        #if DEBUG
            let environment = ProcessInfo.processInfo.environment
            let usesIsolatedOnboardingStore = environment["SLOPLINK_UI_TEST_ONBOARDING"] == "1"
            let store: any ProfileStoring =
                usesIsolatedOnboardingStore
                ? InMemoryProfileStore()
                : KeychainProfileStore(
                    vault: KeychainVault(
                        service: SlopLinkConfiguration.service("development"),
                        accessibility: .afterFirstUnlock
                    ))
        #else
            let store = KeychainProfileStore()
        #endif
        #if DEBUG
            let usesDemoContent = environment["SLOPLINK_UI_TEST_DEMO"] == "1"
            let composerReasoningDefaults: UserDefaults? =
                usesDemoContent || usesIsolatedOnboardingStore
                ? nil
                : .standard
        #else
            let usesDemoContent = false
            let composerReasoningDefaults: UserDefaults? = .standard
        #endif
        let pairingService = T3PairingService(profileStore: store)
        return AppModel(
            profileStore: store,
            remote: T3EnvironmentSessionRegistry(
                networkObserver: SystemNetworkPathObserver()
            ),
            pairingService: pairingService,
            usesDemoContent: usesDemoContent,
            composerReasoningPreferences: ComposerReasoningPreferenceStore(
                defaults: composerReasoningDefaults
            )
        )
    }

    var selectedProfile: HostProfile? {
        profiles.first { $0.id == selectedProfileID }
    }

    var selectedProject: CodexProject? {
        projects.first { $0.id == selectedProjectID }
    }

    var selectedTask: CodexTask? {
        tasks.first { $0.id == selectedTaskID }
    }

    var environmentCount: Int {
        profiles.filter { !$0.isDemo }.count
    }

    var environmentConnectionPhases: [UUID: T3ConnectionPhase] {
        var phases = environmentWorkspaces.mapValues(\.connectionPhase)
        if let selectedProfileID {
            phases[selectedProfileID] = connectionPhase
        }
        return phases
    }

    func environmentConnectionPhase(profileID: UUID) -> T3ConnectionPhase {
        if profileID == selectedProfileID { return connectionPhase }
        return environmentWorkspaces[profileID]?.connectionPhase ?? .disconnected
    }

    func scopedEnvironmentProjects(environmentID: UUID? = nil) -> [ScopedEnvironmentProject] {
        effectiveEnvironmentWorkspaces(environmentID: environmentID).flatMap {
            workspace -> [ScopedEnvironmentProject] in
            guard let profile = profiles.first(where: { $0.id == workspace.profileID }) else {
                return []
            }
            return workspace.projects.map { project in
                ScopedEnvironmentProject(
                    profileID: profile.id,
                    environmentName: profile.name,
                    project: project,
                    tasks: workspace.tasks.filter { $0.projectID == project.id },
                    codingHarnesses: workspace.codingHarnesses,
                    capabilities: workspace.capabilities
                )
            }
        }
    }

    func scopedEnvironmentThreads(environmentID: UUID? = nil) -> [ScopedEnvironmentThread] {
        scopedEnvironmentProjects(environmentID: environmentID).flatMap { project in
            return project.tasks.map { task in
                ScopedEnvironmentThread(
                    profileID: project.profileID,
                    environmentName: project.environmentName,
                    project: project.project,
                    task: task,
                    codingHarnesses: project.codingHarnesses,
                    capabilities: project.capabilities
                )
            }
        }
    }

    private func effectiveEnvironmentWorkspaces(
        environmentID: UUID?
    ) -> [EnvironmentWorkspaceSummary] {
        var workspaces = environmentWorkspaces
        if let selectedProfileID,
            selectedProfile != nil,
            workspaceReadyProfileID == selectedProfileID || !projects.isEmpty
        {
            workspaces[selectedProfileID] = EnvironmentWorkspaceSummary(
                profileID: selectedProfileID,
                projects: projects,
                tasks: tasks,
                codingHarnesses: codingHarnesses,
                capabilities: selectedProfile?.capabilities ?? .init(),
                connectionPhase: connectionPhase,
                updatedAt: .now,
                errorMessage: environmentWorkspaces[selectedProfileID]?.errorMessage
            )
        }
        return workspaces.values
            .filter { environmentID == nil || $0.profileID == environmentID }
            .sorted { left, right in
                let leftName = profiles.first { $0.id == left.profileID }?.name ?? ""
                let rightName = profiles.first { $0.id == right.profileID }?.name ?? ""
                if leftName != rightName {
                    return leftName.localizedStandardCompare(rightName) == .orderedAscending
                }
                return left.profileID.uuidString < right.profileID.uuidString
            }
    }

    var canConfigureCodingHarnesses: Bool {
        usesT3Backend && !isDemoMode && selectedProfile != nil
    }

    var usesT3ServerModel: Bool { usesT3Backend }

    var supportsThreadSettlement: Bool {
        selectedProfile?.capabilities.supportsThreadSettlement == true
    }

    var supportsThreadSnooze: Bool {
        selectedProfile?.capabilities.supportsThreadSnooze == true
    }

    var selectableCodingHarnesses: [CodingHarness] {
        codingHarnesses.filter(\.isSelectable)
    }

    var activeComposerHarness: CodingHarness? {
        Self.resolveActiveComposerHarness(
            codingHarnesses: codingHarnesses,
            selectedTaskProviderInstanceID: selectedTask?.providerInstanceID,
            hasSelectedTask: selectedTask != nil,
            composerProviderInstanceID: composerProviderInstanceID,
            effectiveModelProviderInstanceID: effectiveComposerModelOption?.providerInstanceID
        )
    }

    var canStartNewThreadWithActiveHarness: Bool {
        Self.canStartNewThread(
            usesT3Backend: usesT3Backend,
            activeHarness: activeComposerHarness
        )
    }

    static func resolveActiveComposerHarness(
        codingHarnesses: [CodingHarness],
        selectedTaskProviderInstanceID: String?,
        hasSelectedTask: Bool,
        composerProviderInstanceID: String?,
        effectiveModelProviderInstanceID: String?
    ) -> CodingHarness? {
        // Existing threads are immutably bound to their harness. Keep that
        // identity visible even when the harness is temporarily unavailable;
        // availability filtering is only a new-thread concern.
        if hasSelectedTask {
            if let selectedTaskProviderInstanceID {
                return codingHarnesses.first {
                    $0.instanceID == selectedTaskProviderInstanceID
                }
            }
            return codingHarnesses.first(where: { $0.driver == .codex })
        }

        let selectableHarnesses = codingHarnesses.filter(\.isSelectable)
        let instanceID =
            composerProviderInstanceID
            ?? effectiveModelProviderInstanceID
        if let instanceID {
            return selectableHarnesses.first(where: { $0.instanceID == instanceID })
        }
        return selectableHarnesses.first(where: { $0.driver == .codex })
            ?? selectableHarnesses.first
    }

    static func canStartNewThread(
        usesT3Backend: Bool,
        activeHarness: CodingHarness?
    ) -> Bool {
        !usesT3Backend || activeHarness?.isSelectable == true
    }

    var activeComposerProviderDriver: String? {
        if let harness = activeComposerHarness { return harness.driver.rawValue }
        if usesT3Backend { return nil }
        if let driver = effectiveComposerModelOption?.providerDriver { return driver.rawValue }
        if let instanceID = selectedTask?.providerInstanceID ?? composerProviderInstanceID,
            Self.builtInHarnessDrivers.contains(instanceID)
        {
            return instanceID
        }
        if let explicitInstanceID = selectedTask?.providerInstanceID ?? composerProviderInstanceID {
            return explicitInstanceID
        }
        return "codex"
    }

    var activeComposerProviderDisplayName: String {
        activeComposerHarness?.displayName
            ?? (usesT3Backend ? String(localized: "Coding agent") : nil)
            ?? effectiveComposerModelOption?.providerDisplayName
            ?? activeComposerProviderDriver.map {
                CodingHarnessDriver(rawValue: $0).presentation.displayName
            }
            ?? String(localized: "Agent")
    }

    func codingHarness(instanceID: String?) -> CodingHarness? {
        guard let instanceID else { return nil }
        return codingHarnesses.first { $0.instanceID == instanceID }
    }

    func providerDriver(for task: CodexTask) -> String? {
        if let harness = codingHarness(instanceID: task.providerInstanceID) {
            return harness.driver.rawValue
        }
        if let instanceID = task.providerInstanceID {
            if let option = modelOptions.first(where: { $0.providerInstanceID == instanceID }),
                let driver = option.providerDriver
            {
                return driver.rawValue
            }
            if Self.builtInHarnessDrivers.contains(instanceID) {
                return instanceID
            }
            return instanceID
        }
        return "codex"
    }

    func providerDisplayName(for task: CodexTask) -> String? {
        if let harness = codingHarness(instanceID: task.providerInstanceID) {
            return harness.displayName
        }
        return providerDriver(for: task).map {
            CodingHarnessDriver(rawValue: $0).presentation.displayName
        }
    }

    func providerDriver(
        for task: CodexTask,
        using environmentHarnesses: [CodingHarness]
    ) -> String? {
        if let harness = environmentHarnesses.first(where: {
            $0.instanceID == task.providerInstanceID
        }) {
            return harness.driver.rawValue
        }
        return task.providerInstanceID ?? "codex"
    }

    func providerDisplayName(
        for task: CodexTask,
        using environmentHarnesses: [CodingHarness]
    ) -> String? {
        if let harness = environmentHarnesses.first(where: {
            $0.instanceID == task.providerInstanceID
        }) {
            return harness.displayName
        }
        return providerDriver(for: task, using: environmentHarnesses).map {
            CodingHarnessDriver(rawValue: $0).presentation.displayName
        }
    }

    private static let builtInHarnessDrivers: Set<String> = [
        "codex", "claudeAgent", "cursor", "grok", "opencode",
    ]

    var selectedTerminal: TerminalSession? {
        terminalSessions.first { $0.id == selectedTerminalID }
    }

    var filteredTasks: [CodexTask] {
        guard let selectedProjectID else { return [] }
        return sidebarTasks(for: selectedProjectID)
    }

    func sidebarTasks(for projectID: String) -> [CodexTask] {
        let projectTasks = tasks.filter {
            $0.projectID == projectID
                && !$0.isSubagent
                && $0.status != .archived
        }
        guard !searchText.isEmpty else { return projectTasks.sorted(by: taskSort) }
        return projectTasks.filter {
            $0.title.localizedCaseInsensitiveContains(searchText)
                || $0.preview.localizedCaseInsensitiveContains(searchText)
        }.sorted(by: taskSort)
    }

    func taskState(for projectID: String) -> SurfaceLoadState {
        projectTaskStates[projectID] ?? .idle
    }

    /// Compatibility projection for diagnostics and tests. Production views
    /// request a task-local history through `timelineItems(for:)`, avoiding a
    /// global filter and sort on every render.
    var timeline: [TimelineItem] {
        timelineHistories.values.flatMap(\.items)
    }

    var selectedTaskTimeline: [TimelineItem] {
        guard let selectedTaskID else { return [] }
        return timelineItems(for: selectedTaskID)
    }

    func timelineItems(for taskID: String) -> [TimelineItem] {
        timelineHistories[taskID]?.items ?? []
    }

    var newThreadBaseBranch: String? { newThreadLocation.baseBranch }
    var newThreadUsesWorktree: Bool { newThreadLocation.createWorktree }

    var selectedTaskSubagents: [CodexTask] {
        guard let selectedTaskID else { return [] }
        return
            tasks
            .filter {
                $0.parentTaskID == selectedTaskID
                    && $0.sourceKind != "subAgentReview"
                    && $0.sourceKind != "subAgentCompact"
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    var selectedTaskSubagentStatuses: [String: SubagentLifecycleStatus] {
        var statuses: [String: SubagentLifecycleStatus] = [:]
        for item in selectedTaskTimeline {
            guard let encoded = item.metadata["agents_states"]?.data(using: .utf8),
                let reported = try? JSONDecoder().decode([String: ReportedSubagentState].self, from: encoded)
            else { continue }
            for (taskID, state) in reported {
                statuses[taskID] = state.status
            }
        }
        return statuses
    }

    func subagentLifecycleStatus(for task: CodexTask) -> SubagentLifecycleStatus {
        subagentLifecycleStatus(for: task, reportedStatuses: selectedTaskSubagentStatuses)
    }

    func subagentLifecycleStatus(
        for task: CodexTask,
        reportedStatuses: [String: SubagentLifecycleStatus]
    ) -> SubagentLifecycleStatus {
        if let reported = reportedStatuses[task.id] { return reported }
        return switch task.status {
        case .running, .waitingForApproval, .awaitingInput: .running
        case .completed, .planReady: .completed
        case .failed: .errored
        case .archived: .shutdown
        case .idle: .pendingInit
        }
    }

    var selectedTaskApprovals: [ApprovalRequest] {
        guard let selectedTaskID, selectedTask != nil else { return [] }
        return approvals.filter { $0.taskID == selectedTaskID }
    }

    var selectedTaskUserInputRequests: [UserInputRequest] {
        guard let selectedTaskID, selectedTask != nil else { return [] }
        return pendingUserInputRequests.filter { $0.taskID == selectedTaskID }
    }

    var availableComposerModels: [String] {
        availableComposerModelOptions.map(\.model)
    }

    var availableComposerModelOptions: [CodexModelOption] {
        Self.resolveAvailableComposerModelOptions(
            modelOptions: modelOptions,
            tasks: tasks,
            usesT3Backend: usesT3Backend,
            selectedTask: selectedTask,
            composerProviderInstanceID: composerProviderInstanceID,
            codingHarnesses: codingHarnesses
        )
    }

    static func resolveAvailableComposerModelOptions(
        modelOptions: [CodexModelOption],
        tasks: [CodexTask],
        usesT3Backend: Bool,
        selectedTask: CodexTask?,
        composerProviderInstanceID: String?,
        codingHarnesses: [CodingHarness]
    ) -> [CodexModelOption] {
        var options = modelOptions
        if usesT3Backend {
            if let selectedTask, selectedTask.providerInstanceID == nil {
                let defaultCodexInstanceID = codingHarnesses.first {
                    $0.driver == .codex
                }?.instanceID
                options = options.filter {
                    if let defaultCodexInstanceID {
                        return $0.providerInstanceID == defaultCodexInstanceID
                    }
                    return $0.providerDriver == .codex || $0.providerInstanceID == "codex"
                }
            } else if let providerInstanceID = selectedTask?.providerInstanceID {
                options = options.filter {
                    $0.providerInstanceID == providerInstanceID
                }
            } else if let composerProviderInstanceID,
                codingHarnesses.contains(where: {
                    $0.instanceID == composerProviderInstanceID && $0.isSelectable
                })
            {
                options = options.filter {
                    $0.providerInstanceID == composerProviderInstanceID
                }
            } else {
                options = []
            }
        }
        var seen = Set(options.map(\.model))
        let fallbackTasks: [CodexTask]
        let fallbackProviderInstanceID: String?
        if !usesT3Backend {
            fallbackTasks = tasks
            fallbackProviderInstanceID = nil
        } else if let selectedTask {
            fallbackTasks = tasks.filter {
                $0.providerInstanceID == selectedTask.providerInstanceID
            }
            fallbackProviderInstanceID = selectedTask.providerInstanceID
        } else if let composerProviderInstanceID,
            codingHarnesses.contains(where: {
                $0.instanceID == composerProviderInstanceID && $0.isSelectable
            })
        {
            fallbackTasks = tasks.filter {
                $0.providerInstanceID == composerProviderInstanceID
            }
            fallbackProviderInstanceID = composerProviderInstanceID
        } else {
            fallbackTasks = []
            fallbackProviderInstanceID = nil
        }
        let fallbackHarness = codingHarnesses.first {
            $0.instanceID == fallbackProviderInstanceID
        }
        for model in fallbackTasks.lazy.map(\.model)
        where !model.isEmpty && seen.insert(model).inserted {
            options.append(
                CodexModelOption(
                    model: model,
                    displayName: model,
                    description: "",
                    isDefault: false,
                    defaultReasoningEffort: .high,
                    supportedReasoningEfforts: [],
                    defaultServiceTier: nil,
                    serviceTiers: nil,
                    providerInstanceID: fallbackProviderInstanceID,
                    providerDriver: fallbackHarness?.driver,
                    providerDisplayName: fallbackHarness?.displayName,
                    providerAccentColor: fallbackHarness?.accentColor
                ))
        }
        return options
    }

    var baseComposerModel: String? {
        baseComposerModelOption?.model
    }

    var baseComposerModelOption: CodexModelOption? {
        if let selectedTask, !selectedTask.model.isEmpty {
            return availableComposerModelOptions.first {
                $0.model == selectedTask.model
                    && (selectedTask.providerInstanceID == nil
                        || $0.providerInstanceID == selectedTask.providerInstanceID)
            }
                ?? CodexModelOption(
                    model: selectedTask.model,
                    displayName: selectedTask.model,
                    description: "",
                    isDefault: false,
                    defaultReasoningEffort: .high,
                    supportedReasoningEfforts: [],
                    defaultServiceTier: nil,
                    serviceTiers: nil,
                    providerInstanceID: selectedTask.providerInstanceID
                )
        }
        return availableComposerModelOptions.first(where: \.isDefault)
            ?? availableComposerModelOptions.first
    }

    var effectiveComposerModel: String? {
        if let composerModel, !composerModel.isEmpty { return composerModel }
        return baseComposerModel
    }

    var effectiveComposerReasoningEffort: ReasoningEffort? {
        if let composerReasoningEffort { return composerReasoningEffort }
        guard let option = effectiveComposerModelOption,
            !option.supportedReasoningEfforts.isEmpty
        else { return nil }
        return option.defaultReasoningEffort
    }

    var effectiveComposerModelOption: CodexModelOption? {
        if let composerModel {
            if let option = availableComposerModelOptions.first(where: {
                $0.model == composerModel
                    && (composerProviderInstanceID == nil
                        || $0.providerInstanceID == composerProviderInstanceID)
            }) {
                return option
            }
            return nil
        }
        return baseComposerModelOption
    }

    var composerSupportsFastMode: Bool {
        effectiveComposerModelOption?.fastServiceTier != nil || composerFastModeDescriptor != nil
    }

    var composerFastModeEnabled: Bool {
        if let effectiveComposerServiceTier,
            effectiveComposerModelOption?.fastServiceTier?.id == effectiveComposerServiceTier
        {
            return true
        }
        guard let descriptor = composerFastModeDescriptor,
            case .boolean(let enabled) = effectiveComposerProviderOptionValue(for: descriptor)
        else { return false }
        return enabled
    }

    private var composerFastModeDescriptor: CodingHarnessOptionDescriptor? {
        effectiveComposerModelOption?.optionDescriptors?.first {
            $0.id == "fastMode" && $0.type == .boolean
        }
    }

    var effectiveComposerServiceTier: String? {
        let selected =
            composerServiceTier
            ?? selectedTask?.providerOptions["serviceTier"]?.stringValue
        guard let selected,
            effectiveComposerModelOption?.serviceTiers?.contains(where: { $0.id == selected }) == true
        else { return nil }
        return selected
    }

    var availableComposerReasoningEfforts: [ReasoningEffort] {
        effectiveComposerModelOption?.supportedReasoningEfforts
            .sorted { $0.powerRank < $1.powerRank } ?? []
    }

    var selectedTaskTokenUsage: ThreadTokenUsage? {
        selectedTaskID.flatMap { threadTokenUsage[$0] }
    }

    var isDemoMode: Bool { usesDemoContent && selectedProfile?.isDemo == true }
    var canUseWorkspace: Bool {
        if isDemoMode { return true }
        guard let selectedProfileID else { return false }
        return connectionPhase.isOnline
            && workspaceReadyProfileID == selectedProfileID
            && workspaceSyncPhase == .live
    }
    var canDisplayWorkspace: Bool {
        canUseWorkspace
    }
    var isPreparingWorkspace: Bool {
        !isDemoMode
            && selectedProfileID != nil
            && connectionPhase.isOnline
            && workspaceSyncPhase == .synchronizing
    }
    var rootDestination: AppRootDestination {
        if !hasLoadedProfiles { return .loading }
        if isManagingHosts { return .hosts }
        if canDisplayWorkspace { return .workspace }
        if usesT3Backend, !environmentWorkspaces.isEmpty { return .workspace }
        return .hosts
    }
    var hasUnsavedFileChanges: Bool { fileDocument?.text != fileDraft }
    var isLoadingTasks: Bool { tasksState.isLoading }
    var isLoadingSelectedTaskDetails: Bool { selectedTaskDetailsState.isLoading }
    var isLoadingFiles: Bool { filesState.isLoading }

    @discardableResult
    private func ensureWritableWorkspace() -> Bool {
        guard canUseWorkspace else {
            transientMessage = String(
                localized: "Host unavailable. Reconnect to fetch the latest data."
            )
            return false
        }
        return true
    }

    func selectComposerModel(_ model: String) {
        guard let option = availableComposerModelOptions.first(where: { $0.model == model }) else { return }
        selectComposerModel(option)
    }

    func selectComposerModelOption(_ optionID: String) {
        guard let option = availableComposerModelOptions.first(where: { $0.id == optionID }) else {
            return
        }
        selectComposerModel(option)
    }

    func selectComposerHarness(_ instanceID: String) {
        guard usesT3Backend, selectedTask == nil,
            let harness = codingHarnesses.first(where: {
                $0.instanceID == instanceID && $0.isSelectable
            })
        else { return }
        guard composerProviderInstanceID != harness.instanceID else { return }
        composerProviderInstanceID = harness.instanceID
        composerModel = nil
        composerProviderOptions = [:]
        composerServiceTier = nil
        composerReasoningEffort = nil
        let providerDefaultModel = harness.models.first {
            $0.isDefault == true
        }?.slug
        if let defaultOption = providerDefaultModel.flatMap({ model in
            availableComposerModelOptions.first {
                $0.providerInstanceID == harness.instanceID && $0.model == model
            }
        }) ?? availableComposerModelOptions.first {
            selectComposerModel(defaultOption)
        }
    }

    func selectComposerProviderOption(
        descriptorID: String,
        value: CodingHarnessOptionValue
    ) {
        guard
            effectiveComposerModelOption?.optionDescriptors?.contains(where: {
                $0.id == descriptorID
            }) == true
        else { return }
        composerProviderOptions[descriptorID] = value

        if effectiveComposerModelOption?.providerDriver == .codex,
            Self.reasoningProviderOptionIDs.contains(descriptorID),
            case .string(let rawValue) = value,
            let effort = ReasoningEffort(rawValue: rawValue)
        {
            selectComposerReasoningEffort(effort)
        } else if descriptorID == "serviceTier", case .string(let rawValue) = value {
            composerServiceTier = rawValue
        }
    }

    func effectiveComposerProviderOptionValue(
        for descriptor: CodingHarnessOptionDescriptor
    ) -> CodingHarnessOptionValue? {
        composerProviderOptions[descriptor.id]
            ?? selectedTask?.providerOptions[descriptor.id]
            ?? descriptor.currentValue
    }

    private func selectComposerModel(_ option: CodexModelOption) {
        if let selectedTask {
            let matchesBoundProvider: Bool
            if let providerInstanceID = selectedTask.providerInstanceID {
                matchesBoundProvider = option.providerInstanceID == providerInstanceID
            } else {
                matchesBoundProvider =
                    option.providerDriver == .codex
                    || option.providerInstanceID == "codex"
                    || option.providerInstanceID == nil
            }
            guard matchesBoundProvider else {
                transientMessage = String(localized: "Start a new thread to change coding agents.")
                return
            }
        }
        if let selectedTask,
            let harness = codingHarness(instanceID: selectedTask.providerInstanceID),
            harness.requiresNewThreadForModelChange,
            option.model != selectedTask.model
        {
            transientMessage = String(localized: "Start a new thread to change this agent's model.")
            return
        }
        composerModel = option.model
        composerProviderInstanceID = option.providerInstanceID
        seedComposerProviderOptions(from: option)
        restoreComposerServiceTier(for: option)
        if let key = currentComposerContextKey,
            let remembered = composerReasoningEfforts[key] ?? persistedComposerReasoningEffort(for: key),
            option.supportedReasoningEfforts.contains(remembered)
        {
            selectComposerReasoningEffort(remembered)
            return
        }
        selectComposerReasoningEffort(
            option.supportedReasoningEfforts.isEmpty ? nil : option.defaultReasoningEffort
        )
    }

    func clearComposerModelOverride() {
        composerModel = nil
        if !usesT3Backend {
            composerProviderInstanceID = nil
        }
        composerProviderOptions = [:]
        composerServiceTier = nil
        reconcileComposerModelSelection()
    }

    func selectComposerReasoningEffort(_ effort: ReasoningEffort) {
        guard availableComposerReasoningEfforts.contains(effort) else { return }
        selectComposerReasoningEffort(Optional(effort))
    }

    func setComposerFastMode(_ enabled: Bool) {
        guard let option = effectiveComposerModelOption else { return }
        if option.fastServiceTier != nil {
            composerServiceTier =
                enabled
                ? option.fastServiceTier?.id
                : standardServiceTierID(for: option)
            if let serviceTier = composerServiceTier {
                composerProviderOptions["serviceTier"] = .string(serviceTier)
            } else {
                composerProviderOptions.removeValue(forKey: "serviceTier")
            }
        } else if let descriptor = composerFastModeDescriptor {
            selectComposerProviderOption(
                descriptorID: descriptor.id,
                value: .boolean(enabled)
            )
        }
    }

    func selectComposerPermissionMode(_ mode: ComposerPermissionMode) {
        let selectedMode: ComposerPermissionMode
        if usesT3Backend {
            selectedMode =
                switch mode {
                case .supervised, .autoAcceptEdits, .automatic, .fullAccess: mode
                case .askForApproval, .approveForMe, .custom: .autoAcceptEdits
                }
        } else {
            selectedMode =
                switch mode {
                case .askForApproval, .approveForMe, .fullAccess, .custom: mode
                case .supervised, .autoAcceptEdits, .automatic: .askForApproval
                }
        }
        composerPermissionMode = selectedMode
        if let sandboxMode = selectedMode.sandboxMode {
            composerSandboxMode = sandboxMode
        }
        if let approvalPolicy = selectedMode.approvalPolicy {
            composerApprovalPolicy = approvalPolicy
        }
    }

    var availableComposerPermissionModes: [ComposerPermissionMode] {
        usesT3Backend
            ? [.supervised, .autoAcceptEdits, .automatic, .fullAccess]
            : [.askForApproval, .approveForMe, .fullAccess, .custom]
    }

    var supportsPlanActions: Bool {
        true
    }

    var composerSandboxOverride: SandboxMode? {
        composerPermissionMode == .custom ? nil : composerSandboxMode
    }

    var composerApprovalOverride: CodexApprovalPolicy? {
        composerPermissionMode == .custom ? nil : composerApprovalPolicy
    }

    func start() async {
        guard !started else { return }
        started = true
        startStreams()
        if usesDemoContent {
            #if DEBUG
                if ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_MULTI_ENVIRONMENTS"] == "1" {
                    profiles = DemoContent.multiEnvironmentProfiles
                    selectedProfileID = DemoContent.studioProfileID
                    hasLoadedProfiles = true
                    loadMultiEnvironmentDemo()
                    return
                }
                if ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_HOSTS"] == "1" {
                    profiles = DemoContent.hostManagementProfiles
                    selectedProfileID = profiles.first?.id
                    hasLoadedProfiles = true
                    isManagingHosts = true
                    connectionPhase = .disconnected
                    return
                }
            #endif
            profiles = [DemoContent.profile]
            selectedProfileID = DemoContent.profile.id
            hasLoadedProfiles = true
            loadDemo()
            return
        }
        do {
            let stored = try await profileStore.loadProfiles()
            let remoteProfiles = stored.filter { !$0.isDemo }
            if remoteProfiles.count != stored.count {
                try await profileStore.saveProfiles(remoteProfiles)
            }
            profiles = remoteProfiles
            let storedSelection = try? await profileStore.loadSelectedProfileID()
            selectedProfileID =
                storedSelection.flatMap { selected in
                    profiles.contains(where: { $0.id == selected }) ? selected : nil
                } ?? profiles.first?.id
            try? await profileStore.saveSelectedProfileID(selectedProfileID)
            hasLoadedProfiles = true
            await configureEnvironmentSessions()
            if selectedProfileID == nil {
                enterUnpairedState()
            } else {
                await loadSelectedProfile()
            }
        } catch {
            profiles = []
            selectedProfileID = nil
            hasLoadedProfiles = true
            enterUnpairedState()
            present(error, title: String(localized: "Secure storage unavailable"))
        }
    }

    func selectProfile(_ id: UUID) async {
        guard profiles.contains(where: { $0.id == id }) else { return }
        let previousTransition = profileTransitionTask
        previousTransition?.cancel()
        let generation = UUID()
        profileTransitionGeneration = generation
        let transition = Task { @MainActor [weak self] in
            if let previousTransition {
                await previousTransition.value
            }
            guard !Task.isCancelled, let self else { return }
            await self.performProfileSelection(id)
        }
        profileTransitionTask = transition
        await transition.value
        guard profileTransitionGeneration == generation else { return }
        profileTransitionTask = nil

    }

    func openProfile(_ id: UUID) async {
        guard profiles.contains(where: { $0.id == id }) else { return }

        if id == selectedProfileID {
            if !canDisplayWorkspace {
                switch connectionPhase {
                case .disconnected, .offline, .backoff, .blocked, .failed:
                    await reconnect()
                case .connecting, .connected, .reconnecting:
                    return
                }
            }
        } else {
            await selectProfile(id)
        }

        guard selectedProfileID == id, canDisplayWorkspace else { return }
        await clearSelectedThreadForNewThread()
        isManagingHosts = false
    }

    private func performProfileSelection(_ id: UUID) async {
        guard id != selectedProfileID, profiles.contains(where: { $0.id == id }) else { return }
        connectionIntentGeneration = UUID()
        workspaceReadyProfileID = nil
        guard !Task.isCancelled else { return }
        stashCurrentWorkspaceDrafts()
        resetFullAccessForContextChange()
        stashCurrentProjectSessionSelection()
        clearRemoteState()
        connectionPhase = .disconnected
        workspaceSyncPhase = .error(message: String(localized: "Switching hosts"))
        selectedProfileID = id
        try? await profileStore.saveSelectedProfileID(id)
        guard !Task.isCancelled, selectedProfileID == id else { return }
        if !(remote is any EnvironmentSessionRegistryServicing) {
            await remote.disconnect()
        }
        guard !Task.isCancelled, selectedProfileID == id else { return }
        await loadSelectedProfile()
    }

    func selectProject(_ id: String) async {
        guard id != selectedProjectID, projects.contains(where: { $0.id == id }) else { return }
        saveCurrentComposerDraft()
        resetFullAccessForContextChange()
        stashCurrentFileDraft()
        stashCurrentProjectSessionSelection()
        clearProjectSurfaceState()
        selectedProjectID = id
        explicitlyUnselectedTaskContext = currentProjectContextKey
        tasksState = taskState(for: id)
        selectedTaskID = nil
        pruneTimelineHistories()
        persistWorkspaceSelection()
        let targetContext = currentProjectContextKey
        restoreProjectWorkspaceState()
        guard !isDemoMode else { return }
        guard await loadTasks(projectID: id, selectFirstTask: false) else { return }
        guard await loadProjectTools(projectID: id) else { return }
        guard currentProjectContextKey == targetContext else { return }
        selectedTaskID = nil
        diffs = []
        restoreComposerDraft()
    }

    func selectComposerContext(_ id: String) async {
        guard projects.contains(where: { $0.id == id }) else { return }
        let profileID = selectedProfileID
        let draft = composerText
        let attachments = composerAttachments
        if id == selectedProjectID {
            saveCurrentComposerDraft()
            resetFullAccessForContextChange()
            selectedTaskID = nil
            pruneTimelineHistories()
            explicitlyUnselectedTaskContext = currentProjectContextKey
            selectedTaskDetailsState = .idle
            diffs = []
            persistWorkspaceSelection()
            restoreComposerDraft()
            if usesT3Backend {
                reconcileComposerModelSelection()
            }
        } else {
            await selectProject(id)
        }
        guard selectedProfileID == profileID, selectedProjectID == id, selectedTaskID == nil else { return }
        composerText = draft
        composerAttachments = attachments
        saveCurrentComposerDraft()
    }

    func beginNewThread() async {
        guard let selectedProjectID else { return }
        await clearSelectedThreadForNewThread()
        await loadProjectGitContext(projectID: selectedProjectID, resetNewThreadLocation: true)
    }

    func beginNewThread(in projectID: String) async {
        guard projects.contains(where: { $0.id == projectID }) else { return }
        if projectID != selectedProjectID || selectedTaskID != nil {
            await selectComposerContext(projectID)
        }
        guard selectedProjectID == projectID, selectedTaskID == nil else { return }
        await loadProjectGitContext(projectID: projectID, resetNewThreadLocation: true)
    }

    func beginNewThread(profileID: UUID, projectID: String) async {
        guard profiles.contains(where: { $0.id == profileID }) else { return }
        if profileID != selectedProfileID {
            pendingEnvironmentThreadSelection = PendingEnvironmentThreadSelection(
                profileID: profileID,
                projectID: projectID,
                threadID: nil
            )
            await selectProfile(profileID)
            return
        }
        guard selectedProfileID == profileID,
            projects.contains(where: { $0.id == projectID })
        else { return }
        await beginNewThread(in: projectID)
        isManagingHosts = false
    }

    private func clearSelectedThreadForNewThread() async {
        explicitlyUnselectedTaskContext = currentProjectContextKey
        guard selectedTaskID != nil else {
            persistWorkspaceSelection()
            return
        }
        saveCurrentComposerDraft()
        resetFullAccessForContextChange()
        resetComposerRunOverrides()
        selectedTaskID = nil
        pruneTimelineHistories()
        selectedTaskDetailsState = .idle
        diffs = []
        restoreComposerDraft()
        resetNewThreadLocation()
        reconcileComposerModelSelection()
        persistWorkspaceSelection()
    }

    func selectNewThreadWorkspace(branch: String?, createWorktree: Bool) {
        if createWorktree {
            guard let branch else { return }
            selectNewThreadLocation(.newWorktree(baseBranch: branch))
        } else if let currentBranch = projectGitContext?.currentBranch {
            selectNewThreadLocation(.currentBranch(currentBranch))
        } else {
            selectNewThreadLocation(.projectDirectory)
        }
    }

    func selectNewThreadLocation(_ location: NewThreadLocation) {
        guard selectedTask == nil else { return }
        switch location {
        case .projectDirectory:
            guard projectGitContext?.currentBranch == nil else { return }
        case .currentBranch(let branch):
            guard projectGitContext?.currentBranch == branch else { return }
        case .newWorktree(let baseBranch):
            guard projectGitContext?.supportsWorktrees == true,
                projectGitContext?.branches.contains(baseBranch) == true
            else { return }
        }
        newThreadLocation = location
    }

    func selectTask(_ id: String) async {
        guard let task = tasks.first(where: { $0.id == id }),
            projects.contains(where: { $0.id == task.projectID })
        else { return }
        if task.projectID != selectedProjectID {
            await selectProject(task.projectID)
        }
        guard task.projectID == selectedProjectID else { return }
        guard id != selectedTaskID else { return }
        saveCurrentComposerDraft()
        resetFullAccessForContextChange()
        resetComposerRunOverrides()
        diffs = []
        selectedTaskID = id
        pruneTimelineHistories()
        explicitlyUnselectedTaskContext = nil
        persistWorkspaceSelection()
        selectedTaskDetailsState = .idle
        restoreComposerDraft()
        reconcileComposerModelSelection()
        if let index = tasks.firstIndex(where: { $0.id == id }) {
            tasks[index].unreadCount = 0
        }
        guard !isDemoMode else {
            selectedTaskDetailsState = .loaded
            return
        }
        await loadTaskDetails(id)
    }

    func openThread(
        profileID: UUID,
        projectID: String,
        threadID: String
    ) async {
        guard profiles.contains(where: { $0.id == profileID }) else { return }
        if profileID != selectedProfileID {
            pendingEnvironmentThreadSelection = PendingEnvironmentThreadSelection(
                profileID: profileID,
                projectID: projectID,
                threadID: threadID
            )
            await selectProfile(profileID)
            return
        }

        if projectID != selectedProjectID {
            await selectProject(projectID)
        }
        guard selectedProfileID == profileID,
            selectedProjectID == projectID,
            tasks.contains(where: { $0.id == threadID && $0.projectID == projectID })
        else {
            return
        }
        await selectTask(threadID)
        isManagingHosts = false
    }

    func reconnect() async {
        alert = nil
        switch connectionPhase {
        case .offline, .connecting, .reconnecting, .backoff, .blocked(_, .reconnect):
            await remote.retryNow()
        case .disconnected, .connected, .blocked(_, .pair), .failed:
            await connectSelectedProfile()
        }
    }

    func setApplicationActive(_ active: Bool) async {
        await remote.setApplicationActive(active)
    }

    /// Discards all iPad-side host state after suspension and adopts a fresh
    /// snapshot. A surviving authenticated transport is reused; transport
    /// recovery remains responsible for reconnecting a dead socket.
    func resumeFromBackground() async {
        guard started, let profileID = selectedProfileID, !isDemoMode else { return }
        stashCurrentWorkspaceDrafts()
        alert = nil
        invalidateRemoteWorkspace(preservingSelection: true)
        profileCheckpointSequences.removeValue(forKey: profileID)
        await remote.restoreCheckpoint(sequence: nil, profileID: profileID)
        guard selectedProfileID == profileID else { return }
        if connectionPhase.isOnline {
            await synchronizeSelectedProfileIfNeeded(
                expectedProfileID: profileID,
                expectedStateGeneration: hostStateGeneration,
                expectedIntentGeneration: connectionIntentGeneration
            )
        } else {
            await connectSelectedProfile()
        }
    }

    func disconnect() async {
        connectionIntentGeneration = UUID()
        stashCurrentWorkspaceDrafts()
        invalidateRemoteWorkspace(preservingSelection: true)
        connectionPhase = .disconnected
        workspaceSyncPhase = .error(message: String(localized: "Disconnected"))
        await remote.disconnect()
    }

    func completePairing(profile: HostProfile, code: String) async -> Bool {
        let wasKnownProfile = profiles.contains { $0.id == profile.id }
        let shouldActivatePairedProfile = !wasKnownProfile || selectedProfileID == profile.id
        stashCurrentWorkspaceDrafts()
        if shouldActivatePairedProfile, selectedProfileID != profile.id {
            resetFullAccessForContextChange()
        }
        let previousCredential: PairingCredential?
        do {
            previousCredential =
                wasKnownProfile
                ? try await profileStore.credential(for: profile.id)
                : nil
        } catch {
            present(error, title: String(localized: "Pairing failed"))
            return false
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let paired = try await pairingService.claimAndComplete(
                profile: profile,
                confirmationCode: code
            )
            var updatedProfiles = profiles
            if let index = updatedProfiles.firstIndex(where: { $0.id == profile.id }) {
                updatedProfiles[index] = paired
            } else {
                updatedProfiles.removeAll(where: \.isDemo)
                updatedProfiles.append(paired)
            }
            try await profileStore.saveProfiles(updatedProfiles)
            if shouldActivatePairedProfile {
            }
            if shouldActivatePairedProfile,
                !(remote is any EnvironmentSessionRegistryServicing)
            {
                await remote.disconnect()
            }
            profiles = updatedProfiles
            if shouldActivatePairedProfile {
                selectedProfileID = paired.id
                try? await profileStore.saveSelectedProfileID(paired.id)
            }
            await configureEnvironmentSessions()
            profileCheckpointSequences.removeValue(forKey: paired.id)
            profilesRequiringFreshSnapshot.remove(paired.id)
            await remote.restoreCheckpoint(sequence: nil, profileID: paired.id)
            activeSheet = nil
            pairingTargetProfileID = nil
            if shouldActivatePairedProfile {
                clearRemoteState()
                await connectSelectedProfile()
            } else {
                transientMessage = String(localized: "Environment paired")
            }
            return true
        } catch {
            if wasKnownProfile {
                if let previousCredential {
                    try? await profileStore.saveCredential(previousCredential)
                } else {
                    try? await profileStore.removeCredential(for: profile.id)
                }
            } else {
                try? await profileStore.removeProfile(id: profile.id)
            }
            present(error, title: String(localized: "Pairing failed"))
            return false
        }
    }

    func removeProfile(_ profile: HostProfile, revokeRemote: Bool = true) async {
        guard !profile.isDemo else { return }
        let isRemovingSelectedProfile = selectedProfileID == profile.id
        if isRemovingSelectedProfile {
            stashCurrentWorkspaceDrafts()
            resetFullAccessForContextChange()
        }
        do {
            if isRemovingSelectedProfile {
            }
            if revokeRemote, let credential = try await profileStore.credential(for: profile.id) {
                do {
                    try await pairingService.revoke(profile: profile, credential: credential)
                } catch {
                    // T3 direct clients cannot revoke their own active bearer
                    // session. Local unlinking must still succeed; server-side
                    // access can be removed from T3's access-management UI.
                    transientMessage = String(
                        localized: "Host removed locally. Revoke its access in T3 if needed."
                    )
                }
            }
            if let registry = remote as? any EnvironmentSessionRegistryServicing {
                await registry.removeEnvironment(profileID: profile.id)
            } else if isRemovingSelectedProfile {
                await remote.disconnect()
            }
            try await profileStore.removeProfile(id: profile.id)
            removeLocalState(for: profile.id)
            profileCheckpointSequences.removeValue(forKey: profile.id)
            profilesRequiringFreshSnapshot.remove(profile.id)
            profiles.removeAll { $0.id == profile.id }
            environmentWorkspaces.removeValue(forKey: profile.id)
            if isRemovingSelectedProfile {
                selectedProfileID = profiles.first?.id
                try? await profileStore.saveSelectedProfileID(selectedProfileID)
                if selectedProfileID == nil {
                    enterUnpairedState()
                } else {
                    await loadSelectedProfile()
                }
            }
            await configureEnvironmentSessions()
        } catch {
            present(error, title: String(localized: "Could not remove profile"))
        }
    }

    @discardableResult
    func updateEnvironment(
        profileID: UUID,
        name: String,
        baseURL: URL
    ) async -> Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty,
            trimmedName.count <= 160,
            baseURL.isValidSecureCodexHost,
            let normalizedBaseURL = t3EnvironmentBaseURL(from: baseURL),
            let index = profiles.firstIndex(where: { $0.id == profileID })
        else {
            return false
        }
        var updated = profiles[index]
        let endpointChanged =
            updated.baseURL.slopLinkNormalizedBaseURL
            != normalizedBaseURL.slopLinkNormalizedBaseURL
        updated.name = trimmedName
        updated.baseURL = normalizedBaseURL
        do {
            var updatedProfiles = profiles
            updatedProfiles[index] = updated
            try await profileStore.saveProfiles(updatedProfiles)
            profiles = updatedProfiles
            await configureEnvironmentSessions()
            if selectedProfileID == profileID, endpointChanged {
                await loadSelectedProfile()
            }
            return true
        } catch {
            present(error, title: String(localized: "Could not update environment"))
            return false
        }
    }

    func reconnectEnvironment(profileID: UUID) async {
        if let registry = remote as? any EnvironmentSessionRegistryServicing {
            await registry.reconnect(profileID: profileID)
        } else if profileID == selectedProfileID {
            await reconnect()
        }
    }

    @discardableResult
    func addComposerAttachment(name: String, data: Data, mimeType: String) -> Bool {
        let perAttachmentLimit = 1_048_576
        let totalLimit = 2_097_152
        guard !usesT3Backend || mimeType.lowercased().hasPrefix("image/") else {
            alert = AppAlert(
                title: String(localized: "Image required"),
                message: String(
                    localized: "T3 currently accepts image attachments only. Choose a photo or image file."
                )
            )
            return false
        }
        guard data.count <= perAttachmentLimit else {
            alert = AppAlert(
                title: String(localized: "Attachment too large"),
                message: String(localized: "Choose an attachment no larger than 1 MiB.")
            )
            return false
        }
        guard composerAttachments.count < 4 else {
            alert = AppAlert(
                title: String(localized: "Attachment limit reached"),
                message: String(localized: "A turn can include up to four attachments.")
            )
            return false
        }
        guard composerAttachments.reduce(0, { $0 + $1.data.count }) + data.count <= totalLimit else {
            alert = AppAlert(
                title: String(localized: "Attachments too large"),
                message: String(localized: "Attachments for one turn can total up to 2 MiB.")
            )
            return false
        }
        composerAttachments.append(
            ComposerAttachment(
                name: String(name.prefix(255)),
                data: data,
                mimeType: mimeType.isEmpty ? "application/octet-stream" : mimeType
            )
        )
        return true
    }

    @discardableResult
    func createTask(
        prompt: String,
        model: String? = nil,
        reasoningEffort: ReasoningEffort? = nil,
        serviceTier: String? = nil,
        providerInstanceID: String? = nil,
        providerOptions: [String: CodingHarnessOptionValue] = [:],
        sandboxMode: SandboxMode? = nil,
        approvalPolicy: CodexApprovalPolicy? = nil,
        baseBranch: String? = nil,
        createWorktree: Bool = false,
        attachments: [ComposerAttachment] = []
    ) async -> Bool {
        guard let project = selectedProject else { return false }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { return false }
        if usesT3Backend {
            guard let providerInstanceID,
                codingHarnesses.contains(where: {
                    $0.instanceID == providerInstanceID && $0.isSelectable
                })
            else {
                transientMessage = String(localized: "No coding agent is ready on this host.")
                return false
            }
        }
        if isDemoMode {
            transientMessage = String(localized: "Pair a T3 Code environment to create tasks.")
            return false
        }
        guard ensureWritableWorkspace() else { return false }
        let requestContext = currentProjectContextKey
        let originatingComposerContext = currentComposerContextKey
        let requestedReasoningEffort = reasoningEffort ?? composerReasoningEffort
        let usedReasoningEffort = requestedReasoningEffort.flatMap { effort in
            availableComposerReasoningEfforts.contains(effort) ? effort : composerReasoningEffort
        }
        let usedSandboxMode: SandboxMode?
        if let sandboxMode {
            usedSandboxMode = sandboxMode
        } else {
            usedSandboxMode = composerSandboxOverride
        }
        let usedApprovalPolicy: CodexApprovalPolicy?
        if let approvalPolicy {
            usedApprovalPolicy = approvalPolicy
        } else {
            usedApprovalPolicy = composerApprovalOverride
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let remoteAttachments = attachments.map {
                T3Attachment(name: $0.name, mimeType: $0.mimeType, base64: $0.data.base64URLEncodedString())
            }
            let result = try await remote.perform(
                .createTask(
                    projectID: project.id,
                    prompt: text.isEmpty ? String(localized: "Please review the attached file(s).") : text,
                    model: model,
                    reasoningEffort: usedReasoningEffort,
                    serviceTier: serviceTier,
                    sandboxMode: usedSandboxMode,
                    approvalPolicy: usedApprovalPolicy,
                    baseBranch: baseBranch,
                    createWorktree: createWorktree,
                    attachments: remoteAttachments,
                    providerInstanceID: usesT3Backend ? providerInstanceID : nil,
                    providerOptions: usesT3Backend ? providerOptions : [:]
                ))
            let task = try T3WorkspaceAdapter.decodeTask(result)
            resetOneTurnFullAccess(usedSandboxMode: usedSandboxMode)
            guard currentProjectContextKey == requestContext else { return true }
            if task.projectID != selectedProjectID {
                _ = await loadProjects(preferredProjectID: task.projectID)
            }
            if task.projectID == selectedProjectID {
                upsert(task)
                selectedTaskID = task.id
                explicitlyUnselectedTaskContext = nil
                if let originatingComposerContext,
                    originatingComposerContext.taskID == nil
                {
                    composerReasoningEfforts.removeValue(forKey: originatingComposerContext)
                }
                if let usedReasoningEffort {
                    selectComposerReasoningEffort(usedReasoningEffort)
                } else {
                    restoreComposerReasoningEffort()
                }
                persistWorkspaceSelection()
                activeSheet = nil
                resetNewThreadLocation()
                _ = await loadTaskDetails(task.id)
            }
            return true
        } catch {
            presentRemote(error, title: String(localized: "Could not create task"))
            return false
        }
    }

    func sendComposer() async {
        guard !isSendingComposer else { return }
        isSendingComposer = true
        defer { isSendingComposer = false }
        guard ensureWritableWorkspace() else { return }
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !composerAttachments.isEmpty else { return }
        guard selectedTask != nil || canStartNewThreadWithActiveHarness else {
            transientMessage = String(localized: "No coding agent is ready on this host.")
            return
        }
        guard composerAttachments.count <= 4,
            composerAttachments.allSatisfy({ $0.data.count <= 1_048_576 }),
            composerAttachments.reduce(0, { $0 + $1.data.count }) <= 2_097_152
        else {
            alert = AppAlert(
                title: String(localized: "Attachments too large"),
                message: String(localized: "Attach up to four files, no more than 1 MiB each and 2 MiB total.")
            )
            return
        }
        let draftAttachments = composerAttachments
        let draftContext = currentComposerContextKey
        let attachments = draftAttachments.map {
            T3Attachment(name: $0.name, mimeType: $0.mimeType, base64: $0.data.base64URLEncodedString())
        }
        composerText = ""
        composerAttachments = []

        guard let task = selectedTask else {
            let created = await createTask(
                prompt: text,
                model: composerModel,
                reasoningEffort: composerReasoningEffort,
                serviceTier: effectiveComposerServiceTier,
                providerInstanceID: composerProviderInstanceID,
                providerOptions: composerProviderOptions,
                sandboxMode: composerSandboxOverride,
                approvalPolicy: composerApprovalOverride,
                baseBranch: newThreadLocation.baseBranch,
                createWorktree: newThreadLocation.createWorktree,
                attachments: draftAttachments
            )
            if !created {
                restoreFailedComposerTurn(text: text, attachments: draftAttachments, context: draftContext)
            } else if let draftContext {
                removeComposerDraft(for: draftContext)
            }
            return
        }

        if isDemoMode {
            let next = (timelineItems(for: task.id).last?.sequence ?? 0) + 1
            upsert(
                TimelineItem(
                    id: UUID().uuidString, taskID: task.id, sequence: next,
                    kind: .userMessage, body: text, createdAt: Date(), state: .succeeded, metadata: [:]
                ))
            if ProcessInfo.processInfo.environment[
                "SLOPLINK_UI_TEST_STREAMING_TAIL_FOLLOW"
            ] == "1" {
                let responseID = "timeline-tail-follow-assistant"
                let responseDate = Date()
                let responseSegments = [
                    "I’m following the active response as it develops.",
                    "\n\nThe first update checks the current workspace and keeps the newest line visible above the composer.",
                    "\n\nThe second update adds enough detail to grow the response while preserving smooth reader-controlled motion.",
                    "\n\nThe third update confirms that programmatic layout changes do not detach the conversation from its live tail.",
                    "\n\nStreaming follow check complete.",
                ]
                var responseBody = ""
                for (index, segment) in responseSegments.enumerated() {
                    let isFinalSegment = index == responseSegments.count - 1
                    responseBody += segment
                    upsert(
                        TimelineItem(
                            id: responseID,
                            taskID: task.id,
                            sequence: next + 1,
                            kind: .assistantMessage,
                            body: responseBody,
                            createdAt: responseDate,
                            state: isFinalSegment ? .succeeded : .streaming,
                            metadata: [:]
                        ))
                    if !isFinalSegment {
                        try? await Task.sleep(for: .milliseconds(120))
                    }
                }
            } else {
                upsert(
                    TimelineItem(
                        id: UUID().uuidString, taskID: task.id, sequence: next + 1,
                        kind: .notice,
                        body: String(localized: "Demo mode is offline. Pair a host to run this request."),
                        createdAt: Date(), state: .succeeded, metadata: [:]
                    ))
            }
            if let draftContext { removeComposerDraft(for: draftContext) }
            return
        }
        let usedSandboxMode = composerSandboxOverride
        do {
            let result = try await remote.perform(
                .sendMessage(
                    taskID: task.id,
                    text: text,
                    model: composerModel,
                    reasoningEffort: composerReasoningEffort,
                    serviceTier: effectiveComposerServiceTier,
                    sandboxMode: usedSandboxMode,
                    approvalPolicy: composerApprovalOverride,
                    attachments: attachments,
                    providerOptions: usesT3Backend ? composerProviderOptions : [:]
                ))
            let turn = try T3WorkspaceAdapter.decodeTurnState(result)
            applyTaskPatch(id: turn.threadID, title: nil, status: .running, currentTurnID: turn.turnID)
            if let draftContext { removeComposerDraft(for: draftContext) }
            resetOneTurnFullAccess(usedSandboxMode: usedSandboxMode)
        } catch {
            restoreFailedComposerTurn(text: text, attachments: draftAttachments, context: draftContext)
            presentRemote(error, title: String(localized: "Message was not sent"))
        }
    }

    @discardableResult
    func sendPlanFollowUp(
        _ prompt: String,
        planAction: T3PlanAction? = nil
    ) async -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let initialTask = selectedTask else { return false }
        guard initialTask.status != .running,
            initialTask.status != .waitingForApproval,
            initialTask.status != .awaitingInput
        else {
            transientMessage = String(localized: "Wait for the current turn to finish before continuing the plan.")
            return false
        }
        guard ensureWritableWorkspace() else { return false }

        if isDemoMode {
            let next = (timelineItems(for: initialTask.id).last?.sequence ?? 0) + 1
            upsert(
                TimelineItem(
                    id: UUID().uuidString, taskID: initialTask.id, sequence: next,
                    kind: .userMessage, body: text, createdAt: Date(), state: .succeeded, metadata: [:]
                ))
            upsert(
                TimelineItem(
                    id: UUID().uuidString, taskID: initialTask.id, sequence: next + 1,
                    kind: .notice,
                    body: String(localized: "Demo mode is offline. Pair a host to run this request."),
                    createdAt: Date(), state: .succeeded, metadata: [:]
                ))
            return true
        }

        guard selectedTaskID == initialTask.id, let task = selectedTask else { return false }
        guard task.status != .running,
            task.status != .waitingForApproval,
            task.status != .awaitingInput
        else {
            transientMessage = String(localized: "Wait for the current turn to finish before continuing the plan.")
            return false
        }

        let usedSandboxMode = composerSandboxOverride
        do {
            let result = try await remote.perform(
                .sendMessage(
                    taskID: task.id,
                    text: text,
                    model: composerModel,
                    reasoningEffort: composerReasoningEffort,
                    serviceTier: effectiveComposerServiceTier,
                    sandboxMode: usedSandboxMode,
                    approvalPolicy: composerApprovalOverride,
                    attachments: [],
                    planAction: usesT3Backend ? planAction : nil,
                    providerOptions: usesT3Backend ? composerProviderOptions : [:]
                ))
            let turn = try T3WorkspaceAdapter.decodeTurnState(result)
            applyTaskPatch(id: turn.threadID, title: nil, status: .running, currentTurnID: turn.turnID)
            resetOneTurnFullAccess(usedSandboxMode: usedSandboxMode)
            return true
        } catch {
            presentRemote(error, title: String(localized: "Plan follow-up was not sent"))
            return false
        }
    }

    func interruptSelectedTask() async {
        guard let task = selectedTask, !isDemoMode else { return }
        let turnID = task.currentTurnID
        guard usesT3Backend || turnID != nil else { return }
        guard ensureWritableWorkspace() else { return }
        do {
            _ = try await remote.perform(.interruptTask(taskID: task.id, turnID: turnID))
            applyTaskPatch(id: task.id, title: nil, status: .idle, currentTurnID: nil)
        } catch {
            presentRemote(error, title: String(localized: "Could not stop task"))
        }
    }

    func setArchived(_ archived: Bool, task: CodexTask) async {
        if isDemoMode {
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                tasks[index].status = archived ? .archived : .idle
                tasks[index].updatedAt = .now
                reconcileArchivedSelection(for: tasks[index])
            }
            return
        }
        guard ensureWritableWorkspace() else { return }
        do {
            let result = try await remote.perform(.archiveTask(taskID: task.id, archived: archived))
            let updated = try T3WorkspaceAdapter.decodeTask(result)
            upsert(updated)
            reconcileArchivedSelection(for: updated)
        } catch {
            presentRemote(error, title: String(localized: "Could not update task"))
        }
    }

    func setSettled(_ settled: Bool, task: CodexTask) async {
        guard supportsThreadSettlement else { return }
        if isDemoMode {
            guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
            tasks[index].settledOverride = settled ? "settled" : "active"
            tasks[index].settledAt = settled ? .now : nil
            tasks[index].updatedAt = .now
            return
        }
        guard ensureWritableWorkspace() else { return }
        do {
            let result = try await remote.perform(
                .setTaskSettled(taskID: task.id, settled: settled)
            )
            upsert(try T3WorkspaceAdapter.decodeTask(result))
        } catch {
            presentRemote(error, title: String(localized: "Could not update thread"))
        }
    }

    func setArchived(_ archived: Bool, thread: ScopedEnvironmentThread) async {
        if thread.profileID == selectedProfileID {
            await setArchived(archived, task: thread.task)
            return
        }
        if isDemoMode {
            updateDemoEnvironmentThread(thread) { task in
                task.status = archived ? .archived : .idle
                task.updatedAt = .now
            }
            return
        }
        guard let registry = remote as? any EnvironmentSessionRegistryServicing else { return }
        do {
            _ = try await registry.perform(
                .archiveTask(taskID: thread.task.id, archived: archived),
                profileID: thread.profileID
            )
        } catch {
            presentRemote(error, title: String(localized: "Could not update task"))
        }
    }

    func setSettled(_ settled: Bool, thread: ScopedEnvironmentThread) async {
        guard thread.capabilities.supportsThreadSettlement == true else { return }
        if thread.profileID == selectedProfileID {
            await setSettled(settled, task: thread.task)
            return
        }
        if isDemoMode {
            updateDemoEnvironmentThread(thread) { task in
                task.settledOverride = settled ? "settled" : "active"
                task.settledAt = settled ? .now : nil
                task.updatedAt = .now
            }
            return
        }
        guard let registry = remote as? any EnvironmentSessionRegistryServicing else { return }
        do {
            _ = try await registry.perform(
                .setTaskSettled(taskID: thread.task.id, settled: settled),
                profileID: thread.profileID
            )
        } catch {
            presentRemote(error, title: String(localized: "Could not update thread"))
        }
    }

    private func updateDemoEnvironmentThread(
        _ thread: ScopedEnvironmentThread,
        update: (inout CodexTask) -> Void
    ) {
        guard var workspace = environmentWorkspaces[thread.profileID],
            let index = workspace.tasks.firstIndex(where: {
                $0.id == thread.task.id && $0.projectID == thread.project.id
            })
        else { return }
        update(&workspace.tasks[index])
        workspace.updatedAt = .now
        environmentWorkspaces[thread.profileID] = workspace
        if thread.profileID == selectedProfileID,
            let activeIndex = tasks.firstIndex(where: {
                $0.id == thread.task.id && $0.projectID == thread.project.id
            })
        {
            update(&tasks[activeIndex])
        }
    }

    func resolve(_ approval: ApprovalRequest, decision: ApprovalDecision) async {
        if isDemoMode {
            approvals.removeAll { $0.id == approval.id }
            pruneTimelineHistories()
            transientMessage =
                decision == .deny
                ? String(localized: "Approval denied")
                : String(localized: "Approval granted in demo")
            return
        }
        guard ensureWritableWorkspace() else { return }
        do {
            _ = try await remote.perform(.resolveApproval(id: approval.id, decision: decision))
            approvals.removeAll { $0.id == approval.id }
            pruneTimelineHistories()
        } catch {
            presentRemote(error, title: String(localized: "Could not answer approval"))
        }
    }

    @discardableResult
    func resolve(
        _ request: UserInputRequest,
        answers: [String: UserInputAnswer]
    ) async -> Bool {
        guard let answers = request.normalizedAnswers(from: answers) else {
            transientMessage = String(localized: "Answer every question before submitting.")
            return false
        }
        if isDemoMode {
            removeUserInputRequest(id: request.id)
            transientMessage = String(localized: "Answers submitted in demo")
            return true
        }
        guard ensureWritableWorkspace() else { return false }
        do {
            _ = try await remote.perform(
                .resolveUserInput(
                    taskID: request.taskID,
                    requestID: request.id,
                    answers: answers
                ))
            removeUserInputRequest(id: request.id)
            return true
        } catch {
            presentRemote(error, title: String(localized: "Could not submit answers"))
            return false
        }
    }

    private func canBeginHostRead(expectedStateGeneration: UUID) -> Bool {
        if isDemoMode { return true }
        guard connectionPhase.isOnline,
            hostStateGeneration == expectedStateGeneration
        else { return false }
        if case .error = workspaceSyncPhase { return false }
        return true
    }

    @discardableResult
    func loadFiles(
        path: String? = nil,
        presentFailure: Bool = true,
        expectedStateGeneration: UUID? = nil
    ) async -> Bool {
        guard let project = selectedProject, let context = currentProjectContextKey else { return false }
        let stateGeneration = expectedStateGeneration ?? hostStateGeneration
        guard canBeginHostRead(expectedStateGeneration: stateGeneration) else { return false }
        let requestedPath = path ?? currentFileDirectory
        currentFileDirectory = requestedPath
        fileDirectories[context] = requestedPath
        fileEntries = []
        guard selectedProfile?.capabilities.supportsFiles == true else {
            filesState = .loaded
            return true
        }
        filesState = .loading
        if isDemoMode {
            fileEntries = DemoContent.files
            filesState = .loaded
            return true
        }
        do {
            let result = try await remote.perform(.listFiles(projectID: project.id, path: requestedPath))
            let decoded = try T3WorkspaceAdapter.decodeFiles(result)
            guard currentProjectContextKey == context,
                hostStateGeneration == stateGeneration,
                currentFileDirectory == requestedPath
            else { return false }
            fileEntries = decoded
            filesState = .loaded
            return true
        } catch {
            guard currentProjectContextKey == context,
                hostStateGeneration == stateGeneration,
                currentFileDirectory == requestedPath
            else { return false }
            _ = presentFailure
            await disconnectAfterRequiredHostReadFailure(error)
            return false
        }
    }

    func navigateFiles(to path: String) async {
        await loadFiles(path: path)
    }

    func openFile(_ file: RemoteFile) async {
        guard file.kind != .directory, let project = selectedProject, let context = currentProjectContextKey else {
            return
        }
        let stateGeneration = hostStateGeneration
        guard (file.byteCount ?? 0) <= 2_097_152 else {
            alert = AppAlert(
                title: String(localized: "File too large"),
                message: String(localized: "File previews support UTF-8 files up to 2 MiB.")
            )
            return
        }
        stashCurrentFileDraft()
        selectedFilePath = file.path
        selectedFilePaths[context] = file.path
        let localDraft = retainedFileDraft(project: context, path: file.path)
        fileDocument = nil
        fileDraft = ""
        if isDemoMode {
            fileDocument = DemoContent.fileContent
            fileDraft = DemoContent.fileContent.text
            return
        }
        do {
            let result = try await remote.perform(
                .readFile(projectID: project.id, path: file.path, maxBytes: 2_097_152))
            let document = try T3WorkspaceAdapter.decodeFileContent(result)
            guard currentProjectContextKey == context,
                hostStateGeneration == stateGeneration,
                selectedFilePath == file.path
            else { return }
            fileDocument = document
            fileDraft = localDraft?.text ?? document.text
            if let localDraft,
                localDraft.document.contentHash != document.contentHash
            {
                alert = AppAlert(
                    title: String(localized: "File changed on host"),
                    message: String(
                        localized:
                            "Your unsaved draft was kept, but the host has a newer version. Discard the draft to load that version before editing again; this draft will not overwrite it."
                    )
                )
            }
        } catch {
            guard currentProjectContextKey == context,
                hostStateGeneration == stateGeneration,
                selectedFilePath == file.path
            else { return }
            await disconnectAfterRequiredHostReadFailure(error)
        }
    }

    func openFileLink(_ link: ChatFileLink) async {
        let file = RemoteFile(
            path: link.path,
            name: URL(fileURLWithPath: link.path).lastPathComponent,
            kind: .file
        )
        await openFile(file)
    }

    func closeFilePreview() {
        selectedFilePath = nil
        fileDocument = nil
        fileDraft = ""
        if let context = currentProjectContextKey {
            selectedFilePaths.removeValue(forKey: context)
        }
    }

    @discardableResult
    func saveFile() async -> Bool {
        guard let project = selectedProject, let context = currentProjectContextKey,
            let document = fileDocument
        else { return false }
        let stateGeneration = hostStateGeneration
        guard hasUnsavedFileChanges else { return true }
        guard !isDemoMode else {
            transientMessage = String(localized: "Quick Edit is read-only in demo mode.")
            return false
        }
        guard ensureWritableWorkspace() else { return false }
        guard fileDraft.utf8.count <= 2_097_152 else {
            alert = AppAlert(
                title: String(localized: "File too large"),
                message: String(localized: "Quick Edit is limited to 2 MiB.")
            )
            return false
        }
        let text = fileDraft
        let originalDraft = retainedFileDraft(project: context, path: document.path)
        let expectedHash = originalDraft?.document.contentHash ?? document.contentHash
        do {
            _ = try await remote.perform(
                .writeFile(
                    projectID: project.id,
                    path: document.path,
                    text: text,
                    expectedHash: expectedHash
                ))
        } catch {
            guard hostStateGeneration == stateGeneration,
                currentProjectContextKey == context,
                selectedFilePath == document.path
            else { return false }
            retainFileDraft(
                FileDraftSnapshot(
                    document: originalDraft?.document ?? document,
                    text: text
                ),
                project: context,
                path: document.path
            )
            presentRemote(error, title: String(localized: "File changed or could not be saved"))
            return false
        }
        guard hostStateGeneration == stateGeneration,
            currentProjectContextKey == context,
            selectedFilePath == document.path
        else { return true }
        removeFileDraft(project: context, path: document.path)
        do {
            let refreshed = try T3WorkspaceAdapter.decodeFileContent(
                try await remote.perform(.readFile(projectID: project.id, path: document.path, maxBytes: 2_097_152))
            )
            guard hostStateGeneration == stateGeneration,
                currentProjectContextKey == context,
                selectedFilePath == document.path
            else { return true }
            fileDocument = refreshed
            fileDraft = refreshed.text
            transientMessage = String(localized: "Saved")
        } catch {
            guard hostStateGeneration == stateGeneration,
                currentProjectContextKey == context,
                selectedFilePath == document.path
            else { return true }
            await disconnectAfterRequiredHostReadFailure(
                error,
                preserveCurrentFileDraft: false
            )
        }
        return true
    }

    func discardFileChanges() {
        guard let context = currentProjectContextKey, let document = fileDocument else { return }
        removeFileDraft(project: context, path: document.path)
        fileDraft = document.text
    }

    func openTerminal() async {
        guard let project = selectedProject, let context = currentProjectContextKey else { return }
        if isDemoMode {
            if !terminalSessions.contains(where: { $0.id == DemoContent.terminal.id }) {
                terminalSessions.append(DemoContent.terminal)
            }
            terminalBuffers[DemoContent.terminal.id] = DemoContent.terminalText
            terminalEmulatorBuffers[DemoContent.terminal.id] = TerminalEmulatorBuffer(
                text: DemoContent.terminalText
            )
            publishTerminalOutputChange()
            selectedTerminalID = DemoContent.terminal.id
            selectedTerminalIDs[context] = DemoContent.terminal.id
            return
        }
        guard ensureWritableWorkspace() else { return }
        do {
            let result = try await remote.perform(
                .openTerminal(
                    projectID: project.id,
                    taskID: selectedTaskID,
                    workingDirectory: project.rootPath
                ))
            let terminal = try T3WorkspaceAdapter.decodeTerminal(result)
            guard currentProjectContextKey == context else { return }
            upsert(terminal)
            selectedTerminalID = terminal.id
            selectedTerminalIDs[context] = terminal.id
        } catch {
            guard currentProjectContextKey == context else { return }
            presentRemote(error, title: String(localized: "Could not open terminal"))
        }
    }

    @discardableResult
    func sendTerminalInput(_ text: String) async -> Bool {
        guard let terminal = selectedTerminal, terminal.isRunning else {
            alert = AppAlert(
                title: String(localized: "No active terminal"),
                message: String(localized: "Open or select a running terminal before sending input.")
            )
            return false
        }
        guard !isDemoMode else {
            transientMessage = String(localized: "The demo terminal is read-only.")
            return false
        }
        guard ensureWritableWorkspace() else { return false }
        do {
            _ = try await remote.perform(.terminalInput(sessionID: terminal.id, text: text))
            return true
        } catch {
            presentRemote(error, title: String(localized: "Terminal input failed"))
            return false
        }
    }

    func enqueueTerminalInput(_ text: String) {
        guard !text.isEmpty else { return }
        guard let terminal = selectedTerminal, terminal.isRunning else {
            alert = AppAlert(
                title: String(localized: "No active terminal"),
                message: String(localized: "Open or select a running terminal before sending input.")
            )
            return
        }
        guard !isDemoMode else {
            transientMessage = String(localized: "The demo terminal is read-only.")
            return
        }
        guard ensureWritableWorkspace() else { return }

        queuedTerminalInput[terminal.id, default: ""].append(text)
        guard terminalInputTasks[terminal.id] == nil else { return }
        let terminalID = terminal.id
        terminalInputTasks[terminalID] = Task { @MainActor [weak self] in
            await self?.drainTerminalInput(for: terminalID)
        }
    }

    private func drainTerminalInput(for terminalID: String) async {
        defer {
            queuedTerminalInput.removeValue(forKey: terminalID)
            terminalInputTasks.removeValue(forKey: terminalID)
        }

        while let text = queuedTerminalInput.removeValue(forKey: terminalID), !text.isEmpty {
            guard canUseWorkspace,
                terminalSessions.contains(where: { $0.id == terminalID && $0.isRunning })
            else { return }
            do {
                _ = try await remote.perform(.terminalInput(sessionID: terminalID, text: text))
            } catch {
                presentRemote(error, title: String(localized: "Terminal input failed"))
                return
            }
        }
    }

    func resizeTerminal(sessionID: String, rows: Int, columns: Int) async {
        guard !isDemoMode, ensureWritableWorkspace(),
            terminalSessions.contains(where: { $0.id == sessionID && $0.isRunning })
        else { return }
        _ = try? await remote.perform(.resizeTerminal(sessionID: sessionID, rows: rows, columns: columns))
    }

    @discardableResult
    func closeTerminal(_ terminal: TerminalSession) async -> Bool {
        guard let context = currentProjectContextKey else { return false }
        guard terminalSessions.contains(where: { $0.id == terminal.id }) else {
            alert = AppAlert(
                title: String(localized: "Terminal unavailable"),
                message: String(localized: "This terminal is no longer part of the selected project.")
            )
            return false
        }
        if let inputTask = terminalInputTasks[terminal.id] {
            await inputTask.value
        }
        if !isDemoMode {
            guard ensureWritableWorkspace() else { return false }
            do {
                _ = try await remote.perform(.closeTerminal(sessionID: terminal.id))
            } catch {
                presentRemote(error, title: String(localized: "Could not close terminal"))
                return false
            }
        }
        var projectSessions = terminalSessionsByProject[context] ?? terminalSessions
        projectSessions.removeAll { $0.id == terminal.id }
        terminalSessionsByProject[context] = projectSessions
        terminalBuffers.removeValue(forKey: terminal.id)
        terminalEmulatorBuffers.removeValue(forKey: terminal.id)
        terminalRenderers.removeValue(forKey: terminal.id)
        if let pending = pendingTerminalChunks.removeValue(forKey: terminal.id) {
            pendingTerminalChunkByteCount -= pending.utf8.count
        }
        publishTerminalOutputChange()
        let nextTerminalID = projectSessions.first?.id
        selectedTerminalIDs[context] = nextTerminalID
        if currentProjectContextKey == context {
            terminalSessions = projectSessions
            selectedTerminalID = nextTerminalID
        }
        return true
    }

    func refreshTasks() async {
        guard let projectID = selectedProjectID else { return }
        await loadTasks(projectID: projectID, selectFirstTask: false)
    }

    func refreshTasks(projectID: String) async {
        guard projects.contains(where: { $0.id == projectID }) else { return }
        await loadTasks(projectID: projectID, selectFirstTask: false)
    }

    func loadSidebarTasksIfNeeded(projectID: String) async {
        guard projects.contains(where: { $0.id == projectID }) else { return }
        let state = taskState(for: projectID)
        guard state != .loaded, !state.isLoading else { return }
        await loadTasks(projectID: projectID, selectFirstTask: false)
    }

    func refreshSelectedTaskDetails() async {
        guard let selectedTaskID else {
            selectedTaskDetailsState = .idle
            return
        }
        await loadTaskDetails(selectedTaskID)
    }

    @discardableResult
    func loadTurnDiff(taskID: String, checkpointTurnCount: Int) async -> Bool {
        guard usesT3Backend,
            checkpointTurnCount > 0,
            selectedTaskID == taskID,
            let projectContext = currentProjectContextKey
        else { return false }
        let stateGeneration = hostStateGeneration
        let loadID = UUID()
        taskDiffLoadID = loadID
        isLoadingTaskDiff = true
        defer {
            if taskDiffLoadID == loadID {
                taskDiffLoadID = nil
                isLoadingTaskDiff = false
            }
        }
        do {
            let response = try await remote.perform(
                .loadTurnDiff(
                    taskID: taskID,
                    checkpointTurnCount: checkpointTurnCount
                ))
            let loadedDiffs = await Self.decodeDiffs(response)
            guard currentProjectContextKey == projectContext,
                hostStateGeneration == stateGeneration,
                selectedTaskID == taskID
            else { return false }
            diffs = loadedDiffs
            return true
        } catch {
            guard currentProjectContextKey == projectContext,
                hostStateGeneration == stateGeneration,
                selectedTaskID == taskID
            else { return false }
            presentRemote(error, title: String(localized: "Could not load changes"))
            return false
        }
    }

    /// Loads a child thread's history without replacing the parent thread as
    /// the active composer and workspace context.
    func loadSubagentOutput(taskID: String) async throws {
        guard let task = tasks.first(where: { $0.id == taskID }),
            let parentTaskID = task.parentTaskID,
            parentTaskID == selectedTaskID
        else { return }
        guard !isDemoMode else { return }

        let projectContext = currentProjectContextKey
        let stateGeneration = hostStateGeneration
        let generation = UUID()
        subagentOutputLoadGenerations[taskID] = generation
        defer {
            if subagentOutputLoadGenerations[taskID] == generation {
                subagentOutputLoadGenerations.removeValue(forKey: taskID)
            }
        }
        let items: [TimelineItem]
        do {
            let response = try await remote.perform(.listTimeline(taskID: taskID))
            items = try await Task.detached(priority: .userInitiated) {
                try T3WorkspaceAdapter.decodeTimeline(response)
            }.value
            guard items.allSatisfy({ $0.taskID == taskID }) else {
                throw T3SessionError.protocolFailure(
                    String(localized: "Subagent output was attributed to the wrong task.")
                )
            }
        } catch {
            guard hostStateGeneration == stateGeneration,
                subagentOutputLoadGenerations[taskID] == generation,
                currentProjectContextKey == projectContext,
                selectedTaskID == parentTaskID
            else { return }
            await disconnectAfterRequiredHostReadFailure(error)
            throw error
        }
        guard subagentOutputLoadGenerations[taskID] == generation,
            hostStateGeneration == stateGeneration,
            currentProjectContextKey == projectContext,
            selectedTaskID == parentTaskID,
            tasks.contains(where: { $0.id == taskID && $0.parentTaskID == parentTaskID })
        else { return }

        replaceTimeline(items, for: taskID, pinAsSubagentOutput: true)
    }

    private func startStreams() {
        let remote = self.remote
        if let registry = remote as? any EnvironmentSessionRegistryServicing {
            eventTask = Task { [weak self] in
                let stream = await registry.environmentEventStream()
                for await event in stream {
                    guard let self else { return }
                    guard self.selectedProfileID == event.identity.profileID,
                        await registry.isCurrentEnvironmentStream(event.identity),
                        self.selectedProfileID == event.identity.profileID
                    else { continue }
                    await self.receiveRemotePacket(event.packet)
                }
            }
            connectionTask = Task { [weak self] in
                let stream = await registry.environmentConnectionStream()
                for await connection in stream {
                    guard let self else { return }
                    guard self.selectedProfileID == connection.identity.profileID,
                        await registry.isCurrentEnvironmentStream(connection.identity),
                        self.selectedProfileID == connection.identity.profileID
                    else { continue }
                    await self.receiveConnectionPhase(connection.phase)
                }
            }
            if !usesDemoContent {
                environmentCatalogTask = Task { [weak self] in
                    let stream = await registry.catalogStream()
                    for await summaries in stream {
                        guard let self else { return }
                        let updatedWorkspaces = Dictionary(
                            uniqueKeysWithValues: summaries.map { ($0.profileID, $0) }
                        )
                        guard self.environmentWorkspaces != updatedWorkspaces else { continue }
                        self.environmentWorkspaces = updatedWorkspaces
                    }
                }
            }
        } else {
            eventTask = Task { [weak self] in
                let stream = await remote.eventStream()
                for await packet in stream {
                    guard let self else { return }
                    await self.receiveRemotePacket(packet)
                }
            }
            connectionTask = Task { [weak self] in
                let stream = await remote.connectionStream()
                for await phase in stream {
                    guard let self else { return }
                    await self.receiveConnectionPhase(phase)
                }
            }
        }
    }

    private func receiveConnectionPhase(_ phase: T3ConnectionPhase) async {
        // The authenticated hello and phase updates travel on separate
        // streams. A pre-hello `.connecting` value can therefore arrive just
        // after `connectionReady`; it must not regress an authenticated
        // transport or invalidate the fresh snapshot already in flight.
        if case .connecting = phase, connectionPhase.isOnline {
            return
        }
        connectionPhase = phase
        guard !isDemoMode, !phase.isOnline, let profileID = selectedProfileID else { return }
        guard workspaceReadyProfileID == profileID || workspaceSyncPhase != .empty else { return }
        stashCurrentWorkspaceDrafts()
        invalidateRemoteWorkspace(preservingSelection: true)
        await remote.restoreCheckpoint(sequence: nil, profileID: profileID)
    }

    private func receiveRemotePacket(_ packet: SequencedT3WorkspaceEvent) async {
        if case .connectionReady(let info) = packet.event {
            prepareAuthenticatedConnection(info)
            return
        }

        // Packets from a transport that is no longer the active workspace must
        // never repopulate state after a transition or recovery invalidated it.
        guard connectionPhase.isOnline, let profileID = selectedProfileID else { return }
        switch workspaceSyncPhase {
        case .live:
            guard workspaceReadyProfileID == profileID else { return }
            enqueueLiveRemotePacket(packet)
        case .synchronizing:
            guard synchronizingProfileID == profileID,
                synchronizingHostStateGeneration == hostStateGeneration,
                synchronizingConnectionIntentGeneration == connectionIntentGeneration
            else { return }
            bufferSynchronizationPacket(packet)
        case .empty, .error:
            return
        }
    }

    private func prepareAuthenticatedConnection(_ info: T3ConnectionInfo) {
        guard let profileID = selectedProfileID else { return }
        // A connection-ready packet is emitted only after the authenticated
        // hello. It is therefore authoritative even if the separate phase
        // stream has not yet reached the MainActor.
        connectionPhase = .connected
        let stateGeneration = hostStateGeneration
        let intentGeneration = connectionIntentGeneration
        apply(.connectionReady(info))
        prepareSynchronization(
            profileID: profileID,
            stateGeneration: stateGeneration,
            intentGeneration: intentGeneration
        )
        let requiresRecoverySnapshot = profilesRequiringFreshSnapshot.contains(profileID)
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Persist capability and last-connected metadata without holding up event intake.
            try? await self.profileStore.saveProfiles(self.profiles)
            guard self.selectedProfileID == profileID,
                self.hostStateGeneration == stateGeneration,
                self.connectionIntentGeneration == intentGeneration,
                self.synchronizingProfileID == profileID,
                self.synchronizingHostStateGeneration == stateGeneration,
                self.synchronizingConnectionIntentGeneration == intentGeneration
            else { return }
            await self.beginSynchronization(
                requiresFreshSnapshot: requiresRecoverySnapshot,
                profileID: profileID,
                stateGeneration: stateGeneration,
                intentGeneration: intentGeneration
            )
        }
    }

    private func enqueueLiveRemotePacket(_ packet: SequencedT3WorkspaceEvent) {
        appendCoalescingTimelinePacket(packet, to: &pendingLiveRemotePackets)
        scheduleLiveRemotePacketDrainIfNeeded()
    }

    private func scheduleLiveRemotePacketDrainIfNeeded() {
        guard liveRemotePacketDrainTask == nil else { return }
        let generation = UUID()
        liveRemotePacketDrainGeneration = generation
        liveRemotePacketDrainTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(16))
            } catch {
                return
            }
            await self?.drainLiveRemotePackets(generation: generation)
        }
    }

    private func drainLiveRemotePackets(generation: UUID) async {
        guard liveRemotePacketDrainGeneration == generation else { return }
        let packets = pendingLiveRemotePackets
        pendingLiveRemotePackets.removeAll(keepingCapacity: true)
        for packet in packets {
            guard connectionPhase.isOnline,
                let profileID = selectedProfileID,
                workspaceSyncPhase == .live,
                workspaceReadyProfileID == profileID
            else { break }
            await applyRemotePacket(packet, profileID: profileID)
        }
        guard liveRemotePacketDrainGeneration == generation else { return }
        liveRemotePacketDrainTask = nil
        liveRemotePacketDrainGeneration = nil
        if !pendingLiveRemotePackets.isEmpty { scheduleLiveRemotePacketDrainIfNeeded() }
    }

    private func bufferSynchronizationPacket(_ packet: SequencedT3WorkspaceEvent) {
        appendCoalescingTimelinePacket(packet, to: &bufferedSynchronizationPackets)
    }

    private func appendCoalescingTimelinePacket(
        _ packet: SequencedT3WorkspaceEvent,
        to packets: inout [SequencedT3WorkspaceEvent]
    ) {
        if case .timelineUpsert(let item) = packet.event,
            let existingIndex = packets.lastIndex(where: { existing in
                guard case .timelineUpsert(let existingItem) = existing.event else { return false }
                return existingItem.taskID == item.taskID && existingItem.id == item.id
            })
        {
            packets.remove(at: existingIndex)
        }
        packets.append(packet)
    }

    private func applyRemotePacket(
        _ packet: SequencedT3WorkspaceEvent,
        profileID: UUID
    ) async {
        if case .snapshotRequired = packet.event {
            if let sequence = packet.sequence,
                (profileCheckpointSequences[profileID] ?? -1) >= sequence
            {
                return
            }
            await recoverFromRemoteInvalidation(profileID: profileID)
            return
        }
        guard let sequence = packet.sequence else {
            if case .unknown = packet.event { return }
            if case .malformed = packet.event {
                await recoverFromRemoteInvalidation(profileID: profileID)
                return
            }
            apply(packet.event)
            return
        }
        if sequence <= (profileCheckpointSequences[profileID] ?? -1) {
            return
        }
        if case .unknown = packet.event {
            profileCheckpointSequences[profileID] = sequence
            scheduleAcknowledgement(sequence: sequence, profileID: profileID)
            if let replayTargetSequence, sequence >= replayTargetSequence {
                self.replayTargetSequence = nil
                markWorkspaceLive()
            }
            return
        }
        if case .malformed = packet.event {
            await recoverFromRemoteInvalidation(profileID: profileID)
            return
        }
        if case .error = workspaceSyncPhase { return }
        apply(packet.event)
        profileCheckpointSequences[profileID] = sequence
        scheduleAcknowledgement(sequence: sequence, profileID: profileID)
        if let replayTargetSequence, sequence >= replayTargetSequence {
            self.replayTargetSequence = nil
            markWorkspaceLive()
        }
    }

    private func recoverFromRemoteInvalidation(profileID: UUID) async {
        guard selectedProfileID == profileID else { return }
        stashCurrentWorkspaceDrafts()
        invalidateRemoteWorkspace(preservingSelection: true)
        let stateGeneration = hostStateGeneration
        let intentGeneration = connectionIntentGeneration
        await requireFreshSnapshot(for: profileID)
        guard selectedProfileID == profileID,
            hostStateGeneration == stateGeneration,
            connectionIntentGeneration == intentGeneration
        else { return }
        await synchronizeSelectedProfileIfNeeded(
            expectedProfileID: profileID,
            expectedStateGeneration: stateGeneration,
            expectedIntentGeneration: intentGeneration
        )
    }

    /// ACKs are cumulative, so a short debounce replaces a write per event
    /// with one write for the highest fully-applied sequence. Context tokens
    /// prevent an ACK queued for an old socket from leaking into a new host
    /// generation.
    private func scheduleAcknowledgement(sequence: Int, profileID: UUID) {
        let next = PendingAcknowledgement(
            profileID: profileID,
            stateGeneration: hostStateGeneration,
            intentGeneration: connectionIntentGeneration,
            sequence: sequence
        )
        if var pending = pendingAcknowledgement,
            pending.profileID == next.profileID,
            pending.stateGeneration == next.stateGeneration,
            pending.intentGeneration == next.intentGeneration
        {
            pending.sequence = max(pending.sequence, sequence)
            pendingAcknowledgement = pending
        } else {
            cancelPendingAcknowledgement()
            pendingAcknowledgement = next
        }
        guard acknowledgementFlushTask == nil else { return }
        let generation = UUID()
        acknowledgementFlushGeneration = generation
        acknowledgementFlushTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(24))
            } catch {
                return
            }
            await self?.flushPendingAcknowledgement(generation: generation)
        }
    }

    private func flushPendingAcknowledgement(generation: UUID) async {
        guard acknowledgementFlushGeneration == generation,
            let pending = pendingAcknowledgement
        else { return }
        pendingAcknowledgement = nil
        guard selectedProfileID == pending.profileID,
            hostStateGeneration == pending.stateGeneration,
            connectionIntentGeneration == pending.intentGeneration,
            connectionPhase.isOnline,
            (profileCheckpointSequences[pending.profileID] ?? -1) >= pending.sequence
        else {
            acknowledgementFlushTask = nil
            acknowledgementFlushGeneration = nil
            return
        }

        await remote.acknowledge(sequence: pending.sequence)
        guard acknowledgementFlushGeneration == generation else { return }
        acknowledgementFlushTask = nil
        acknowledgementFlushGeneration = nil
        if pendingAcknowledgement != nil {
            scheduleAcknowledgement(
                sequence: pendingAcknowledgement?.sequence ?? pending.sequence,
                profileID: pendingAcknowledgement?.profileID ?? pending.profileID
            )
        }
    }

    private func cancelPendingAcknowledgement() {
        acknowledgementFlushTask?.cancel()
        acknowledgementFlushTask = nil
        acknowledgementFlushGeneration = nil
        pendingAcknowledgement = nil
    }

    private func prepareSynchronization(
        profileID: UUID,
        stateGeneration: UUID,
        intentGeneration: UUID
    ) {
        liveRemotePacketDrainTask = nil
        liveRemotePacketDrainGeneration = nil
        pendingLiveRemotePackets.removeAll(keepingCapacity: true)
        bufferedSynchronizationPackets.removeAll(keepingCapacity: true)
        synchronizingProfileID = profileID
        synchronizingHostStateGeneration = stateGeneration
        synchronizingConnectionIntentGeneration = intentGeneration
        workspaceReadyProfileID = nil
        workspaceSyncPhase = .synchronizing
    }

    private func beginSynchronization(
        requiresFreshSnapshot: Bool,
        profileID: UUID,
        stateGeneration: UUID,
        intentGeneration: UUID
    ) async {
        guard selectedProfileID == profileID,
            hostStateGeneration == stateGeneration,
            connectionIntentGeneration == intentGeneration,
            synchronizingProfileID == profileID,
            synchronizingHostStateGeneration == stateGeneration,
            synchronizingConnectionIntentGeneration == intentGeneration
        else { return }
        _ = requiresFreshSnapshot
        cancelPendingAcknowledgement()
        profileCheckpointSequences.removeValue(forKey: profileID)
        await remote.restoreCheckpoint(sequence: nil, profileID: profileID)
        guard selectedProfileID == profileID,
            hostStateGeneration == stateGeneration,
            connectionIntentGeneration == intentGeneration
        else { return }
        replayTargetSequence = nil
        await runPreparedSynchronization(
            profileID: profileID,
            stateGeneration: stateGeneration,
            intentGeneration: intentGeneration
        )
    }

    private func markWorkspaceLive() {
        guard let profileID = selectedProfileID else { return }
        workspaceReadyProfileID = profileID
        workspaceSyncPhase = .live
    }

    private func loadSelectedProfile() async {
        clearRemoteState()
        guard let profile = selectedProfile else { return }
        if profile.isDemo, usesDemoContent {
            #if DEBUG
                if ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_MULTI_ENVIRONMENTS"] == "1" {
                    loadMultiEnvironmentDemoProfile(profileID: profile.id)
                    return
                }
            #endif
            loadDemo()
            restoreProjectWorkspaceState()
            restoreComposerDraft()
            return
        }
        // Establish every workspace from the authenticated T3 snapshot.
        profileCheckpointSequences.removeValue(forKey: profile.id)
        await remote.restoreCheckpoint(sequence: nil, profileID: profile.id)
        await connectSelectedProfile()
    }

    private func configureEnvironmentSessions() async {
        guard let registry = remote as? any EnvironmentSessionRegistryServicing else { return }
        var credentials: [UUID: PairingCredential] = [:]
        for profile in profiles where !profile.isDemo {
            if let credential = try? await profileStore.credential(for: profile.id) {
                credentials[profile.id] = credential
            }
        }
        await registry.configure(profiles: profiles, credentials: credentials)
    }

    private func connectSelectedProfile() async {
        guard let profile = selectedProfile, !profile.isDemo else { return }
        let profileID = profile.id
        let intentGeneration = UUID()
        connectionIntentGeneration = intentGeneration
        workspaceSyncPhase = .empty
        if !connectionPhase.isOnline {
            connectionPhase = .connecting
        }
        let credential: PairingCredential
        do {
            guard let storedCredential = try await profileStore.credential(for: profile.id) else {
                guard selectedProfileID == profileID,
                    connectionIntentGeneration == intentGeneration
                else { return }
                await disconnectAfterRequiredHostReadFailure(T3SessionError.notPaired)
                return
            }
            credential = storedCredential
        } catch {
            guard selectedProfileID == profileID,
                connectionIntentGeneration == intentGeneration
            else { return }
            await disconnectAfterRequiredHostReadFailure(error)
            return
        }

        do {
            guard selectedProfileID == profileID,
                connectionIntentGeneration == intentGeneration
            else { return }
            cancelPendingAcknowledgement()
            profileCheckpointSequences.removeValue(forKey: profile.id)
            await remote.restoreCheckpoint(sequence: nil, profileID: profile.id)
            guard selectedProfileID == profileID,
                connectionIntentGeneration == intentGeneration
            else { return }
            try await remote.connect(to: profile, credential: credential)
            guard selectedProfileID == profileID,
                connectionIntentGeneration == intentGeneration
            else {
                await remote.disconnect(ifConnectedTo: profileID)
                return
            }
        } catch {
            guard selectedProfileID == profileID,
                connectionIntentGeneration == intentGeneration
            else { return }
            let recovery = T3ConnectionRecoveryAction.forError(error)
            connectionPhase =
                recovery == .pair
                ? .blocked(message: error.localizedDescription, recovery: recovery)
                : .failed(message: error.localizedDescription, recovery: recovery)
        }
    }

    private func synchronizeSelectedProfileIfNeeded(
        expectedProfileID: UUID? = nil,
        expectedStateGeneration: UUID? = nil,
        expectedIntentGeneration: UUID? = nil
    ) async {
        guard let profile = selectedProfile, !profile.isDemo else { return }
        let profileID = profile.id
        let stateGeneration = expectedStateGeneration ?? hostStateGeneration
        let intentGeneration = expectedIntentGeneration ?? connectionIntentGeneration
        guard expectedProfileID == nil || expectedProfileID == profileID,
            hostStateGeneration == stateGeneration,
            connectionIntentGeneration == intentGeneration
        else { return }
        guard
            synchronizingProfileID != profileID
                || synchronizingHostStateGeneration != stateGeneration
                || synchronizingConnectionIntentGeneration != intentGeneration
        else { return }

        prepareSynchronization(
            profileID: profileID,
            stateGeneration: stateGeneration,
            intentGeneration: intentGeneration
        )
        await runPreparedSynchronization(
            profileID: profileID,
            stateGeneration: stateGeneration,
            intentGeneration: intentGeneration
        )
    }

    private func runPreparedSynchronization(
        profileID: UUID,
        stateGeneration: UUID,
        intentGeneration: UUID
    ) async {
        defer {
            if synchronizingProfileID == profileID,
                synchronizingHostStateGeneration == stateGeneration,
                synchronizingConnectionIntentGeneration == intentGeneration
            {
                synchronizingProfileID = nil
                synchronizingHostStateGeneration = nil
                synchronizingConnectionIntentGeneration = nil
            }
        }

        guard let profile = selectedProfile, profile.id == profileID, !profile.isDemo else { return }
        guard selectedProfileID == profileID,
            hostStateGeneration == stateGeneration,
            connectionIntentGeneration == intentGeneration,
            synchronizingProfileID == profileID,
            synchronizingHostStateGeneration == stateGeneration,
            synchronizingConnectionIntentGeneration == intentGeneration
        else { return }

        while connectionPhase.isOnline {
            let loaded = await refreshSnapshot(
                profile: profile,
                expectedStateGeneration: stateGeneration,
                expectedIntentGeneration: intentGeneration
            )
            guard selectedProfileID == profileID,
                hostStateGeneration == stateGeneration,
                connectionIntentGeneration == intentGeneration,
                synchronizingProfileID == profileID,
                synchronizingHostStateGeneration == stateGeneration,
                synchronizingConnectionIntentGeneration == intentGeneration
            else { return }
            guard loaded else { return }

            guard await applyBufferedSynchronizationPackets(profileID: profileID) else {
                cancelPendingAcknowledgement()
                profileCheckpointSequences.removeValue(forKey: profileID)
                await remote.restoreCheckpoint(sequence: nil, profileID: profileID)
                continue
            }
            guard connectionPhase.isOnline else {
                invalidateRemoteWorkspace(preservingSelection: true)
                return
            }
            markWorkspaceLive()
            return
        }
    }

    /// Applies only the suffix newer than the snapshot start watermark. A
    /// malformed or explicit invalidation means that snapshot cannot be the
    /// authority, so the caller immediately takes another fresh snapshot
    /// without ever exposing the intermediate state.
    private func applyBufferedSynchronizationPackets(profileID: UUID) async -> Bool {
        while !bufferedSynchronizationPackets.isEmpty {
            let packets = bufferedSynchronizationPackets
            bufferedSynchronizationPackets.removeAll(keepingCapacity: true)
            let checkpoint = profileCheckpointSequences[profileID] ?? -1
            if packets.contains(where: { packet in
                switch packet.event {
                case .malformed:
                    return true
                case .snapshotRequired:
                    return packet.sequence.map { $0 > checkpoint } ?? true
                default:
                    return false
                }
            }) {
                bufferedSynchronizationPackets.removeAll(keepingCapacity: true)
                return false
            }
            for packet in packets {
                await applyRemotePacket(packet, profileID: profileID)
            }
        }
        return true
    }

    @discardableResult
    private func refreshSnapshot(
        profile: HostProfile,
        expectedStateGeneration stateGeneration: UUID,
        expectedIntentGeneration intentGeneration: UUID
    ) async -> Bool {
        let profileID = profile.id
        guard selectedProfileID == profileID,
            hostStateGeneration == stateGeneration,
            connectionIntentGeneration == intentGeneration
        else { return false }
        do {
            let result = try await remote.perform(.snapshot)
            let snapshot = try await Task.detached(priority: .userInitiated) {
                try T3WorkspaceAdapter.decodeSnapshot(
                    result,
                    localProfileID: profile.id
                )
            }.value
            guard selectedProfileID == profileID,
                hostStateGeneration == stateGeneration,
                connectionIntentGeneration == intentGeneration
            else { return false }
            projects = snapshot.projects
            let pendingSelection = pendingEnvironmentThreadSelection.flatMap { pending in
                pending.profileID == profileID ? pending : nil
            }
            let preferredProjectID = pendingSelection?.projectID ?? selectedProjectID
            selectedProjectID =
                preferredProjectID.flatMap { selected in
                    projects.contains(where: { $0.id == selected }) ? selected : nil
                } ?? projects.first?.id
            let projectIDs = Set(projects.map(\.id))
            let snapshotTasks = snapshot.tasks.filter { projectIDs.contains($0.projectID) }
            tasks = snapshotTasks
            projectTaskStates = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, .loaded) })
            approvals = snapshot.approvals
            pendingUserInputRequests = snapshot.userInputRequests
            replaceProjectTerminals(profileID: profileID, terminals: snapshot.terminals)
            threadTokenUsage = [:]
            let preserveEmptyTaskSelection = shouldPreserveEmptyTaskSelection
            if let pendingSelection,
                let pendingThreadID = pendingSelection.threadID,
                tasks.contains(where: {
                    $0.id == pendingThreadID
                        && $0.projectID == pendingSelection.projectID
                })
            {
                selectedTaskID = pendingThreadID
                explicitlyUnselectedTaskContext = nil
            } else if pendingSelection != nil {
                selectedTaskID = nil
                explicitlyUnselectedTaskContext = currentProjectContextKey
            } else if !preserveEmptyTaskSelection {
                selectedTaskID =
                    selectedTaskID.flatMap { selected in
                        tasks.contains(where: {
                            $0.id == selected && $0.projectID == selectedProjectID
                        }) ? selected : nil
                    } ?? firstPrimaryTaskID
            }
            tasksState = selectedProjectID == nil ? .idle : .loaded
            restoreProjectWorkspaceState()
            restoreComposerDraft()
            var loadedTaskDetails = true
            var loadedProjectTools = true
            if let selectedProjectID {
                async let projectTools = loadProjectTools(
                    projectID: selectedProjectID,
                    expectedStateGeneration: stateGeneration
                )
                if let selectedTaskID {
                    loadedTaskDetails = await loadTaskDetails(selectedTaskID)
                }
                loadedProjectTools = await projectTools
            }
            guard loadedTaskDetails, loadedProjectTools,
                selectedProfileID == profileID,
                hostStateGeneration == stateGeneration,
                connectionIntentGeneration == intentGeneration
            else { return false }
            await remote.adoptSnapshot(sequence: snapshot.sequence)
            guard selectedProfileID == profileID,
                hostStateGeneration == stateGeneration,
                connectionIntentGeneration == intentGeneration
            else { return false }
            if pendingEnvironmentThreadSelection?.profileID == profileID {
                pendingEnvironmentThreadSelection = nil
            }
            profileCheckpointSequences[profileID] = snapshot.sequence
            profilesRequiringFreshSnapshot.remove(profileID)
            return true
        } catch {
            guard selectedProfileID == profileID,
                hostStateGeneration == stateGeneration,
                connectionIntentGeneration == intentGeneration
            else { return false }
            await disconnectAfterRequiredHostReadFailure(error)
            return false
        }
    }

    @discardableResult
    private func loadProjects(preferredProjectID: String? = nil) async -> Bool {
        guard let profile = selectedProfile else { return false }
        let profileID = profile.id
        let stateGeneration = hostStateGeneration
        do {
            let decoded = try T3WorkspaceAdapter.decodeProjects(
                try await remote.perform(.listProjects),
                localProfileID: profile.id
            )
            guard selectedProfileID == profileID,
                hostStateGeneration == stateGeneration
            else { return false }
            projects = decoded
            let projectIDs = Set(projects.map(\.id))
            tasks.removeAll { !projectIDs.contains($0.projectID) }
            projectTaskStates = projectTaskStates.filter { projectIDs.contains($0.key) }
            let preferredProjectID = preferredProjectID ?? selectedProjectID
            selectedProjectID =
                preferredProjectID.flatMap { preferred in
                    projects.contains(where: { $0.id == preferred }) ? preferred : nil
                } ?? projects.first?.id
            let preserveEmptyTaskSelection = shouldPreserveEmptyTaskSelection
            restoreProjectWorkspaceState()
            restoreComposerDraft()
            var loadedTasks = true
            var loadedProjectTools = true
            if let selectedProjectID {
                loadedTasks = await loadTasks(
                    projectID: selectedProjectID,
                    selectFirstTask: !preserveEmptyTaskSelection
                )
                if loadedTasks {
                    loadedProjectTools = await loadProjectTools(
                        projectID: selectedProjectID,
                        expectedStateGeneration: stateGeneration
                    )
                }
            }
            persistWorkspaceSelection()
            return loadedTasks && loadedProjectTools
        } catch {
            guard selectedProfileID == profileID,
                hostStateGeneration == stateGeneration
            else { return false }
            await disconnectAfterRequiredHostReadFailure(error)
            return false
        }
    }

    @discardableResult
    private func loadTasks(projectID: String, selectFirstTask: Bool = true) async -> Bool {
        guard let profileID = selectedProfileID,
            projects.contains(where: { $0.id == projectID })
        else { return false }
        let generation = UUID()
        let stateGeneration = hostStateGeneration
        let mutationVersion = taskMutationVersions[projectID, default: 0]
        let tasksAtRequestStart = Dictionary(
            uniqueKeysWithValues:
                tasks
                .filter { $0.projectID == projectID }
                .map { ($0.id, $0) }
        )
        taskLoadGenerations[projectID] = generation
        projectTaskStates[projectID] = .loading
        if projectID == selectedProjectID {
            tasksState = .loading
        }
        do {
            let response = try await remote.perform(.listTasks(projectID: projectID))
            let decoded = try await Task.detached(priority: .userInitiated) {
                try T3WorkspaceAdapter.decodeTasks(response)
                    .filter { $0.projectID == projectID }
            }.value
            guard selectedProfileID == profileID,
                hostStateGeneration == stateGeneration,
                projects.contains(where: { $0.id == projectID }),
                taskLoadGenerations[projectID] == generation
            else { return false }
            var replacement = decoded
            if taskMutationVersions[projectID, default: 0] != mutationVersion {
                // Preserve only task-specific changes that actually arrived
                // while this request was in flight. An unrelated event must
                // not keep a task that the authoritative fresh list removed.
                for current in tasks
                where current.projectID == projectID
                    && tasksAtRequestStart[current.id] != current
                {
                    if let index = replacement.firstIndex(where: { $0.id == current.id }) {
                        if current.updatedAt > replacement[index].updatedAt {
                            replacement[index] = current
                        }
                    } else {
                        replacement.append(current)
                    }
                }
            }
            tasks.removeAll { $0.projectID == projectID }
            tasks.append(contentsOf: replacement)
            taskLoadGenerations.removeValue(forKey: projectID)
            projectTaskStates[projectID] = .loaded
            if projectID == selectedProjectID {
                if !tasks.contains(where: {
                    $0.id == selectedTaskID && $0.projectID == projectID
                }) {
                    if !shouldPreserveEmptyTaskSelection {
                        selectedTaskID = selectFirstTask ? firstPrimaryTaskID : nil
                        explicitlyUnselectedTaskContext =
                            selectedTaskID == nil
                            ? currentProjectContextKey
                            : nil
                    }
                    restoreComposerDraft()
                }
                tasksState = .loaded
                if let selectedTaskID {
                    guard await loadTaskDetails(selectedTaskID),
                        connectionPhase.isOnline,
                        selectedProfileID == profileID,
                        hostStateGeneration == stateGeneration,
                        projects.contains(where: { $0.id == projectID })
                    else { return false }
                }
                persistWorkspaceSelection()
            }
            return true
        } catch {
            guard selectedProfileID == profileID,
                hostStateGeneration == stateGeneration,
                projects.contains(where: { $0.id == projectID }),
                taskLoadGenerations[projectID] == generation
            else { return false }
            taskLoadGenerations.removeValue(forKey: projectID)
            await disconnectAfterRequiredHostReadFailure(error)
            return false
        }
    }

    @discardableResult
    private func loadProjectTools(
        projectID: String,
        expectedStateGeneration: UUID? = nil
    ) async -> Bool {
        guard let context = currentProjectContextKey, context.projectID == projectID else { return false }
        let stateGeneration = expectedStateGeneration ?? hostStateGeneration
        guard canBeginHostRead(expectedStateGeneration: stateGeneration) else { return false }
        async let gitLoaded = loadProjectGitContext(
            projectID: projectID,
            expectedStateGeneration: stateGeneration
        )
        async let harnessesLoaded = loadCodingHarnesses(
            expectedStateGeneration: stateGeneration
        )
        async let modelsLoaded = loadModelOptions(
            projectID: projectID,
            expectedStateGeneration: stateGeneration
        )
        async let filesLoaded = loadFiles(
            presentFailure: false,
            expectedStateGeneration: stateGeneration
        )
        let results = await (gitLoaded, harnessesLoaded, modelsLoaded, filesLoaded)
        guard results.0, results.1, results.2, results.3,
            currentProjectContextKey == context,
            hostStateGeneration == stateGeneration
        else { return false }
        if selectedProfile?.capabilities.supportsFiles == true, let selectedFilePath {
            let selectedFile =
                fileEntries.first(where: {
                    $0.path == selectedFilePath && $0.kind != .directory
                })
                ?? RemoteFile(
                    path: selectedFilePath,
                    name: URL(fileURLWithPath: selectedFilePath).lastPathComponent,
                    kind: .file
                )
            await openFile(selectedFile)
            guard currentProjectContextKey == context,
                hostStateGeneration == stateGeneration,
                fileDocument != nil
            else { return false }
        }
        return true
    }

    @discardableResult
    private func loadProjectGitContext(
        projectID: String,
        resetNewThreadLocation: Bool = false,
        expectedStateGeneration: UUID? = nil
    ) async -> Bool {
        guard let context = currentProjectContextKey, context.projectID == projectID else { return false }
        let stateGeneration = expectedStateGeneration ?? hostStateGeneration
        guard canBeginHostRead(expectedStateGeneration: stateGeneration) else { return false }
        if isDemoMode {
            projectGitContext = ProjectGitContext(
                projectID: projectID,
                currentBranch: DemoContent.gitContext.currentBranch,
                branches: DemoContent.gitContext.branches,
                supportsWorktrees: DemoContent.gitContext.supportsWorktrees
            )
            reconcileNewThreadLocation(resetToDefault: resetNewThreadLocation)
            return true
        }
        do {
            let decoded = try T3WorkspaceAdapter.decodeProjectGitContext(
                try await remote.perform(.listGitBranches(projectID: projectID)),
                projectID: projectID
            )
            guard currentProjectContextKey == context,
                hostStateGeneration == stateGeneration
            else { return false }
            projectGitContext = decoded
            reconcileNewThreadLocation(resetToDefault: resetNewThreadLocation)
            return true
        } catch {
            guard currentProjectContextKey == context,
                hostStateGeneration == stateGeneration
            else { return false }
            await disconnectAfterRequiredHostReadFailure(error)
            return false
        }
    }

    private func reconcileNewThreadLocation(resetToDefault: Bool = false) {
        let fallback = defaultNewThreadLocation
        if resetToDefault {
            newThreadLocation = fallback
            return
        }

        switch newThreadLocation {
        case .projectDirectory:
            if projectGitContext?.currentBranch != nil {
                newThreadLocation = fallback
            }
        case .currentBranch(let branch):
            if projectGitContext?.currentBranch != branch {
                newThreadLocation = fallback
            }
        case .newWorktree(let baseBranch):
            if projectGitContext?.supportsWorktrees != true
                || projectGitContext?.branches.contains(baseBranch) != true
            {
                newThreadLocation = fallback
            }
        }
    }

    private func resetNewThreadLocation() {
        newThreadLocation = defaultNewThreadLocation
    }

    private var defaultNewThreadLocation: NewThreadLocation {
        guard projectGitContext?.projectID == selectedProjectID,
            let currentBranch = projectGitContext?.currentBranch
        else {
            return .projectDirectory
        }
        return .currentBranch(currentBranch)
    }

    @discardableResult
    private func loadModelOptions(
        projectID: String,
        expectedStateGeneration: UUID? = nil
    ) async -> Bool {
        guard let context = currentProjectContextKey, context.projectID == projectID else { return false }
        let stateGeneration = expectedStateGeneration ?? hostStateGeneration
        guard canBeginHostRead(expectedStateGeneration: stateGeneration) else { return false }
        if isDemoMode {
            modelOptions = DemoContent.modelOptions
            reconcileComposerModelSelection()
            return true
        }
        do {
            let decoded = try T3WorkspaceAdapter.decodeModelOptions(
                try await remote.perform(.listModels(projectID: projectID))
            )
            guard currentProjectContextKey == context,
                hostStateGeneration == stateGeneration
            else { return false }
            modelOptions = decoded
            reconcileComposerModelSelection()
            return true
        } catch {
            guard currentProjectContextKey == context,
                hostStateGeneration == stateGeneration
            else { return false }
            await disconnectAfterRequiredHostReadFailure(error)
            return false
        }
    }

    @discardableResult
    private func loadCodingHarnesses(
        expectedStateGeneration: UUID? = nil
    ) async -> Bool {
        guard usesT3Backend else {
            codingHarnesses = []
            codingHarnessesState = .loaded
            return true
        }
        let stateGeneration = expectedStateGeneration ?? hostStateGeneration
        guard canBeginHostRead(expectedStateGeneration: stateGeneration) else { return false }
        codingHarnessesState = .loading
        do {
            let decoded = try T3WorkspaceAdapter.decodeCodingHarnesses(
                try await remote.perform(.listHarnesses)
            )
            guard hostStateGeneration == stateGeneration else { return false }
            codingHarnesses = decoded
            codingHarnessesState = .loaded
            reconcileComposerModelSelection()
            return true
        } catch {
            guard hostStateGeneration == stateGeneration else { return false }
            codingHarnessesState = .failed(message: error.localizedDescription)
            await disconnectAfterRequiredHostReadFailure(error)
            return false
        }
    }

    func refreshCodingHarnesses() async {
        guard canConfigureCodingHarnesses, ensureWritableWorkspace() else { return }
        codingHarnessesState = .loading
        do {
            _ = try await remote.perform(.refreshHarnesses(providerInstanceID: nil))
            guard await loadCodingHarnesses() else { return }
            if let selectedProjectID {
                guard await loadModelOptions(projectID: selectedProjectID) else { return }
            }
            transientMessage = String(localized: "Coding agents refreshed.")
        } catch {
            codingHarnessesState = .failed(message: error.localizedDescription)
            presentRemote(error, title: String(localized: "Could not refresh coding agents"))
        }
    }

    func loadCodingHarnessesIfNeeded() async {
        guard canConfigureCodingHarnesses,
            codingHarnesses.isEmpty || codingHarnessesState != .loaded
        else { return }
        _ = await loadCodingHarnesses()
    }

    func codingHarnesses(for profileID: UUID) async throws -> [CodingHarness] {
        guard usesT3Backend,
            let profile = profiles.first(where: { $0.id == profileID }),
            !profile.isDemo
        else {
            throw T3SessionError.notConnected
        }
        let value: JSONValue
        if let registry = remote as? any EnvironmentSessionRegistryServicing {
            value = try await registry.perform(.listHarnesses, profileID: profileID)
        } else {
            guard profileID == selectedProfileID else {
                throw T3SessionError.notConnected
            }
            value = try await remote.perform(.listHarnesses)
        }
        let decoded = try T3WorkspaceAdapter.decodeCodingHarnesses(value)
        updateCodingHarnessCatalog(decoded, profileID: profileID)
        return decoded
    }

    func refreshCodingHarnesses(for profileID: UUID) async throws -> [CodingHarness] {
        if let registry = remote as? any EnvironmentSessionRegistryServicing {
            _ = try await registry.perform(
                .refreshHarnesses(providerInstanceID: nil),
                profileID: profileID
            )
        } else {
            guard profileID == selectedProfileID else {
                throw T3SessionError.notConnected
            }
            _ = try await remote.perform(.refreshHarnesses(providerInstanceID: nil))
        }
        let updatedHarnesses = try await codingHarnesses(for: profileID)
        if profileID == selectedProfileID, let selectedProjectID {
            _ = await loadModelOptions(projectID: selectedProjectID)
        }
        return updatedHarnesses
    }

    func updateCodingHarness(
        _ harness: CodingHarness,
        profileID: UUID,
        displayName: String?,
        accentColor: String?,
        enabled: Bool,
        environment: [CodingHarnessEnvironmentVariable],
        configuration: [String: String]
    ) async throws -> [CodingHarness] {
        let command = T3WorkspaceCommand.updateHarnessSettings(
            patch: codingHarnessUpdatePatch(
                harness,
                displayName: displayName,
                accentColor: accentColor,
                enabled: enabled,
                environment: environment,
                configuration: configuration
            )
        )
        if let registry = remote as? any EnvironmentSessionRegistryServicing {
            _ = try await registry.perform(command, profileID: profileID)
        } else {
            guard profileID == selectedProfileID else {
                throw T3SessionError.notConnected
            }
            _ = try await remote.perform(command)
        }
        let updatedHarnesses = try await codingHarnesses(for: profileID)
        if profileID == selectedProfileID, let selectedProjectID {
            _ = await loadModelOptions(projectID: selectedProjectID)
        }
        return updatedHarnesses
    }

    private func updateCodingHarnessCatalog(
        _ updatedHarnesses: [CodingHarness],
        profileID: UUID
    ) {
        if var workspace = environmentWorkspaces[profileID] {
            workspace.codingHarnesses = updatedHarnesses
            workspace.updatedAt = .now
            environmentWorkspaces[profileID] = workspace
        }
        if profileID == selectedProfileID {
            codingHarnesses = updatedHarnesses
            codingHarnessesState = .loaded
            reconcileComposerModelSelection()
        }
    }

    @discardableResult
    func updateCodingHarness(
        _ harness: CodingHarness,
        displayName: String?,
        accentColor: String?,
        enabled: Bool,
        environment: [CodingHarnessEnvironmentVariable],
        configuration: [String: String]
    ) async -> Bool {
        guard canConfigureCodingHarnesses, ensureWritableWorkspace() else { return false }
        guard let selectedProfileID else { return false }
        do {
            _ = try await updateCodingHarness(
                harness,
                profileID: selectedProfileID,
                displayName: displayName,
                accentColor: accentColor,
                enabled: enabled,
                environment: environment,
                configuration: configuration
            )
            if let selectedProjectID {
                guard await loadModelOptions(projectID: selectedProjectID) else { return false }
            }
            return true
        } catch {
            presentRemote(error, title: String(localized: "Could not update coding agent"))
            return false
        }
    }

    private func codingHarnessUpdatePatch(
        _ harness: CodingHarness,
        displayName: String?,
        accentColor: String?,
        enabled: Bool,
        environment: [CodingHarnessEnvironmentVariable],
        configuration: [String: String]
    ) -> JSONValue {
        let environmentValue: JSONValue = .array(
            environment.map { variable in
                var object: [String: JSONValue] = [
                    "name": .string(variable.name),
                    "value": .string(variable.value),
                    "sensitive": .bool(variable.sensitive),
                ]
                if let valueRedacted = variable.valueRedacted {
                    object["value_redacted"] = .bool(valueRedacted)
                }
                return .object(object)
            })
        let trimmedDisplayName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAccentColor = accentColor?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .object([
            "provider_instance_id": .string(harness.instanceID),
            "driver": .string(harness.driver.rawValue),
            "changes": .object([
                "enabled": .bool(enabled),
                "display_name": trimmedDisplayName.flatMap { $0.isEmpty ? nil : $0 }
                    .map(JSONValue.string) ?? .null,
                "accent_color": trimmedAccentColor.flatMap { $0.isEmpty ? nil : $0 }
                    .map(JSONValue.string) ?? .null,
                "environment": environmentValue,
                "configuration": .object(
                    configuration.mapValues { value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        return trimmed.isEmpty ? .null : .string(trimmed)
                    }),
            ]),
        ])
    }

    private func reconcileComposerModelSelection() {
        reconcileComposerHarnessSelection()
        if let composerModel,
            !modelOptions.contains(where: {
                $0.model == composerModel
                    && (composerProviderInstanceID == nil
                        || $0.providerInstanceID == composerProviderInstanceID)
            })
        {
            self.composerModel = nil
            if !usesT3Backend {
                composerProviderInstanceID = nil
            }
            composerProviderOptions = [:]
        }
        guard let option = effectiveComposerModelOption else {
            composerReasoningEffort = nil
            composerServiceTier = nil
            return
        }
        restoreComposerReasoningEffort(for: option)
        synchronizeComposerReasoningProviderOption(for: option)
        restoreComposerServiceTier(for: option)
    }

    private func reconcileComposerHarnessSelection() {
        guard usesT3Backend, selectedTask == nil, !codingHarnesses.isEmpty else { return }
        let preferredInstanceID = modelOptions.first(where: { $0.isDefault })?.providerInstanceID
        if let composerProviderInstanceID,
            codingHarnesses.contains(where: {
                $0.instanceID == composerProviderInstanceID && $0.isSelectable
            })
        {
            // The provider picker is an independent new-thread selection. A
            // provider's default model is represented by a nil model override,
            // so do not mistake clearing that override for clearing the harness.
            return
        }
        let harness =
            preferredInstanceID.flatMap { preferred in
                codingHarnesses.first(where: { $0.instanceID == preferred && $0.isSelectable })
            } ?? selectableCodingHarnesses.first
        composerProviderInstanceID = harness?.instanceID
        composerModel = nil
        composerProviderOptions = [:]
    }

    private func seedComposerProviderOptions(from option: CodexModelOption) {
        composerProviderOptions = Dictionary(
            uniqueKeysWithValues: (option.optionDescriptors ?? []).compactMap { descriptor in
                descriptor.currentValue.map { (descriptor.id, $0) }
            }
        )
    }

    private static let reasoningProviderOptionIDs = [
        "reasoningEffort",
        "effort",
        "reasoning",
    ]

    private func reasoningProviderOptionID(for option: CodexModelOption?) -> String? {
        guard option?.providerDriver == nil || option?.providerDriver == .codex else {
            return nil
        }
        if let descriptor = option?.optionDescriptors?.first(where: {
            Self.reasoningProviderOptionIDs.contains($0.id) && $0.type == .select
        }) {
            return descriptor.id
        }
        return "reasoningEffort"
    }

    private func synchronizeComposerReasoningProviderOption(for option: CodexModelOption) {
        guard let optionID = reasoningProviderOptionID(for: option) else { return }
        for id in Self.reasoningProviderOptionIDs {
            composerProviderOptions.removeValue(forKey: id)
        }
        guard let composerReasoningEffort else { return }
        composerProviderOptions[optionID] = .string(composerReasoningEffort.rawValue)
    }

    private func providerReasoningEffort(for option: CodexModelOption) -> ReasoningEffort? {
        guard let preferredID = reasoningProviderOptionID(for: option) else { return nil }
        let orderedIDs = ([preferredID] + Self.reasoningProviderOptionIDs)
            .reduce(into: [String]()) { result, id in
                if !result.contains(id) { result.append(id) }
            }
        for values in [composerProviderOptions, selectedTask?.providerOptions ?? [:]] {
            for id in orderedIDs {
                if case .string(let rawValue)? = values[id],
                    let effort = ReasoningEffort(rawValue: rawValue)
                {
                    return effort
                }
            }
        }
        return nil
    }

    private func restoreComposerServiceTier(for option: CodexModelOption) {
        let candidate =
            composerServiceTier
            ?? composerProviderOptions["serviceTier"]?.stringValue
            ?? selectedTask?.providerOptions["serviceTier"]?.stringValue
            ?? option.optionDescriptors?.first(where: { $0.id == "serviceTier" })?
            .currentValue?.stringValue
        composerServiceTier = candidate.flatMap { value in
            option.serviceTiers?.contains(where: { $0.id == value }) == true ? value : nil
        }
    }

    private func standardServiceTierID(for option: CodexModelOption) -> String? {
        let fastID = option.fastServiceTier?.id
        let choices =
            option.optionDescriptors?.first {
                $0.id == "serviceTier" && $0.type == .select
            }?.options ?? []
        return choices.first(where: { $0.isDefault == true && $0.id != fastID })?.id
            ?? choices.first(where: { $0.id != fastID })?.id
            ?? option.serviceTiers?.first(where: { !$0.isFast })?.id
    }

    private func apply(_ event: T3WorkspaceEvent) {
        switch event {
        case .connectionReady(let info):
            if let id = selectedProfileID, let index = profiles.firstIndex(where: { $0.id == id }) {
                profiles[index].capabilities = info.capabilities
                profiles[index].lastConnectedAt = Date()
            }
        case .snapshotRequired:
            break
        case .projects(let values):
            values.filter { $0.profileID == selectedProfileID }.forEach(upsert)
        case .tasks(let values):
            values.filter { task in
                projects.contains(where: { $0.id == task.projectID })
            }.forEach(upsert)
        case .timelineSnapshot(let taskID, let items):
            replaceTimeline(items, for: taskID)
        case .timelineUpsert(let item): upsert(item)
        case .taskUpsert(let task):
            if projects.contains(where: { $0.id == task.projectID }) { upsert(task) }
        case .taskPatch(let id, let title, let status, let currentTurnID):
            applyTaskPatch(id: id, title: title, status: status, currentTurnID: currentTurnID)
        case .threadTokenUsage(let usage):
            threadTokenUsage[usage.threadID] = usage
        case .approvalUpsert(let approval):
            upsert(approval)
            reconcilePendingRequestStatus(approval.taskID)
        case .approvalRemoved(let id):
            if let approval = approvals.first(where: { $0.id == id }) {
                approvals.removeAll { $0.id == id }
                reconcilePendingRequestStatus(approval.taskID)
            } else {
                approvals.removeAll { $0.id == id }
            }
            pruneTimelineHistories()
        case .userInputUpsert(let request):
            upsert(request)
            reconcilePendingRequestStatus(request.taskID)
        case .userInputRemoved(let id):
            removeUserInputRequest(id: id)
        case .files(let projectID, let path, let values):
            guard projectID == selectedProjectID, path == currentFileDirectory else { break }
            fileEntries = values
            filesState = .loaded
        case .fileChanged(let projectID, let file):
            applyRemoteFileChange(projectID: projectID, file: file)
        case .terminalOpened(let terminal): upsert(terminal)
        case .terminalChunk(let chunk): appendTerminal(chunk)
        case .terminalClosed(let id, _):
            markTerminalClosed(id)
        case .notice(let message): transientMessage = message
        case .malformed, .unknown:
            break
        }
    }

    private func applyRemoteFileChange(projectID: String?, file: RemoteFile) {
        let unscopedEventMatchesVisibleFile =
            projectID == nil && (selectedFilePath == file.path || fileEntries.contains(where: { $0.path == file.path }))
        guard projectID == selectedProjectID || unscopedEventMatchesVisibleFile else { return }

        let parentPath = file.path.split(separator: "/").dropLast().joined(separator: "/")
        if parentPath == currentFileDirectory {
            fileEntries.removeAll { $0.path == file.path }
            fileEntries.append(file)
            fileEntries.sort {
                if $0.kind == .directory, $1.kind != .directory { return true }
                if $0.kind != .directory, $1.kind == .directory { return false }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            filesState = .loaded
        }

        guard selectedFilePath == file.path,
            !hasUnsavedFileChanges,
            fileDocument?.contentHash != file.contentHash
        else { return }
        let expectedContext = currentProjectContextKey
        Task { [weak self] in
            guard let self, self.currentProjectContextKey == expectedContext else { return }
            await self.openFile(file)
        }
    }

    private func loadMultiEnvironmentDemo() {
        environmentWorkspaces = DemoContent.multiEnvironmentWorkspaces()
        loadMultiEnvironmentDemoProfile(profileID: DemoContent.studioProfileID)
    }

    private func loadMultiEnvironmentDemoProfile(profileID: UUID) {
        guard let workspace = environmentWorkspaces[profileID] else { return }
        projects = workspace.projects
        tasks = workspace.tasks
        modelOptions = DemoContent.modelOptions
        codingHarnesses = DemoContent.codingHarnesses
        codingHarnessesState = .loaded
        projectTaskStates = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, .loaded) })
        let pending = pendingEnvironmentThreadSelection.flatMap {
            $0.profileID == profileID ? $0 : nil
        }
        selectedProjectID = pending?.projectID ?? projects.first?.id
        if let threadID = pending?.threadID,
            tasks.contains(where: { $0.id == threadID })
        {
            selectedTaskID = threadID
        } else if pending != nil {
            selectedTaskID = nil
        } else {
            selectedTaskID = tasks.first?.id
        }
        pendingEnvironmentThreadSelection = nil
        tasksState = .loaded
        selectedTaskDetailsState = selectedTaskID == nil ? .idle : .loaded
        filesState = .loaded
        workspaceReadyProfileID = selectedProfileID
        workspaceSyncPhase = .live
        connectionPhase = .connected
    }

    private func loadDemo() {
        terminalRenderers.removeAll()
        projects = DemoContent.projects
        projectGitContext = DemoContent.gitContext
        modelOptions = DemoContent.modelOptions
        codingHarnesses = usesT3Backend ? DemoContent.codingHarnesses : []
        codingHarnessesState = .loaded
        tasks = DemoContent.tasks()
        projectTaskStates = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, .loaded) })
        replaceAllTimelines(with: DemoContent.timeline())
        approvals = DemoContent.approvals()
        pendingUserInputRequests = []
        diffs = DemoContent.diffs
        fileEntries = DemoContent.files
        let demoTerminals =
            DemoContent.usesGalleryFixture
            ? DemoContent.galleryTerminals
            : [DemoContent.terminal]
        let demoTerminalText =
            DemoContent.usesGalleryFixture
            ? DemoContent.galleryTerminalText
            : [DemoContent.terminal.id: DemoContent.terminalText]
        terminalSessions = demoTerminals
        terminalBuffers = demoTerminalText
        terminalEmulatorBuffers = Dictionary(
            uniqueKeysWithValues: demoTerminalText.map {
                ($0.key, TerminalEmulatorBuffer(text: $0.value))
            })
        publishTerminalOutputChange()
        threadTokenUsage = [DemoContent.tokenUsage.threadID: DemoContent.tokenUsage]
        selectedProjectID = DemoContent.project.id
        selectedTaskID = tasks.first?.id
        explicitlyUnselectedTaskContext = nil
        selectedTerminalID = DemoContent.terminal.id
        tasksState = .loaded
        selectedTaskDetailsState = selectedTaskID == nil ? .idle : .loaded
        filesState = .loaded
        currentFileDirectory = ""
        resetNewThreadLocation()
        if let context = currentProjectContextKey {
            terminalSessionsByProject[context] = terminalSessions
            selectedTerminalIDs[context] = selectedTerminalID
        }
        #if DEBUG
            if let seededComposerText = ProcessInfo.processInfo.environment[
                "SLOPLINK_UI_TEST_COMPOSER_TEXT"
            ] {
                composerText = seededComposerText
            }
        #endif
        restoreComposerReasoningEffort()
        connectionPhase = .disconnected
    }

    private func clearRemoteState() {
        cancelPendingAcknowledgement()
        liveRemotePacketDrainTask = nil
        liveRemotePacketDrainGeneration = nil
        pendingLiveRemotePackets.removeAll(keepingCapacity: true)
        bufferedSynchronizationPackets.removeAll(keepingCapacity: true)
        hostStateGeneration = UUID()
        synchronizingProfileID = nil
        synchronizingHostStateGeneration = nil
        synchronizingConnectionIntentGeneration = nil
        workspaceReadyProfileID = nil
        workspaceSyncPhase = .empty
        replayTargetSequence = nil
        projects = []
        projectGitContext = nil
        modelOptions = []
        codingHarnesses = []
        codingHarnessSettings = nil
        codingHarnessesState = .idle
        tasks = []
        projectTaskStates = [:]
        taskLoadGenerations.removeAll()
        subagentOutputLoadGenerations.removeAll()
        taskMutationVersions.removeAll()
        clearTimelineHistories()
        approvals = []
        pendingUserInputRequests = []
        diffs = []
        fileEntries = []
        terminalSessions = []
        terminalBuffers = [:]
        terminalEmulatorBuffers = [:]
        terminalOutputFlushTask?.cancel()
        terminalOutputFlushTask = nil
        pendingTerminalChunks.removeAll(keepingCapacity: true)
        pendingTerminalChunkByteCount = 0
        publishTerminalOutputChange()
        terminalRenderers.removeAll()
        terminalInputTasks.values.forEach { $0.cancel() }
        terminalInputTasks.removeAll()
        queuedTerminalInput.removeAll()
        threadTokenUsage = [:]
        selectedProjectID = nil
        selectedTaskID = nil
        explicitlyUnselectedTaskContext = nil
        selectedTaskDetailsState = .idle
        selectedTerminalID = nil
        selectedFilePath = nil
        fileDocument = nil
        fileDraft = ""
        composerText = ""
        composerAttachments = []
        composerModel = nil
        composerProviderInstanceID = nil
        composerProviderOptions = [:]
        composerReasoningEffort = nil
        composerServiceTier = nil
        newThreadLocation = .projectDirectory
        tasksState = .idle
        selectedTaskDetailsState = .idle
        filesState = .idle
        currentFileDirectory = ""
        terminalSessionsByProject.removeAll()
        selectedTerminalIDs.removeAll()
    }

    private func invalidateRemoteWorkspace(preservingSelection: Bool) {
        let projectID = preservingSelection ? selectedProjectID : nil
        let taskID = preservingSelection ? selectedTaskID : nil
        let preservesNewThread = preservingSelection && shouldPreserveEmptyTaskSelection
        let threadLocation = preservingSelection ? newThreadLocation : .projectDirectory
        clearRemoteState()
        guard preservingSelection else { return }
        selectedProjectID = projectID
        selectedTaskID = taskID
        explicitlyUnselectedTaskContext = preservesNewThread ? currentProjectContextKey : nil
        newThreadLocation = threadLocation
        restoreComposerDraft()
    }

    private func disconnectAfterRequiredHostReadFailure(
        _ error: any Error,
        preserveCurrentFileDraft: Bool = true
    ) async {
        if let sessionError = error as? T3SessionError, sessionError == .cancelled {
            return
        }
        guard !isDemoMode, let profileID = selectedProfileID else { return }
        let intentGeneration = connectionIntentGeneration
        if preserveCurrentFileDraft {
            stashCurrentWorkspaceDrafts()
        } else {
            saveCurrentComposerDraft()
        }
        let recovery = T3ConnectionRecoveryAction.forError(error)
        invalidateRemoteWorkspace(preservingSelection: true)
        connectionPhase =
            recovery == .pair
            ? .blocked(message: error.localizedDescription, recovery: recovery)
            : .failed(message: error.localizedDescription, recovery: recovery)
        workspaceSyncPhase = .error(message: error.localizedDescription)
        alert = nil
        profilesRequiringFreshSnapshot.insert(profileID)
        profileCheckpointSequences.removeValue(forKey: profileID)
        await remote.restoreCheckpoint(sequence: nil, profileID: profileID)
        guard selectedProfileID == profileID,
            connectionIntentGeneration == intentGeneration
        else { return }
        if recovery == .pair {
            await remote.disconnect(ifConnectedTo: profileID)
            guard selectedProfileID == profileID,
                connectionIntentGeneration == intentGeneration
            else { return }
            connectionPhase = .blocked(message: error.localizedDescription, recovery: recovery)
            workspaceSyncPhase = .error(message: error.localizedDescription)
        } else {
            connectionPhase = .reconnecting(attempt: 1)
            await remote.restartConnection(ifConnectedTo: profileID)
        }
        alert = nil
    }

    private func enterUnpairedState() {
        connectionIntentGeneration = UUID()
        workspaceReadyProfileID = nil
        environmentWorkspaces = [:]
        clearRemoteState()
        connectionPhase = .disconnected
        isManagingHosts = false
        activeSheet = nil
    }

    private func removeLocalState(for profileID: UUID) {
        composerDrafts = composerDrafts.filter { $0.key.project.profileID != profileID }
        composerReasoningEfforts = composerReasoningEfforts.filter {
            $0.key.project.profileID != profileID
        }
        composerReasoningPreferences.remove(profileID: profileID)
        fileDrafts = fileDrafts.filter { $0.key.profileID != profileID }
        fileDirectories = fileDirectories.filter { $0.key.profileID != profileID }
        selectedFilePaths = selectedFilePaths.filter { $0.key.profileID != profileID }
        terminalSessionsByProject = terminalSessionsByProject.filter { $0.key.profileID != profileID }
        selectedTerminalIDs = selectedTerminalIDs.filter { $0.key.profileID != profileID }
        composerDraftRecency.removeAll { $0.project.profileID == profileID }
        fileDraftRecency.removeAll { $0.project.profileID == profileID }
    }

    private func retainComposerDraft(_ draft: ComposerDraft, for key: ComposerContextKey) {
        composerDrafts[key] = draft
        touchComposerDraft(key)
        trimComposerDrafts()
    }

    private func retainedComposerDraft(for key: ComposerContextKey) -> ComposerDraft? {
        guard let draft = composerDrafts[key] else { return nil }
        touchComposerDraft(key)
        return draft
    }

    private func removeComposerDraft(for key: ComposerContextKey) {
        composerDrafts.removeValue(forKey: key)
        composerDraftRecency.removeAll { $0 == key }
    }

    private func touchComposerDraft(_ key: ComposerContextKey) {
        composerDraftRecency.removeAll { $0 == key }
        composerDraftRecency.append(key)
    }

    private func trimComposerDrafts() {
        let activeKey = currentComposerContextKey
        while composerDrafts.count > maximumComposerDraftCount {
            guard let candidate = composerDraftRecency.first(where: { $0 != activeKey }) else { return }
            removeComposerDraft(for: candidate)
        }
    }

    private func retainFileDraft(
        _ draft: FileDraftSnapshot,
        project: ProjectContextKey,
        path: String
    ) {
        let key = FileDraftCacheKey(project: project, path: path)
        fileDrafts[project, default: [:]][path] = draft
        touchFileDraft(key)
        trimFileDrafts()
    }

    private func retainedFileDraft(
        project: ProjectContextKey,
        path: String
    ) -> FileDraftSnapshot? {
        guard let draft = fileDrafts[project]?[path] else { return nil }
        touchFileDraft(FileDraftCacheKey(project: project, path: path))
        return draft
    }

    private func removeFileDraft(project: ProjectContextKey, path: String) {
        fileDrafts[project]?.removeValue(forKey: path)
        if fileDrafts[project]?.isEmpty == true {
            fileDrafts.removeValue(forKey: project)
        }
        let key = FileDraftCacheKey(project: project, path: path)
        fileDraftRecency.removeAll { $0 == key }
    }

    private func touchFileDraft(_ key: FileDraftCacheKey) {
        fileDraftRecency.removeAll { $0 == key }
        fileDraftRecency.append(key)
    }

    private func trimFileDrafts() {
        let activeKey = currentProjectContextKey.flatMap { project in
            (selectedFilePath ?? fileDocument?.path).map {
                FileDraftCacheKey(project: project, path: $0)
            }
        }
        while fileDraftRecency.count > maximumFileDraftCount {
            guard let candidate = fileDraftRecency.first(where: { $0 != activeKey }) else { return }
            removeFileDraft(project: candidate.project, path: candidate.path)
        }
    }

    private var currentProjectContextKey: ProjectContextKey? {
        guard let profileID = selectedProfileID, let projectID = selectedProjectID else { return nil }
        return ProjectContextKey(profileID: profileID, projectID: projectID)
    }

    private var shouldPreserveEmptyTaskSelection: Bool {
        guard selectedTaskID == nil, let context = currentProjectContextKey else { return false }
        return explicitlyUnselectedTaskContext == context
    }

    private var currentComposerContextKey: ComposerContextKey? {
        currentProjectContextKey.map { ComposerContextKey(project: $0, taskID: selectedTaskID) }
    }

    private func selectComposerReasoningEffort(_ effort: ReasoningEffort?) {
        composerReasoningEffort = effort
        if let optionID = reasoningProviderOptionID(for: effectiveComposerModelOption) {
            for id in Self.reasoningProviderOptionIDs {
                composerProviderOptions.removeValue(forKey: id)
            }
            if let effort {
                composerProviderOptions[optionID] = .string(effort.rawValue)
            }
        }
        guard let key = currentComposerContextKey else { return }
        if let effort {
            composerReasoningEfforts[key] = effort
        } else {
            composerReasoningEfforts.removeValue(forKey: key)
        }
        persistComposerReasoningEffort(effort, for: key)
    }

    private func restoreComposerReasoningEffort(for option: CodexModelOption? = nil) {
        guard let key = currentComposerContextKey else {
            composerReasoningEffort = nil
            return
        }
        let modelOption = option ?? effectiveComposerModelOption
        guard let modelOption else {
            composerReasoningEffort = nil
            return
        }
        guard reasoningProviderOptionID(for: modelOption) != nil else {
            composerReasoningEffort = nil
            return
        }
        let supported = modelOption.supportedReasoningEfforts
        let remembered =
            providerReasoningEffort(for: modelOption)
            ?? composerReasoningEfforts[key]
            ?? persistedComposerReasoningEffort(for: key)
        if let remembered {
            guard supported.contains(remembered) else {
                composerReasoningEfforts.removeValue(forKey: key)
                persistComposerReasoningEffort(nil, for: key)
                composerReasoningEffort = nil
                if key.taskID == nil {
                    restoreNewThreadReasoningDefault(modelOption, supported: supported)
                }
                return
            }
            composerReasoningEfforts[key] = remembered
            composerReasoningEffort = remembered
            return
        }
        guard key.taskID == nil else {
            composerReasoningEffort = nil
            return
        }
        restoreNewThreadReasoningDefault(modelOption, supported: supported)
    }

    private func restoreNewThreadReasoningDefault(
        _ modelOption: CodexModelOption,
        supported: [ReasoningEffort]
    ) {
        let selected =
            supported.contains(modelOption.defaultReasoningEffort)
            ? modelOption.defaultReasoningEffort
            : supported.sorted { $0.powerRank < $1.powerRank }.first
        composerReasoningEffort = selected
    }

    private func persistedComposerReasoningEffort(
        for key: ComposerContextKey
    ) -> ReasoningEffort? {
        guard let taskID = key.taskID, !taskID.isEmpty else { return nil }
        return composerReasoningPreferences.effort(
            profileID: key.project.profileID,
            projectID: key.project.projectID,
            taskID: taskID
        )
    }

    private func persistComposerReasoningEffort(
        _ effort: ReasoningEffort?,
        for key: ComposerContextKey
    ) {
        guard let taskID = key.taskID, !taskID.isEmpty else { return }
        composerReasoningPreferences.set(
            effort,
            profileID: key.project.profileID,
            projectID: key.project.projectID,
            taskID: taskID
        )
    }

    private func projectContext(for projectID: String?) -> ProjectContextKey? {
        guard let profileID = selectedProfileID else { return nil }
        if let projectID { return ProjectContextKey(profileID: profileID, projectID: projectID) }
        return currentProjectContextKey
    }

    private func saveCurrentComposerDraft() {
        guard let key = currentComposerContextKey else { return }
        if composerText.isEmpty, composerAttachments.isEmpty {
            removeComposerDraft(for: key)
        } else {
            retainComposerDraft(
                ComposerDraft(text: composerText, attachments: composerAttachments),
                for: key
            )
        }
    }

    private func restoreComposerDraft() {
        restoreComposerReasoningEffort()
        guard let key = currentComposerContextKey, let draft = retainedComposerDraft(for: key) else {
            composerText = ""
            composerAttachments = []
            return
        }
        composerText = draft.text
        composerAttachments = draft.attachments
    }

    private func restoreFailedComposerTurn(
        text: String,
        attachments: [ComposerAttachment],
        context: ComposerContextKey?
    ) {
        if currentComposerContextKey == context {
            if composerText.isEmpty, composerAttachments.isEmpty {
                composerText = text
                composerAttachments = attachments
            } else {
                composerText = [text, composerText].filter { !$0.isEmpty }.joined(separator: "\n\n")
                let existingIDs = Set(composerAttachments.map(\.id))
                composerAttachments = attachments.filter { !existingIDs.contains($0.id) } + composerAttachments
            }
            saveCurrentComposerDraft()
        } else if let context {
            retainComposerDraft(ComposerDraft(text: text, attachments: attachments), for: context)
        }
    }

    private func stashCurrentFileDraft() {
        guard let context = currentProjectContextKey else { return }
        fileDirectories[context] = currentFileDirectory
        if let selectedFilePath { selectedFilePaths[context] = selectedFilePath }
        guard let document = fileDocument else { return }
        if document.text == fileDraft {
            removeFileDraft(project: context, path: document.path)
        } else {
            retainFileDraft(
                FileDraftSnapshot(document: document, text: fileDraft),
                project: context,
                path: document.path
            )
        }
    }

    private func stashCurrentWorkspaceDrafts() {
        saveCurrentComposerDraft()
        stashCurrentFileDraft()
    }

    private func stashCurrentProjectSessionSelection() {
        guard let context = currentProjectContextKey else { return }
        terminalSessionsByProject[context] = terminalSessions
        selectedTerminalIDs[context] = selectedTerminalID
    }

    private func clearProjectSurfaceState() {
        modelOptions = []
        resetComposerRunOverrides()
        projectGitContext = nil
        newThreadLocation = .projectDirectory
        selectedTaskID = nil
        explicitlyUnselectedTaskContext = nil
        tasksState = .idle
        selectedTaskDetailsState = .idle
        taskDiffLoadID = nil
        isLoadingTaskDiff = false
        diffs = []
        fileEntries = []
        filesState = .idle
        currentFileDirectory = ""
        selectedFilePath = nil
        fileDocument = nil
        fileDraft = ""
        terminalSessions = []
        selectedTerminalID = nil
    }

    private func restoreProjectWorkspaceState() {
        guard let context = currentProjectContextKey else { return }
        currentFileDirectory = fileDirectories[context] ?? ""
        terminalSessions = terminalSessionsByProject[context] ?? []

        let preferredTerminalID = selectedTerminalIDs[context]
        selectedTerminalID =
            terminalSessions.contains(where: { $0.id == preferredTerminalID })
            ? preferredTerminalID : terminalSessions.first?.id
        selectedFilePath = selectedFilePaths[context]
        // A saved path or unsaved local edit may be retained as a preference,
        // but host file contents are shown only after a new files.read result.
        fileDocument = nil
        fileDraft = ""
    }

    private func replaceProjectTerminals(
        profileID: UUID,
        terminals: [TerminalSession]
    ) {
        terminalSessionsByProject = terminalSessionsByProject.filter { $0.key.profileID != profileID }
        for terminal in terminals {
            guard let projectID = terminal.projectID else { continue }
            let context = ProjectContextKey(profileID: profileID, projectID: projectID)
            terminalSessionsByProject[context, default: []].append(terminal)
        }
    }

    private func markTerminalClosed(_ id: String) {
        for context in terminalSessionsByProject.keys {
            guard let index = terminalSessionsByProject[context]?.firstIndex(where: { $0.id == id }) else { continue }
            terminalSessionsByProject[context]?[index].isRunning = false
            if context == currentProjectContextKey {
                terminalSessions = terminalSessionsByProject[context] ?? []
            }
            return
        }
    }

    private func resetOneTurnFullAccess(usedSandboxMode: SandboxMode?) {
        guard usedSandboxMode == .dangerFullAccess, composerSandboxMode == .dangerFullAccess else { return }
        if composerPermissionMode == .fullAccess {
            selectComposerPermissionMode(usesT3Backend ? .autoAcceptEdits : .askForApproval)
        } else {
            composerSandboxMode = .workspaceWrite
        }
    }

    private func resetFullAccessForContextChange() {
        if composerPermissionMode != .custom, composerSandboxMode == .dangerFullAccess {
            selectComposerPermissionMode(usesT3Backend ? .autoAcceptEdits : .askForApproval)
        }
    }

    private func resetComposerRunOverrides() {
        composerModel = nil
        composerProviderInstanceID = nil
        composerProviderOptions = [:]
        composerReasoningEffort = nil
        composerServiceTier = nil
    }

    private func requireFreshSnapshot(for profileID: UUID) async {
        profilesRequiringFreshSnapshot.insert(profileID)
        profileCheckpointSequences.removeValue(forKey: profileID)
        replayTargetSequence = nil
        await remote.restoreCheckpoint(sequence: nil, profileID: profileID)
    }

    private func persistWorkspaceSelection() {}

    private func upsert(_ project: CodexProject) {
        if let index = projects.firstIndex(where: { $0.id == project.id }) {
            projects[index] = project
        } else {
            projects.append(project)
        }
    }

    private func upsert(_ incomingTask: CodexTask) {
        tasks.removeAll { $0.id == incomingTask.id }
        tasks.append(incomingTask)
        taskMutationVersions[incomingTask.projectID, default: 0] += 1
        reconcileArchivedSelection(for: incomingTask)
        pruneTimelineHistories()
    }

    private func reconcileArchivedSelection(for task: CodexTask) {
        guard task.status == .archived, selectedTaskID == task.id else { return }
        saveCurrentComposerDraft()
        resetComposerRunOverrides()
        selectedTaskID = nil
        pruneTimelineHistories()
        explicitlyUnselectedTaskContext = currentProjectContextKey
        persistWorkspaceSelection()
        selectedTaskDetailsState = .idle
        diffs = []
        restoreComposerDraft()
    }

    private func replaceAllTimelines(with items: [TimelineItem]) {
        selectedSubagentOutputTaskID = nil
        timelineHistories.removeAll(keepingCapacity: true)
        timelineTaskIDsByItemID.removeAll(keepingCapacity: true)
        for (taskID, taskItems) in Dictionary(grouping: items, by: \.taskID) {
            let history = TimelineHistory(taskItems)
            timelineHistories[taskID] = history
            for item in history.items {
                timelineTaskIDsByItemID[item.id] = taskID
            }
        }
        pruneTimelineHistories(notify: false)
        publishTimelineChange()
    }

    private func replaceTimeline(
        _ items: [TimelineItem],
        for taskID: String,
        pinAsSubagentOutput: Bool = false
    ) {
        if pinAsSubagentOutput { selectedSubagentOutputTaskID = taskID }
        removeTimelineHistory(for: taskID)
        let history = TimelineHistory(items.filter { $0.taskID == taskID })
        if !history.items.isEmpty {
            timelineHistories[taskID] = history
            for item in history.items {
                timelineTaskIDsByItemID[item.id] = taskID
            }
        }
        pruneTimelineHistories(notify: false)
        publishTimelineChange()
    }

    private func clearTimelineHistories() {
        selectedSubagentOutputTaskID = nil
        guard !timelineHistories.isEmpty || !timelineTaskIDsByItemID.isEmpty else { return }
        timelineHistories.removeAll(keepingCapacity: true)
        timelineTaskIDsByItemID.removeAll(keepingCapacity: true)
        publishTimelineChange()
    }

    private func removeTimelineHistory(for taskID: String) {
        guard let removed = timelineHistories.removeValue(forKey: taskID) else { return }
        for item in removed.items where timelineTaskIDsByItemID[item.id] == taskID {
            timelineTaskIDsByItemID.removeValue(forKey: item.id)
        }
    }

    private func pruneTimelineHistories(notify: Bool = true) {
        guard !isDemoMode, !timelineHistories.isEmpty else { return }
        var retainedTaskIDs = Set<String>()
        if let selectedTaskID { retainedTaskIDs.insert(selectedTaskID) }
        if let selectedSubagentOutputTaskID { retainedTaskIDs.insert(selectedSubagentOutputTaskID) }
        for task in tasks
        where task.status == .running
            || task.status == .waitingForApproval
            || task.status == .awaitingInput
            || task.currentTurnID != nil
        {
            retainedTaskIDs.insert(task.id)
        }
        retainedTaskIDs.formUnion(approvals.lazy.map(\.taskID))
        retainedTaskIDs.formUnion(pendingUserInputRequests.lazy.map(\.taskID))
        for (taskID, history) in timelineHistories where history.containsActiveItems {
            retainedTaskIDs.insert(taskID)
        }

        let evictedTaskIDs = timelineHistories.keys.filter { !retainedTaskIDs.contains($0) }
        guard !evictedTaskIDs.isEmpty else { return }
        for taskID in evictedTaskIDs {
            removeTimelineHistory(for: taskID)
        }
        if notify { publishTimelineChange() }
    }

    private func publishTimelineChange() {
        timelineRevision &+= 1
    }

    private func upsert(_ item: TimelineItem) {
        if let previousTaskID = timelineTaskIDsByItemID[item.id], previousTaskID != item.taskID {
            var previousHistory = timelineHistories.removeValue(forKey: previousTaskID) ?? TimelineHistory()
            _ = previousHistory.remove(itemID: item.id)
            if previousHistory.items.isEmpty {
                timelineHistories.removeValue(forKey: previousTaskID)
            } else {
                timelineHistories[previousTaskID] = previousHistory
            }
        }
        var history = timelineHistories.removeValue(forKey: item.taskID) ?? TimelineHistory()
        let changed = history.upsert(item)
        timelineHistories[item.taskID] = history
        timelineTaskIDsByItemID[item.id] = item.taskID
        pruneTimelineHistories(notify: false)
        if changed { publishTimelineChange() }
        if item.taskID == selectedTaskID, item.kind == .fileChange {
            let parsed = UnifiedDiffParser.parse(item.body)
            if !parsed.isEmpty { diffs = parsed }
        }
    }

    @discardableResult
    private func loadTaskDetails(_ id: String) async -> Bool {
        guard let projectContext = currentProjectContextKey else { return false }
        let stateGeneration = hostStateGeneration
        selectedTaskDetailsState = .loading
        do {
            async let taskResponse = remote.perform(.loadTask(taskID: id))
            async let timelineResponse = remote.perform(.listTimeline(taskID: id))
            async let taskDiffs = loadTaskDiffBestEffort(taskID: id)
            let responses = try await (taskResponse, timelineResponse)
            let loadedDiffs = await taskDiffs
            let decoded = try await Task.detached(priority: .userInitiated) {
                (
                    try T3WorkspaceAdapter.decodeTask(responses.0),
                    try T3WorkspaceAdapter.decodeTimeline(responses.1)
                )
            }.value
            guard currentProjectContextKey == projectContext,
                hostStateGeneration == stateGeneration,
                selectedTaskID == id
            else { return false }
            let task = decoded.0
            let items = decoded.1
            upsert(task)
            guard selectedTaskID == id else { return false }
            replaceTimeline(items, for: id)
            if usesT3Backend {
                diffs = loadedDiffs
            } else {
                diffs =
                    items.reversed().first(where: { $0.kind == .fileChange })
                    .map { UnifiedDiffParser.parse($0.body) } ?? []
            }
            selectedTaskDetailsState = .loaded
            return true
        } catch {
            guard currentProjectContextKey == projectContext,
                hostStateGeneration == stateGeneration,
                selectedTaskID == id
            else { return false }
            await disconnectAfterRequiredHostReadFailure(error)
            return false
        }
    }

    private func loadTaskDiffBestEffort(taskID: String) async -> [FileDiff] {
        guard usesT3Backend else { return [] }
        guard let response = try? await remote.perform(.loadTaskDiff(taskID: taskID)) else {
            return []
        }
        return await Self.decodeDiffs(response)
    }

    private nonisolated static func decodeDiffs(_ response: JSONValue) async -> [FileDiff] {
        guard let source = response["diff"]?.stringValue, !source.isEmpty else { return [] }
        return await Task.detached(priority: .userInitiated) {
            UnifiedDiffParser.parse(source)
        }.value
    }

    private func applyTaskPatch(
        id: String,
        title: String?,
        status: CodexTaskStatus?,
        currentTurnID: String?
    ) {
        guard !id.isEmpty, let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        let projectID = tasks[index].projectID
        if let title, !title.isEmpty { tasks[index].title = title }
        if let status {
            tasks[index].status = status
            if status == .running || status == .waitingForApproval || status == .awaitingInput {
                tasks[index].currentTurnID = currentTurnID ?? tasks[index].currentTurnID
            } else {
                tasks[index].currentTurnID = nil
            }
        }
        tasks[index].updatedAt = Date()
        taskMutationVersions[projectID, default: 0] += 1
        reconcileArchivedSelection(for: tasks[index])
        pruneTimelineHistories()
    }

    private func upsert(_ approval: ApprovalRequest) {
        approvals.removeAll { $0.id == approval.id }
        approvals.append(approval)
        pruneTimelineHistories()
    }

    private func upsert(_ request: UserInputRequest) {
        pendingUserInputRequests.removeAll { $0.id == request.id }
        pendingUserInputRequests.append(request)
        pruneTimelineHistories()
    }

    private func removeUserInputRequest(id: String) {
        guard let request = pendingUserInputRequests.first(where: { $0.id == id }) else {
            return
        }
        pendingUserInputRequests.removeAll { $0.id == id }
        reconcilePendingRequestStatus(request.taskID)
        pruneTimelineHistories()
    }

    private func reconcilePendingRequestStatus(_ taskID: String) {
        let status: CodexTaskStatus
        if approvals.contains(where: { $0.taskID == taskID }) {
            status = .waitingForApproval
        } else if pendingUserInputRequests.contains(where: { $0.taskID == taskID }) {
            status = .awaitingInput
        } else {
            status = .running
        }
        applyTaskPatch(
            id: taskID,
            title: nil,
            status: status,
            currentTurnID: nil
        )
    }

    private func upsert(_ terminal: TerminalSession) {
        guard let context = projectContext(for: terminal.projectID) else { return }
        var sessions = terminalSessionsByProject[context] ?? []
        sessions.removeAll { $0.id == terminal.id }
        sessions.append(terminal)
        terminalSessionsByProject[context] = sessions
        if context == currentProjectContextKey { terminalSessions = sessions }
    }

    private func appendTerminal(_ chunk: TerminalChunk) {
        guard !chunk.text.isEmpty else { return }
        pendingTerminalChunks[chunk.sessionID, default: ""].append(chunk.text)
        pendingTerminalChunkByteCount += chunk.text.utf8.count

        // Bound the unrendered queue even if a host can outpace one display
        // refresh. The common path renders once per frame; large bursts flush
        // in 128 KiB batches instead of growing without limit.
        if pendingTerminalChunkByteCount >= 128 * 1_024 {
            flushPendingTerminalChunks()
        }
        scheduleTerminalOutputFlushIfNeeded()
    }

    private func scheduleTerminalOutputFlushIfNeeded() {
        guard !pendingTerminalChunks.isEmpty, terminalOutputFlushTask == nil else { return }
        terminalOutputFlushTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(16))
            } catch {
                return
            }
            guard let self else { return }
            self.terminalOutputFlushTask = nil
            self.flushPendingTerminalChunks()
            self.scheduleTerminalOutputFlushIfNeeded()
        }
    }

    private func flushPendingTerminalChunks() {
        guard !pendingTerminalChunks.isEmpty else { return }
        let chunks = pendingTerminalChunks
        pendingTerminalChunks.removeAll(keepingCapacity: true)
        pendingTerminalChunkByteCount = 0

        for (sessionID, text) in chunks where !text.isEmpty {
            // Remove value semantics' second reference before mutating large
            // strings/arrays, allowing their backing storage to remain unique.
            var emulatorBuffer =
                terminalEmulatorBuffers.removeValue(forKey: sessionID)
                ?? TerminalEmulatorBuffer()
            emulatorBuffer.append(text)
            terminalEmulatorBuffers[sessionID] = emulatorBuffer

            var renderer =
                terminalRenderers.removeValue(forKey: sessionID)
                ?? TerminalStreamRenderer()
            let renderedText = renderer.ingest(text)
            terminalBuffers[sessionID] = renderedText.plainText
            terminalRenderers[sessionID] = renderer
        }
        publishTerminalOutputChange()
    }

    private func publishTerminalOutputChange() {
        terminalOutputRevision &+= 1
    }

    private func taskSort(_ lhs: CodexTask, _ rhs: CodexTask) -> Bool {
        return lhs.updatedAt > rhs.updatedAt
    }

    private var firstPrimaryTaskID: String? {
        tasks
            .filter {
                $0.projectID == selectedProjectID
                    && !$0.isSubagent
                    && $0.status != .archived
            }
            .sorted(by: taskSort)
            .first?.id
    }

    private func present(_ error: any Error, title: String) {
        alert = AppAlert(title: title, message: error.localizedDescription)
    }

    private func presentRemote(_ error: any Error, title: String) {
        guard !routeToHostRecoveryIfNeeded(error) else { return }
        present(error, title: title)
    }

    private func scheduleDisconnectForHostFailure(
        message: String,
        recovery: T3ConnectionRecoveryAction
    ) {
        let profileID = selectedProfileID
        let intentGeneration = connectionIntentGeneration
        stashCurrentWorkspaceDrafts()
        invalidateRemoteWorkspace(preservingSelection: true)
        connectionPhase =
            recovery == .pair
            ? .blocked(message: message, recovery: recovery)
            : .reconnecting(attempt: 1)
        workspaceSyncPhase = .error(message: message)
        alert = nil
        guard let profileID else { return }
        profilesRequiringFreshSnapshot.insert(profileID)
        Task { @MainActor [weak self] in
            guard let self,
                self.selectedProfileID == profileID,
                self.connectionIntentGeneration == intentGeneration
            else { return }
            await self.remote.restoreCheckpoint(sequence: nil, profileID: profileID)
            guard self.selectedProfileID == profileID,
                self.connectionIntentGeneration == intentGeneration
            else { return }
            if recovery == .pair {
                await self.remote.disconnect(ifConnectedTo: profileID)
            } else {
                await self.remote.restartConnection(ifConnectedTo: profileID)
            }
        }
    }

    @discardableResult
    private func routeToHostRecoveryIfNeeded(_ error: any Error) -> Bool {
        guard !isDemoMode else { return false }

        if let wireError = error as? T3WorkspaceError,
            wireError.code == "unauthorized"
        {
            scheduleDisconnectForHostFailure(message: wireError.message, recovery: .pair)
            return true
        }

        if let sessionError = error as? T3SessionError,
            sessionError == .notPaired || sessionError == .environmentMismatch
        {
            scheduleDisconnectForHostFailure(
                message: sessionError.localizedDescription,
                recovery: .pair
            )
            return true
        }

        if case .reconnecting = connectionPhase {
            return true
        }
        if !connectionPhase.isOnline {
            return true
        }

        if let wireError = error as? T3WorkspaceError,
            wireError.code == "unavailable"
        {
            scheduleDisconnectForHostFailure(message: wireError.message, recovery: .reconnect)
            return true
        }

        if let sessionError = error as? T3SessionError {
            switch sessionError {
            case .invalidEndpoint, .notPaired, .notConnected,
                .environmentMismatch, .protocolFailure:
                let recovery = T3ConnectionRecoveryAction.forError(sessionError)
                scheduleDisconnectForHostFailure(
                    message: sessionError.localizedDescription,
                    recovery: recovery
                )
                return true
            case .cancelled:
                return false
            }
        }

        if error is URLError {
            scheduleDisconnectForHostFailure(
                message: error.localizedDescription,
                recovery: .reconnect
            )
            return true
        }

        return false
    }

}
