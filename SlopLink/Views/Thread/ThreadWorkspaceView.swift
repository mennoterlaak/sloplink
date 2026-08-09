import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ThreadWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var columnVisibility: NavigationSplitViewVisibility
    @SceneStorage("workspaceInspectorSelection") private var selectedToolRawValue = InspectorTab.changes.rawValue
    @SceneStorage("workspaceInspectorPresented") private var isWorkspaceInspectorPresented = false
    @State private var composerHeight: CGFloat = 0
    @State private var selectedInspectorPlan: TimelineItem?
    @State private var pendingAccessibilityInspectorPlan: TimelineItem?
    @State private var reopensInspectorAfterPlan = false

    private var selectedTool: InspectorTab {
        InspectorTab(rawValue: selectedToolRawValue) ?? .changes
    }

    private var selectedToolBinding: Binding<InspectorTab> {
        Binding(
            get: { selectedTool },
            set: { selectedToolRawValue = $0.rawValue }
        )
    }

    private var trailingInspectorPresented: Binding<Bool> {
        Binding(
            get: { isWorkspaceInspectorPresented && !dynamicTypeSize.isAccessibilitySize },
            set: { isWorkspaceInspectorPresented = $0 }
        )
    }

    private var accessibilityInspectorPresented: Binding<Bool> {
        Binding(
            get: { isWorkspaceInspectorPresented && dynamicTypeSize.isAccessibilitySize },
            set: { isPresented in
                if !isPresented {
                    isWorkspaceInspectorPresented = false
                } else if dynamicTypeSize.isAccessibilitySize {
                    isWorkspaceInspectorPresented = true
                }
            }
        )
    }

    private var conversationIdentity: String {
        let profileID = model.selectedProfileID?.uuidString ?? "none"
        let projectID = model.selectedProjectID ?? "none"
        let taskID = model.selectedTaskID ?? "new"
        return "conversation-\(profileID)-\(projectID)-\(taskID)"
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ConversationView(
                items: model.selectedTaskTimeline,
                approvals: model.selectedTaskApprovals,
                userInputRequests: model.selectedTaskUserInputRequests,
                isWorking: conversationIsWorking,
                workStartedAt: conversationWorkStartedAt,
                bottomContentInset: composerHeight + 8,
                emptyState: emptyConversationState,
                visualContext: conversationVisualContext,
                copyToComposer: copyToComposer,
                openChanges: openCheckpointChanges
            )
            .id(conversationIdentity)
            ComposerView()
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    guard abs(composerHeight - height) > 0.5 else { return }
                    composerHeight = height
                }
        }
        .background(Color(uiColor: .systemBackground))
        .environment(
            \.openURL,
            OpenURLAction { url in
                openChatURL(url)
            }
        )
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor)
        .toolbar(removing: .sidebarToggle)
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                Button {
                    columnVisibility = isThreadSidebarVisible ? .detailOnly : .all
                } label: {
                    Label(
                        isThreadSidebarVisible ? "Hide Thread Sidebar" : "Show Thread Sidebar",
                        systemImage: "sidebar.left"
                    )
                    .labelStyle(.iconOnly)
                }
                .keyboardShortcut("s", modifiers: [.control, .command])
                .accessibilityLabel(
                    isThreadSidebarVisible ? "Hide Thread Sidebar" : "Show Thread Sidebar"
                )
                .accessibilityIdentifier("workspace-sidebar-toggle")
                .help(isThreadSidebarVisible ? "Hide Thread Sidebar" : "Show Thread Sidebar")

                Button {
                    beginNewThread()
                } label: {
                    Label("New Thread", systemImage: "square.and.pencil")
                        .labelStyle(.iconOnly)
                }
                .disabled(model.selectedProject == nil)
                .keyboardShortcut("n", modifiers: .command)
                .accessibilityLabel("New Thread")
                .accessibilityIdentifier("sidebar-new-thread")
                .help("New Thread")
            }

            if isWorkspaceInspectorPresented,
                horizontalSizeClass == .regular,
                !dynamicTypeSize.isAccessibilitySize
            {
                ToolbarItem(placement: .topBarPinnedTrailing) {
                    Button {
                        isWorkspaceInspectorPresented = false
                    } label: {
                        Label("Hide Workspace Tools", systemImage: "sidebar.trailing")
                            .labelStyle(.iconOnly)
                    }
                    .keyboardShortcut("i", modifiers: [.control, .command])
                    .accessibilityLabel("Hide Workspace Tools")
                    .accessibilityValue(String(localized: "Shown"))
                    .accessibilityIdentifier("workspace-tools-close")
                    .help("Hide Workspace Tools")
                }
            } else if !isWorkspaceInspectorPresented {
                ToolbarItem(placement: .topBarPinnedTrailing) {
                    Button {
                        isWorkspaceInspectorPresented = true
                    } label: {
                        Label("Show Workspace Tools", systemImage: "sidebar.trailing")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(Color.primary)
                    }
                    .disabled(model.selectedProject == nil)
                    .keyboardShortcut("i", modifiers: [.control, .command])
                    .help("Show Workspace Tools")
                    .accessibilityValue(String(localized: "Hidden"))
                    .accessibilityIdentifier("workspace-tools-toggle")
                }
            }
        }
        .inspector(isPresented: trailingInspectorPresented) {
            WorkspaceInspectorView(
                selection: selectedToolBinding,
                isPresented: $isWorkspaceInspectorPresented,
                openPlan: openInspectorPlan
            )
            .splitPaneResizeAffordance(edge: .leading)
            .inspectorColumnWidth(min: 320, ideal: 380, max: 480)
        }
        .sheet(isPresented: accessibilityInspectorPresented, onDismiss: presentPendingAccessibilityPlan) {
            WorkspaceInspectorView(
                selection: selectedToolBinding,
                isPresented: $isWorkspaceInspectorPresented,
                openPlan: openInspectorPlan
            )
            .environment(\.horizontalSizeClass, .compact)
            .presentationSizing(.page)
        }
        .fullScreenCover(item: $selectedInspectorPlan, onDismiss: restoreInspectorAfterPlan) { plan in
            PlanReaderView(plan: plan)
        }
        .onChange(of: model.selectedProjectID) { _, projectID in
            if projectID == nil {
                isWorkspaceInspectorPresented = false
                selectedInspectorPlan = nil
                pendingAccessibilityInspectorPlan = nil
                reopensInspectorAfterPlan = false
            }
        }
    }

    private var isThreadSidebarVisible: Bool {
        columnVisibility != .detailOnly
    }

    private func beginNewThread() {
        guard let projectID = model.selectedProjectID else { return }
        Task { await model.beginNewThread(in: projectID) }
    }

    private var navigationTitle: String {
        if let task = model.selectedTask {
            return task.title
        }
        if model.selectedProject != nil {
            return String(localized: "New Thread")
        }
        return String(localized: "SlopLink")
    }

    private var emptyConversationState: EmptyConversationState {
        if model.selectedProject == nil { return .chooseProject }
        if model.selectedTask == nil { return .newThread }
        return .openThread
    }

    private var conversationIsWorking: Bool {
        model.isSendingComposer || model.selectedTask?.status == .running
    }

    private var conversationWorkStartedAt: Date? {
        guard let task = model.selectedTask else { return nil }
        return task.latestTurnStartedAt
            ?? task.latestTurnRequestedAt
            ?? task.sessionUpdatedAt
            ?? task.latestUserMessageAt
    }

    private var conversationVisualContext: ConversationVisualContext {
        ConversationVisualContext(
            reasoningEffort: model.effectiveComposerReasoningEffort ?? .high,
            modelFamily: ModelVisualFamily(
                providerDriver: model.activeComposerProviderDriver,
                modelIdentifier: model.effectiveComposerModel ?? model.selectedTask?.model,
                displayName: model.effectiveComposerModelOption?.displayName
            ),
            providerName: model.activeComposerProviderDisplayName
        )
    }

    private func copyToComposer(_ text: String) {
        if model.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.composerText = text
        } else {
            model.composerText += "\n\n\(text)"
        }
    }

    private func openCheckpointChanges(_ item: TimelineItem) {
        guard let rawTurnCount = item.metadata["t3_checkpoint_turn_count"],
            let turnCount = Int(rawTurnCount),
            turnCount > 0
        else { return }
        selectedToolRawValue = InspectorTab.changes.rawValue
        isWorkspaceInspectorPresented = true
        Task {
            _ = await model.loadTurnDiff(
                taskID: item.taskID,
                checkpointTurnCount: turnCount
            )
        }
    }

    private func openInspectorPlan(_ plan: TimelineItem) {
        if dynamicTypeSize.isAccessibilitySize, isWorkspaceInspectorPresented {
            pendingAccessibilityInspectorPlan = plan
            reopensInspectorAfterPlan = true
            isWorkspaceInspectorPresented = false
        } else {
            selectedInspectorPlan = plan
        }
    }

    private func presentPendingAccessibilityPlan() {
        guard let plan = pendingAccessibilityInspectorPlan else { return }
        pendingAccessibilityInspectorPlan = nil
        guard model.selectedTaskID == plan.taskID else {
            reopensInspectorAfterPlan = false
            return
        }
        selectedInspectorPlan = plan
    }

    private func restoreInspectorAfterPlan() {
        guard reopensInspectorAfterPlan else { return }
        reopensInspectorAfterPlan = false
        if model.selectedProject != nil {
            isWorkspaceInspectorPresented = true
        }
    }

    private func openChatURL(_ url: URL) -> OpenURLAction.Result {
        guard let project = model.selectedProject else { return .systemAction }
        let roots = [model.selectedTask?.workingDirectory, project.rootPath].compactMap { $0 }
        guard
            let link = ChatFileLink.resolve(
                url,
                projectRoots: roots,
                projectName: project.name
            )
        else {
            return .systemAction
        }

        selectedToolRawValue = InspectorTab.files.rawValue
        isWorkspaceInspectorPresented = true
        Task { await model.openFileLink(link) }
        return .handled
    }
}

enum ConversationEntry: Identifiable, Equatable {
    case timeline(TimelineItem)
    case approval(ApprovalRequest)
    case userInput(UserInputRequest)

    var id: String {
        switch self {
        case .timeline(let item): "timeline-\(item.id)"
        case .approval(let approval): "approval-\(approval.id)"
        case .userInput(let request): "user-input-\(request.id)"
        }
    }

    var createdAt: Date {
        switch self {
        case .timeline(let item): item.createdAt
        case .approval(let approval): approval.createdAt
        case .userInput(let request): request.createdAt
        }
    }

    var tailRevision: ConversationTailRevision {
        switch self {
        case .timeline(let item):
            ConversationTailRevision(
                id: id,
                contentLength: item.body.utf8.count,
                state: item.state
            )
        case .approval, .userInput:
            ConversationTailRevision(id: id, contentLength: 0, state: nil)
        }
    }

    static func isOrderedBefore(_ lhs: ConversationEntry, _ rhs: ConversationEntry) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id < rhs.id
    }
}

struct ConversationProjectionInput: Equatable {
    let items: [TimelineItem]
    let approvals: [ApprovalRequest]
    let userInputRequests: [UserInputRequest]
}

enum ConversationProjectionUpdate: Equatable {
    case unchanged
    case incremental
    case rebuilt
}

/// A stable, indexed projection of the conversation. Streaming upserts replace
/// only their existing entry. Sorting and full mapping are reserved for an
/// actual snapshot/reorder; ordinary appends extend the existing ordered list.
struct ConversationProjection {
    private(set) var entries: [ConversationEntry]
    private(set) var entryIDs: [String]
    private(set) var approvalIDs: [String]
    private(set) var userInputRequestIDs: [String]

    private var items: [TimelineItem]
    private var approvals: [ApprovalRequest]
    private var userInputRequests: [UserInputRequest]
    private var entryIndexByID: [String: Int]

    init(
        items: [TimelineItem],
        approvals: [ApprovalRequest],
        userInputRequests: [UserInputRequest] = []
    ) {
        self.items = items
        self.approvals = approvals
        self.userInputRequests = userInputRequests
        entries =
            items.map(ConversationEntry.timeline)
            + approvals.map(ConversationEntry.approval)
            + userInputRequests.map(ConversationEntry.userInput)
        entries.sort(by: ConversationEntry.isOrderedBefore)
        entryIDs = entries.map(\.id)
        approvalIDs = approvals.map(\.id)
        userInputRequestIDs = userInputRequests.map(\.id)
        entryIndexByID = [:]
        rebuildIndices()
    }

    func matches(
        items: [TimelineItem],
        approvals: [ApprovalRequest],
        userInputRequests: [UserInputRequest]
    ) -> Bool {
        self.items == items
            && self.approvals == approvals
            && self.userInputRequests == userInputRequests
    }

    @discardableResult
    mutating func update(
        items newItems: [TimelineItem],
        approvals newApprovals: [ApprovalRequest],
        userInputRequests newUserInputRequests: [UserInputRequest] = []
    ) -> ConversationProjectionUpdate {
        guard
            !matches(
                items: newItems,
                approvals: newApprovals,
                userInputRequests: newUserInputRequests
            )
        else {
            return .unchanged
        }

        guard Self.isStablePrefix(items, of: newItems),
            Self.isStablePrefix(approvals, of: newApprovals),
            Self.isStablePrefix(userInputRequests, of: newUserInputRequests)
        else {
            items = newItems
            approvals = newApprovals
            userInputRequests = newUserInputRequests
            rebuildEntries()
            return .rebuilt
        }

        for index in items.indices where items[index] != newItems[index] {
            let item = newItems[index]
            if let entryIndex = entryIndexByID["timeline-\(item.id)"] {
                entries[entryIndex] = .timeline(item)
            }
        }
        for index in approvals.indices where approvals[index] != newApprovals[index] {
            let approval = newApprovals[index]
            if let entryIndex = entryIndexByID["approval-\(approval.id)"] {
                entries[entryIndex] = .approval(approval)
            }
        }
        for index in userInputRequests.indices
        where userInputRequests[index] != newUserInputRequests[index] {
            let request = newUserInputRequests[index]
            if let entryIndex = entryIndexByID["user-input-\(request.id)"] {
                entries[entryIndex] = .userInput(request)
            }
        }

        var appendedEntries: [ConversationEntry] = []
        appendedEntries.reserveCapacity(
            (newItems.count - items.count) + (newApprovals.count - approvals.count)
                + (newUserInputRequests.count - userInputRequests.count)
        )
        appendedEntries.append(
            contentsOf: newItems.dropFirst(items.count).map(ConversationEntry.timeline)
        )
        appendedEntries.append(
            contentsOf: newApprovals.dropFirst(approvals.count).map(ConversationEntry.approval)
        )
        appendedEntries.append(
            contentsOf:
                newUserInputRequests
                .dropFirst(userInputRequests.count)
                .map(ConversationEntry.userInput)
        )

        items = newItems
        let approvalsChanged = approvals != newApprovals
        approvals = newApprovals
        if approvalsChanged {
            approvalIDs = newApprovals.map(\.id)
        }
        let userInputRequestsChanged = userInputRequests != newUserInputRequests
        userInputRequests = newUserInputRequests
        if userInputRequestsChanged {
            userInputRequestIDs = newUserInputRequests.map(\.id)
        }

        if !appendedEntries.isEmpty {
            appendedEntries.sort(by: ConversationEntry.isOrderedBefore)
            entries = Self.merge(entries, appendedEntries)
            entryIDs = entries.map(\.id)
            rebuildIndices()
        }
        return .incremental
    }

    private mutating func rebuildEntries() {
        entries =
            items.map(ConversationEntry.timeline)
            + approvals.map(ConversationEntry.approval)
            + userInputRequests.map(ConversationEntry.userInput)
        entries.sort(by: ConversationEntry.isOrderedBefore)
        entryIDs = entries.map(\.id)
        approvalIDs = approvals.map(\.id)
        userInputRequestIDs = userInputRequests.map(\.id)
        rebuildIndices()
    }

    private mutating func rebuildIndices() {
        entryIndexByID.removeAll(keepingCapacity: true)
        entryIndexByID.reserveCapacity(entries.count)
        for (index, entry) in entries.enumerated() {
            entryIndexByID[entry.id] = index
        }
    }

    private static func isStablePrefix(
        _ oldItems: [TimelineItem],
        of newItems: [TimelineItem]
    ) -> Bool {
        guard oldItems.count <= newItems.count else { return false }
        for index in oldItems.indices {
            guard oldItems[index].id == newItems[index].id,
                oldItems[index].createdAt == newItems[index].createdAt
            else { return false }
        }
        return true
    }

    private static func isStablePrefix(
        _ oldApprovals: [ApprovalRequest],
        of newApprovals: [ApprovalRequest]
    ) -> Bool {
        guard oldApprovals.count <= newApprovals.count else { return false }
        for index in oldApprovals.indices {
            guard oldApprovals[index].id == newApprovals[index].id,
                oldApprovals[index].createdAt == newApprovals[index].createdAt
            else { return false }
        }
        return true
    }

    private static func isStablePrefix(
        _ oldRequests: [UserInputRequest],
        of newRequests: [UserInputRequest]
    ) -> Bool {
        guard oldRequests.count <= newRequests.count else { return false }
        for index in oldRequests.indices {
            guard oldRequests[index].id == newRequests[index].id,
                oldRequests[index].createdAt == newRequests[index].createdAt
            else { return false }
        }
        return true
    }

    private static func merge(
        _ existing: [ConversationEntry],
        _ appended: [ConversationEntry]
    ) -> [ConversationEntry] {
        var merged: [ConversationEntry] = []
        merged.reserveCapacity(existing.count + appended.count)
        var existingIndex = 0
        var appendedIndex = 0

        while existingIndex < existing.count, appendedIndex < appended.count {
            if ConversationEntry.isOrderedBefore(
                existing[existingIndex],
                appended[appendedIndex]
            ) {
                merged.append(existing[existingIndex])
                existingIndex += 1
            } else {
                merged.append(appended[appendedIndex])
                appendedIndex += 1
            }
        }
        if existingIndex < existing.count {
            merged.append(contentsOf: existing[existingIndex...])
        }
        if appendedIndex < appended.count {
            merged.append(contentsOf: appended[appendedIndex...])
        }
        return merged
    }
}

@MainActor
private final class ConversationProjectionStore: ObservableObject {
    private(set) var projection: ConversationProjection
    @Published private var revision: UInt64 = 0

    init(
        items: [TimelineItem],
        approvals: [ApprovalRequest],
        userInputRequests: [UserInputRequest]
    ) {
        projection = ConversationProjection(
            items: items,
            approvals: approvals,
            userInputRequests: userInputRequests
        )
    }

    func update(_ input: ConversationProjectionInput) {
        guard
            !projection.matches(
                items: input.items,
                approvals: input.approvals,
                userInputRequests: input.userInputRequests
            )
        else {
            return
        }
        projection.update(
            items: input.items,
            approvals: input.approvals,
            userInputRequests: input.userInputRequests
        )
        revision &+= 1
    }
}

struct ConversationTailRevision: Equatable {
    let id: String
    let contentLength: Int
    let state: TimelineState?
}

private struct ConversationScrollMetrics: Equatable {
    let isNearTail: Bool
    let contentHeight: CGFloat
    let contentOffsetY: CGFloat
}

private enum EmptyConversationState: Equatable {
    case chooseProject
    case newThread
    case openThread
}

private struct ConversationVisualContext: Equatable {
    let reasoningEffort: ReasoningEffort
    let modelFamily: ModelVisualFamily
    let providerName: String
}

private struct ThreadCheckpointFile: Decodable, Identifiable, Equatable {
    var id: String { path }
    let path: String
    let kind: String
    let additions: Int
    let deletions: Int

    var systemImage: String {
        switch kind {
        case "added", "add": "doc.badge.plus"
        case "deleted", "delete": "doc.badge.minus"
        case "renamed", "rename": "arrow.trianglehead.swap"
        default: "doc.text"
        }
    }
}

@MainActor
private final class ConversationScrollCoordinator {
    var preservedReadingOffsetY: CGFloat = 0
    var followTask: Task<Void, Never>?
}

private struct ConversationView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let items: [TimelineItem]
    let approvals: [ApprovalRequest]
    let userInputRequests: [UserInputRequest]
    let isWorking: Bool
    let workStartedAt: Date?
    let bottomContentInset: CGFloat
    let emptyState: EmptyConversationState
    let visualContext: ConversationVisualContext
    let copyToComposer: (String) -> Void
    let openChanges: (TimelineItem) -> Void
    @StateObject private var projectionStore: ConversationProjectionStore
    @State private var followsTail = true
    @State private var isUserScrolling = false
    @State private var hasUnseenActivity = false
    @State private var hasHydratedEntries = false
    @State private var hasObservedInitialTail = false
    @State private var knownEntryIDs = Set<String>()
    @State private var localWorkStartedAt: Date?
    @State private var scrollPosition = ScrollPosition(idType: String.self)
    @State private var scrollCoordinator = ConversationScrollCoordinator()
    private let bottomAnchorID = "conversation-bottom-anchor"
    private let tailThreshold: CGFloat = 72

    init(
        items: [TimelineItem],
        approvals: [ApprovalRequest],
        userInputRequests: [UserInputRequest],
        isWorking: Bool,
        workStartedAt: Date?,
        bottomContentInset: CGFloat,
        emptyState: EmptyConversationState,
        visualContext: ConversationVisualContext,
        copyToComposer: @escaping (String) -> Void,
        openChanges: @escaping (TimelineItem) -> Void
    ) {
        self.items = items
        self.approvals = approvals
        self.userInputRequests = userInputRequests
        self.isWorking = isWorking
        self.workStartedAt = workStartedAt
        self.bottomContentInset = bottomContentInset
        self.emptyState = emptyState
        self.visualContext = visualContext
        self.copyToComposer = copyToComposer
        self.openChanges = openChanges
        _localWorkStartedAt = State(
            initialValue: isWorking ? (workStartedAt ?? Date()) : nil
        )
        _projectionStore = StateObject(
            wrappedValue: ConversationProjectionStore(
                items: items,
                approvals: approvals,
                userInputRequests: userInputRequests
            )
        )
    }

    private var reducesMotion: Bool {
        reduceMotion || conversationMotionTestOverride
    }

    var body: some View {
        let projectionInput = ConversationProjectionInput(
            items: items,
            approvals: approvals,
            userInputRequests: userInputRequests
        )
        let currentEntries = projectionStore.projection.entries
        let currentEntryIDs = projectionStore.projection.entryIDs
        let currentTailRevision = conversationTailRevision(
            entries: currentEntries,
            isWorking: isWorking
        )
        let currentApprovalIDs = projectionStore.projection.approvalIDs
        let currentUserInputRequestIDs = projectionStore.projection.userInputRequestIDs

        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView {
                        if currentEntries.isEmpty, !isWorking {
                            EmptyConversationView(state: emptyState)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: max(0, geometry.size.height - bottomContentInset))
                        } else {
                            LazyVStack(alignment: .leading, spacing: 16) {
                                ForEach(currentEntries) { entry in
                                    ConversationEntryArrival(
                                        animatesArrival: followsTail
                                            && hasHydratedEntries
                                            && !knownEntryIDs.contains(entry.id)
                                    ) {
                                        entryContent(entry)
                                    }
                                }
                                if isWorking {
                                    WorkingTimelineIndicator(
                                        startedAt: workStartedAt ?? localWorkStartedAt,
                                        providerName: visualContext.providerName
                                    )
                                    .id("working-indicator-row")
                                }
                            }
                            .frame(maxWidth: 800)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 16 : 28)
                            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 20 : 26)
                        }

                        Color.clear
                            .frame(height: bottomContentInset)
                            .id(bottomAnchorID)
                            .accessibilityHidden(true)
                    }
                    .contentMargins(.bottom, bottomContentInset, for: .scrollIndicators)
                    .scrollPosition($scrollPosition)
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .defaultScrollAnchor(.bottom, for: .alignment)
                    .defaultScrollAnchor(
                        followsTail ? .bottom : .top,
                        for: .sizeChanges
                    )
                    .scrollDismissesKeyboard(.interactively)
                    .accessibilityIdentifier("conversation-scroll")
                    .accessibilityValue(
                        followsTail
                            ? String(localized: "Following latest activity")
                            : String(localized: "Reading earlier activity")
                    )
                    .onScrollGeometryChange(for: ConversationScrollMetrics.self) { scrollGeometry in
                        ConversationScrollMetrics(
                            isNearTail: isGeometryNearTail(scrollGeometry),
                            contentHeight: scrollGeometry.contentSize.height,
                            contentOffsetY: scrollGeometry.contentOffset.y
                        )
                    } action: { oldMetrics, newMetrics in
                        let contentHeightIsStable =
                            abs(
                                newMetrics.contentHeight - oldMetrics.contentHeight
                            ) < 0.5
                        if contentHeightIsStable {
                            scrollCoordinator.preservedReadingOffsetY = newMetrics.contentOffsetY
                        } else if !followsTail,
                            !isUserScrolling,
                            abs(
                                newMetrics.contentOffsetY
                                    - scrollCoordinator.preservedReadingOffsetY
                            ) > 0.5
                        {
                            restoreReadingPosition(
                                to: scrollCoordinator.preservedReadingOffsetY
                            )
                        }
                        if newMetrics.isNearTail {
                            if followsTail {
                                hasUnseenActivity = false
                            }
                        }
                    }
                    .onScrollPhaseChange { _, newPhase, context in
                        updateScrollOwnership(
                            for: newPhase,
                            phaseIsNearTail: isGeometryNearTail(context.geometry)
                        )
                    }

                    if hasUnseenActivity {
                        latestActivityButton(proxy: proxy)
                            .padding(.trailing, dynamicTypeSize.isAccessibilitySize ? 16 : 28)
                            .padding(.bottom, bottomContentInset + 12)
                            .transition(
                                reducesMotion
                                    ? .opacity
                                    : .move(edge: .bottom)
                                        .combined(with: .opacity)
                                        .combined(with: .scale(scale: 0.94, anchor: .bottom))
                            )
                    }
                }
                .animation(
                    reducesMotion ? nil : .spring(response: 0.34, dampingFraction: 0.88),
                    value: hasUnseenActivity
                )
                .onAppear {
                    projectionStore.update(projectionInput)
                    knownEntryIDs = Set(currentEntryIDs)
                    hasHydratedEntries = !currentEntryIDs.isEmpty
                    hasObservedInitialTail = currentTailRevision != nil
                }
                .onChange(of: projectionInput) { _, input in
                    projectionStore.update(input)
                }
                .onChange(of: currentEntryIDs) { _, newIDs in
                    if !hasHydratedEntries, !newIDs.isEmpty {
                        hasHydratedEntries = true
                    }
                    knownEntryIDs = Set(newIDs)
                }
                .onChange(of: currentTailRevision) { oldRevision, newRevision in
                    handleTailRevision(
                        oldRevision,
                        newRevision,
                        proxy: proxy
                    )
                }
                .onChange(of: isWorking) { _, working in
                    localWorkStartedAt = working ? (workStartedAt ?? Date()) : nil
                }
                .onChange(of: workStartedAt) { _, startedAt in
                    guard isWorking, let startedAt else { return }
                    localWorkStartedAt = startedAt
                }
                .onChange(of: bottomContentInset) { oldValue, newValue in
                    guard newValue > oldValue,
                        followsTail,
                        !isUserScrolling
                    else { return }
                    scheduleTailFollow(
                        proxy: proxy,
                        delayMilliseconds: 16,
                        animated: false
                    )
                }
                .onChange(of: currentApprovalIDs) { oldValue, newValue in
                    guard newValue.count > oldValue.count,
                        let newest = approvals.max(by: { $0.createdAt < $1.createdAt })
                    else { return }
                    UIAccessibility.post(
                        notification: .announcement,
                        argument: String(localized: "Approval required: \(newest.title)")
                    )
                }
                .onChange(of: currentUserInputRequestIDs) { oldValue, newValue in
                    guard newValue.count > oldValue.count,
                        let newest = userInputRequests.max(by: {
                            $0.createdAt < $1.createdAt
                        })
                    else { return }
                    let firstQuestion =
                        newest.questions.first?.question
                        ?? String(localized: "Answers are required")
                    UIAccessibility.post(
                        notification: .announcement,
                        argument: String(localized: "User input needed: \(firstQuestion)")
                    )
                }
                .onDisappear {
                    scrollCoordinator.followTask?.cancel()
                    scrollCoordinator.followTask = nil
                }
            }
        }
    }

    private func conversationTailRevision(
        entries: [ConversationEntry],
        isWorking: Bool
    ) -> ConversationTailRevision? {
        guard isWorking else { return entries.last?.tailRevision }
        let last = entries.last?.tailRevision
        return ConversationTailRevision(
            id: "working-indicator-row:\(last?.id ?? "empty")",
            contentLength: last?.contentLength ?? 0,
            state: last?.state ?? .streaming
        )
    }

    @ViewBuilder
    private func entryContent(_ entry: ConversationEntry) -> some View {
        switch entry {
        case .timeline(let item):
            TimelineCard(
                item: item,
                visualContext: item.usesConversationVisualStyle ? visualContext : nil,
                providerName: visualContext.providerName,
                copyToComposer: copyToComposer,
                openChanges: openChanges
            )
            .equatable()
        case .approval(let approval):
            InlineApprovalCard(approval: approval)
        case .userInput(let request):
            InlineUserInputCard(request: request)
        }
    }

    private func handleTailRevision(
        _ oldRevision: ConversationTailRevision?,
        _ newRevision: ConversationTailRevision?,
        proxy: ScrollViewProxy
    ) {
        guard newRevision != nil else {
            hasObservedInitialTail = false
            return
        }
        guard hasObservedInitialTail else {
            hasObservedInitialTail = true
            if followsTail {
                scheduleTailFollow(
                    proxy: proxy,
                    delayMilliseconds: 16,
                    animated: false
                )
            }
            return
        }

        if followsTail, !isUserScrolling {
            let appendedEntry = oldRevision?.id != newRevision?.id
            scheduleTailFollow(
                proxy: proxy,
                delayMilliseconds: appendedEntry ? 20 : 16,
                animated: appendedEntry
            )
        } else {
            hasUnseenActivity = true
        }
    }

    private func isGeometryNearTail(_ geometry: ScrollGeometry) -> Bool {
        let bottomEdge = geometry.contentOffset.y + geometry.containerSize.height
        return geometry.contentSize.height - bottomEdge <= tailThreshold
    }

    private func updateScrollOwnership(
        for phase: ScrollPhase,
        phaseIsNearTail: Bool
    ) {
        switch phase {
        case .tracking, .interacting, .decelerating:
            isUserScrolling = true
        case .idle:
            let endedUserScroll = isUserScrolling
            isUserScrolling = false
            if endedUserScroll {
                followsTail = phaseIsNearTail
                if phaseIsNearTail {
                    hasUnseenActivity = false
                }
            }
        case .animating:
            break
        @unknown default:
            isUserScrolling = false
        }
    }

    private func restoreReadingPosition(to contentOffsetY: CGFloat) {
        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            scrollPosition.scrollTo(y: contentOffsetY)
        }
    }

    private func scheduleTailFollow(
        proxy: ScrollViewProxy,
        delayMilliseconds: Int,
        animated: Bool
    ) {
        guard scrollCoordinator.followTask == nil else { return }
        scrollCoordinator.followTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            guard !Task.isCancelled else {
                scrollCoordinator.followTask = nil
                return
            }
            scrollCoordinator.followTask = nil
            guard followsTail, !isUserScrolling else { return }
            if reducesMotion || !animated {
                var transaction = Transaction()
                transaction.animation = nil
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(bottomAnchorID, anchor: .bottom)
                }
            } else {
                withAnimation(.smooth(duration: 0.20)) {
                    proxy.scrollTo(bottomAnchorID, anchor: .bottom)
                }
            }
        }
    }

    private func latestActivityButton(proxy: ScrollViewProxy) -> some View {
        Button {
            scrollCoordinator.followTask?.cancel()
            scrollCoordinator.followTask = nil
            followsTail = true
            hasUnseenActivity = false
            if reducesMotion {
                proxy.scrollTo(bottomAnchorID, anchor: .bottom)
            } else {
                withAnimation(.smooth(duration: 0.30)) {
                    proxy.scrollTo(bottomAnchorID, anchor: .bottom)
                }
            }
        } label: {
            Label("New activity", systemImage: "arrow.down")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(.regularMaterial, in: Capsule())
                .overlay {
                    Capsule()
                        .stroke(Color(uiColor: .separator).opacity(0.28), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Scroll to the newest conversation activity")
        .accessibilityIdentifier("conversation-new-activity")
    }
}

private struct ConversationEntryArrival<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let content: () -> Content
    @State private var animatesArrival: Bool
    @State private var hasSettled = false

    private var reducesMotion: Bool {
        reduceMotion || conversationMotionTestOverride
    }

    init(
        animatesArrival: Bool,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.content = content
        _animatesArrival = State(initialValue: animatesArrival)
    }

    var body: some View {
        let presentsFromNudge = animatesArrival && !reducesMotion && !hasSettled
        content()
            .opacity(presentsFromNudge ? 0 : 1)
            .offset(y: presentsFromNudge ? 12 : 0)
            .scaleEffect(
                presentsFromNudge ? 0.985 : 1,
                anchor: .bottom
            )
            .onAppear {
                guard !hasSettled else { return }
                guard animatesArrival, !reducesMotion else {
                    hasSettled = true
                    return
                }
                withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                    hasSettled = true
                }
            }
    }
}

extension TimelineItem {
    fileprivate var usesConversationVisualStyle: Bool {
        state == .streaming && (kind == .assistantMessage || kind == .reasoning)
    }
}

enum ChatTimelinePresentation {
    static func title(for kind: TimelineKind) -> String {
        switch kind {
        case .userMessage: String(localized: "You")
        case .assistantMessage: String(localized: "Codex")
        case .reasoning: String(localized: "Reasoning summary")
        case .command: String(localized: "Command")
        case .commandOutput: String(localized: "Output")
        case .fileChange: String(localized: "File change")
        case .mcpToolCall: String(localized: "MCP tool")
        case .dynamicToolCall: String(localized: "Tool")
        case .collaboration: String(localized: "Collaboration")
        case .webSearch: String(localized: "Web search")
        case .imageView: String(localized: "Image view")
        case .plan: String(localized: "Plan")
        case .approval: String(localized: "Approval")
        case .notice: String(localized: "Host")
        case .error: String(localized: "Error")
        }
    }

    static func systemImage(for kind: TimelineKind) -> String {
        switch kind {
        case .userMessage: "person.crop.circle"
        case .assistantMessage: "sparkles"
        case .reasoning: "brain.head.profile"
        case .command, .commandOutput: "terminal"
        case .fileChange: "doc.badge.gearshape"
        case .mcpToolCall: "shippingbox"
        case .dynamicToolCall: "wrench.and.screwdriver"
        case .collaboration: "person.2"
        case .webSearch: "magnifyingglass"
        case .imageView: "photo"
        case .plan: "list.bullet.clipboard"
        case .approval: "checkmark.shield"
        case .notice: "info.circle"
        case .error: "exclamationmark.triangle"
        }
    }
}

private struct EmptyConversationView: View {
    let state: EmptyConversationState

    var body: some View {
        switch state {
        case .chooseProject:
            ContentUnavailableView {
                Label("Choose a project", systemImage: "folder")
            }
        case .newThread:
            ContentUnavailableView {
                Label("New Thread", systemImage: "square.and.pencil")
            } description: {
                Text("Select a thread in the sidebar to continue, or send a message to start a new one.")
            }
            .accessibilityIdentifier("new-thread-empty-state")
        case .openThread:
            ContentUnavailableView {
                Label("No Messages Yet", systemImage: "bubble.left")
            } description: {
                Text("This thread is open and ready for a message.")
            }
            .accessibilityIdentifier("open-empty-thread-state")
        }
    }
}

private struct TimelineCard: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let item: TimelineItem
    let visualContext: ConversationVisualContext?
    let providerName: String
    let copyToComposer: (String) -> Void
    let openChanges: (TimelineItem) -> Void
    @State private var isExpanded = false
    @State private var showsChangedFiles = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item
            && lhs.visualContext == rhs.visualContext
            && lhs.providerName == rhs.providerName
    }

    var body: some View {
        Group {
            if item.kind == .plan {
                ChatPlanCard(plan: item)
            } else if isActivity {
                activityRow
            } else {
                messageRow
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("timeline-item-\(item.id)")
    }

    private var messageRow: some View {
        HStack(alignment: .top, spacing: 0) {
            if isUser { Spacer(minLength: 24) }
            messageBubble
            if !isUser { Spacer(minLength: 0) }
        }
    }

    @ViewBuilder
    private var messageBubble: some View {
        if isUser {
            messageContent
                .contextMenu {
                    Button("Copy to composer", systemImage: "doc.on.doc") {
                        copyToComposer(item.body)
                    }
                }
                .accessibilityAction(named: "Copy to composer") {
                    copyToComposer(item.body)
                }
        } else {
            messageContent
        }
    }

    private var messageContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !isUser {
                Label(title, systemImage: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(messageHeaderColor)
            }
            if item.kind == .assistantMessage {
                ChatMarkdownView(
                    source: item.body,
                    isStreaming: item.state == .streaming
                )
                if item.state == .streaming {
                    StreamingResponseNudge(
                        style: conversationVisualStyle,
                        providerName: providerName
                    )
                    .accessibilityIdentifier("streaming-response-\(item.id)")
                }
                if !checkpointFiles.isEmpty {
                    changedFilesCard
                }
            } else {
                Text(verbatim: item.body)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(isUser || isNotice ? 12 : 0)
        .background {
            if isUser || isNotice {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(item.kind == .error ? Color.red.opacity(0.07) : Color(uiColor: .secondarySystemBackground))
            }
        }
        .frame(maxWidth: isUser ? 620 : .infinity, alignment: .leading)
        .accessibilityElement(children: item.kind == .assistantMessage ? .contain : .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(item.body)
    }

    private var changedFilesCard: some View {
        DisclosureGroup(isExpanded: $showsChangedFiles) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(checkpointFiles) { file in
                    Button {
                        openChanges(item)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: file.systemImage)
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            Text(verbatim: file.path)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(verbatim: "+\(file.additions) −\(file.deletions)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.on.doc")
                    .foregroundStyle(.secondary)
                Text("Review changes")
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 8)
                Text(verbatim: "+\(checkpointAdditions) −\(checkpointDeletions)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .tint(.secondary)
        .padding(.horizontal, 10)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.22), lineWidth: 0.5)
        }
        .accessibilityIdentifier("assistant-changed-files-\(item.id)")
    }

    private var checkpointFiles: [ThreadCheckpointFile] {
        guard let encoded = item.metadata["t3_checkpoint_files"],
            let data = encoded.data(using: .utf8),
            let files = try? JSONDecoder().decode([ThreadCheckpointFile].self, from: data)
        else {
            return []
        }
        return files
    }

    private var checkpointAdditions: Int {
        checkpointFiles.reduce(0) { $0 + $1.additions }
    }

    private var checkpointDeletions: Int {
        checkpointFiles.reduce(0) { $0 + $1.deletions }
    }

    private var activityRow: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Group {
                if item.kind == .reasoning {
                    ChatMarkdownView(
                        source: item.body,
                        isStreaming: item.state == .streaming
                    )
                    .font(.callout)
                } else {
                    Text(verbatim: item.body)
                        .font(isMonospaced ? .system(.caption, design: .monospaced) : .callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 8)
            if let cwd = item.metadata["cwd"] {
                Text(cwd)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .textSelection(.enabled)
            }
            if let data = item.metadata["data"], !data.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tool data")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                    Text(verbatim: data)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        } label: {
            activityLabel
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(.secondary)
        .padding(.horizontal, 4)
        .background {
            if isLiveReasoning {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                conversationVisualStyle.glowColor.opacity(0.055),
                                conversationVisualStyle.accentColor.opacity(0.018),
                                Color.clear,
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
            }
        }
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                Divider().opacity(isLiveReasoning ? 0.20 : 0.45)
                if isLiveReasoning {
                    ReasoningActivityRail(
                        style: conversationVisualStyle,
                        reduceMotion: reduceMotion || conversationMotionTestOverride
                    )
                    .frame(height: 18)
                    .offset(y: 8)
                    .allowsHitTesting(false)
                }
            }
        }
        .accessibilityValue(activityAccessibilityValue)
    }

    @ViewBuilder
    private var activityLabel: some View {
        if dynamicTypeSize.isAccessibilitySize {
            stackedActivityLabel
        } else {
            ViewThatFits(in: .horizontal) {
                compactActivityLabel
                stackedActivityLabel
            }
        }
    }

    private var compactActivityLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .fixedSize()
                .frame(minWidth: 16, alignment: .leading)
            Text(item.title ?? title)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: true, vertical: true)
            if !isExpanded, !summary.isEmpty {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: true)
            }
            Spacer(minLength: 8)
            if item.state == .streaming {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityLabel("Updating")
            }
        }
        .foregroundStyle(.secondary)
    }

    private var stackedActivityLabel: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon)
                    .fixedSize()
                    .frame(minWidth: 20, alignment: .leading)
                Text(item.title ?? title)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                if item.state == .streaming {
                    ProgressView()
                        .accessibilityLabel("Updating")
                }
            }
            if !isExpanded, !summary.isEmpty {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(.secondary)
    }

    private var activityAccessibilityValue: String {
        switch item.state {
        case .pending: String(localized: "Pending")
        case .streaming: String(localized: "Updating")
        case .succeeded: String(localized: "Completed")
        case .failed: String(localized: "Failed")
        case .cancelled: String(localized: "Cancelled")
        }
    }

    private var isUser: Bool { item.kind == .userMessage }
    private var isNotice: Bool { item.kind == .notice || item.kind == .error }
    private var isLiveReasoning: Bool {
        item.kind == .reasoning && item.state == .streaming
    }

    private var messageHeaderColor: Color {
        if item.kind == .error { return .primary }
        if item.kind == .assistantMessage, item.state == .streaming {
            return conversationVisualStyle.accentColor
        }
        return .secondary
    }

    private var conversationVisualStyle: ReasoningVisualStyle {
        let visualContext =
            visualContext
            ?? ConversationVisualContext(
                reasoningEffort: .high,
                modelFamily: .generic,
                providerName: providerName
            )
        return ReasoningVisualStyle(
            effort: visualContext.reasoningEffort,
            modelFamily: visualContext.modelFamily,
            colorScheme: colorScheme
        )
    }

    private var isActivity: Bool {
        [
            .reasoning,
            .command,
            .commandOutput,
            .fileChange,
            .mcpToolCall,
            .dynamicToolCall,
            .collaboration,
            .webSearch,
            .imageView,
            .plan,
            .approval,
        ].contains(item.kind)
    }

    private var summary: String {
        item.body.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
    }

    private var title: String {
        item.kind == .assistantMessage
            ? providerName
            : ChatTimelinePresentation.title(for: item.kind)
    }

    private var icon: String {
        ChatTimelinePresentation.systemImage(for: item.kind)
    }

    private var isMonospaced: Bool {
        [.command, .commandOutput, .fileChange].contains(item.kind)
    }
}

private struct ReasoningActivityRail: View {
    let style: ReasoningVisualStyle
    let reduceMotion: Bool

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                style.baseColor.opacity(0.28),
                                style.secondaryColor.opacity(0.62),
                                style.accentColor.opacity(0.72),
                                style.highlightColor.opacity(0.36),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 2)

                ReasoningEnergyField(
                    style: style,
                    activeWidth: proxy.size.width,
                    barHeight: 3,
                    isDragging: false,
                    direction: -1,
                    reduceMotion: reduceMotion
                )
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .accessibilityHidden(true)
    }
}

struct WorkingTimelineIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let startedAt: Date?
    let providerName: String

    private var reducesMotion: Bool {
        reduceMotion || conversationMotionTestOverride
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 8) {
                workingDots
                Text(verbatim: statusText(at: context.date))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 24)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(providerName): \(statusText(at: context.date))")
        }
        .accessibilityIdentifier("conversation-working-indicator")
    }

    @ViewBuilder
    private var workingDots: some View {
        if reducesMotion {
            dots(time: 0)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 12.0)) { timeline in
                dots(time: timeline.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func dots(time: TimeInterval) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { index in
                let wave =
                    reducesMotion
                    ? (0.72 - (Double(index) * 0.16))
                    : (sin((time * 4.0) - (Double(index) * 0.82)) + 1) / 2
                Circle()
                    .fill(Color.secondary.opacity(0.30 + (wave * 0.48)))
                    .frame(width: 4, height: 4)
                    .scaleEffect(0.86 + (wave * 0.18))
            }
        }
        .accessibilityHidden(true)
    }

    private func statusText(at date: Date) -> String {
        guard let startedAt else { return String(localized: "Working…") }
        let duration = Self.duration(from: startedAt, to: date)
        return String.localizedStringWithFormat(
            String(localized: "Working for %@"),
            duration
        )
    }

    static func duration(from start: Date, to end: Date) -> String {
        let totalSeconds = max(0, Int(end.timeIntervalSince(start)))
        if totalSeconds < 60 { return "\(totalSeconds)s" }
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        if minutes < 60 { return "\(minutes)m \(seconds)s" }
        let hours = minutes / 60
        return "\(hours)h \(minutes % 60)m"
    }
}

private struct StreamingResponseNudge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let style: ReasoningVisualStyle
    let providerName: String

    private var reducesMotion: Bool {
        reduceMotion || conversationMotionTestOverride
    }

    var body: some View {
        Group {
            if reducesMotion {
                responseDots(time: 0)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { timeline in
                    responseDots(time: timeline.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .frame(height: 12, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(providerName) is responding")
    }

    private func responseDots(time: TimeInterval) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                let wave =
                    reducesMotion
                    ? 0.45
                    : (sin((time * 4.2) - (Double(index) * 0.72)) + 1) / 2
                Circle()
                    .fill(
                        style.accentColor.opacity(0.30 + (wave * 0.62))
                    )
                    .frame(width: 5, height: 5)
                    .scaleEffect(0.82 + (wave * 0.24))
            }
        }
    }
}

private var conversationMotionTestOverride: Bool {
    #if DEBUG
        ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_REDUCE_MOTION"] == "1"
    #else
        false
    #endif
}

enum ChatPlanDisposition: Equatable {
    case updating
    case ready
    case historical
    case implemented

    init(plan: TimelineItem) {
        if plan.metadata["implemented_at"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == false
        {
            self = .implemented
        } else if plan.state == .streaming {
            self = .updating
        } else if plan.metadata["actionable"] == "false" {
            self = .historical
        } else {
            self = .ready
        }
    }

    var presentsActions: Bool {
        self == .ready
    }

    var statusTitle: String {
        switch self {
        case .updating: String(localized: "Updating")
        case .ready: String(localized: "Ready")
        case .historical: String(localized: "Earlier plan")
        case .implemented: String(localized: "Implemented")
        }
    }
}

private struct ChatPlanCard: View {
    let plan: TimelineItem
    @State private var showsDetails = false
    @State private var isReaderPresented = false

    var body: some View {
        let disposition = ChatPlanDisposition(plan: plan)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                Label(
                    disposition == .implemented ? "Implemented plan" : "Proposed plan",
                    systemImage: disposition == .implemented
                        ? "checkmark.circle"
                        : "list.bullet.clipboard"
                )
                .font(.headline)
                .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(disposition.statusTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.thinMaterial, in: Capsule())
                FullScreenIconButton(
                    title: String(localized: "Open plan full screen"),
                    accessibilityIdentifier: "chat-plan-full-screen-\(plan.id)",
                    action: { isReaderPresented = true }
                )
            }

            DisclosureGroup(isExpanded: $showsDetails) {
                ChatMarkdownView(
                    source: plan.body,
                    isStreaming: plan.state == .streaming
                )
                .font(.callout)
                .padding(.top, 10)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(plan.title ?? String(localized: "Implementation plan"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    if !showsDetails, !summary.isEmpty {
                        Text(verbatim: summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .tint(.secondary)

            if disposition.presentsActions {
                Divider()

                PlanActionControls(
                    plan: plan,
                    identifierPrefix: "chat-plan-\(plan.id)"
                )
            }
        }
        .padding(16)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.accentColor.opacity(0.28), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .fullScreenCover(isPresented: $isReaderPresented) {
            PlanReaderView(plan: plan)
        }
    }

    private var summary: String {
        plan.body
            .split(separator: "\n", omittingEmptySubsequences: true)
            .first
            .map(String.init) ?? ""
    }
}

struct PlanReaderView: View {
    let plan: TimelineItem

    var body: some View {
        FullScreenSurfaceLayout(
            title: plan.title ?? String(localized: "Plan"),
            exitAccessibilityIdentifier: "plan-reader-close"
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: plan.title ?? String(localized: "Plan"))
                            .font(.title2.weight(.semibold))
                            .accessibilityHeading(.h1)
                        Text(plan.createdAt, format: .dateTime.day().month().year().hour().minute())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ChatMarkdownView(
                        source: plan.body,
                        isStreaming: plan.state == .streaming
                    )
                    .font(.body)
                }
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
            }
            .accessibilityIdentifier("plan-reader-content")
            .background(Color(uiColor: .systemBackground))
        }
    }
}

private struct PlanActionControls: View {
    @EnvironmentObject private var model: AppModel
    @FocusState private var isRefinementFocused: Bool
    let plan: TimelineItem
    let identifierPrefix: String
    @State private var refinement = ""
    @State private var isSubmitting = false

    init(plan: TimelineItem, identifierPrefix: String) {
        self.plan = plan
        self.identifierPrefix = identifierPrefix
    }

    var body: some View {
        if model.supportsPlanActions {
            VStack(alignment: .leading, spacing: 12) {
                refinementControls

                if !isTaskReady {
                    Text("Finish or stop the current turn before continuing this plan.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                implementButton
            }
        } else {
            Label(
                "Refine or implement this plan from T3 for now.",
                systemImage: "arrow.up.forward.app"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var refinementControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Continue refining")
                .font(.subheadline.weight(.semibold))

            HStack(alignment: .bottom, spacing: 10) {
                TextField("Describe what to change…", text: $refinement, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .focused($isRefinementFocused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .background(
                        Color(uiColor: .secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                    .accessibilityLabel("Plan refinement message")
                    .accessibilityIdentifier("\(identifierPrefix)-refinement-field")

                Button {
                    submit(
                        refinement,
                        planAction: .refine(planID: plan.id)
                    )
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .frame(width: 32, height: 32)
                        .background(Color.primary, in: Circle())
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .disabled(!canSendRefinement)
                .accessibilityLabel("Send plan refinement")
                .accessibilityIdentifier("\(identifierPrefix)-refinement-send")
            }
        }
    }

    private var implementButton: some View {
        Button {
            submit(
                String(localized: "Implement this plan."),
                planAction: .implement(planID: plan.id)
            )
        } label: {
            HStack(spacing: 8) {
                if isSubmitting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "hammer")
                }
                Text("Implement this plan")
                    .fontWeight(.semibold)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .disabled(!canSubmitPlanAction)
        .accessibilityIdentifier("\(identifierPrefix)-implement")
    }

    private var isTaskReady: Bool {
        guard model.selectedTaskID == plan.taskID,
            let task = model.selectedTask
        else { return false }
        return task.status != .running
            && task.status != .waitingForApproval
            && task.status != .awaitingInput
    }

    private var canSubmitPlanAction: Bool {
        model.canUseWorkspace && isTaskReady && !isSubmitting
    }

    private var canSendRefinement: Bool {
        canSubmitPlanAction
            && !refinement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit(
        _ prompt: String,
        planAction: T3PlanAction
    ) {
        let message = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, canSubmitPlanAction else { return }
        isRefinementFocused = false
        isSubmitting = true
        Task {
            let succeeded = await model.sendPlanFollowUp(
                message,
                planAction: planAction
            )
            isSubmitting = false
            if succeeded {
                refinement = ""
            }
        }
    }
}

private struct InlineUserInputCard: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let request: UserInputRequest
    @State private var selectedOptionLabels: [String: Set<String>] = [:]
    @State private var customAnswers: [String: String] = [:]
    @State private var isResolving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Label("User input needed", systemImage: "questionmark.bubble")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("Answer these questions")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHeading(.h3)
            }

            ForEach(request.questions) { question in
                questionSection(question)
            }

            submitControl
        }
        .padding(16)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .id("user-input-\(request.id)")
        .accessibilityIdentifier("user-input-\(request.id)")
    }

    private func questionSection(_ question: UserInputQuestion) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: question.header)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .fixedSize(horizontal: false, vertical: true)

            Text(verbatim: question.question)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)

            if question.multiSelect {
                Text("Select one or more options, or type a custom answer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !question.options.isEmpty {
                LazyVGrid(
                    columns: dynamicTypeSize.isAccessibilitySize
                        ? [GridItem(.flexible())]
                        : [GridItem(.adaptive(minimum: 160), spacing: 8)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                        optionButton(option, question: question)
                    }
                }
            }

            TextField(
                "Or type a custom answer",
                text: customAnswerBinding(for: question.id),
                axis: .vertical
            )
            .lineLimit(1...4)
            .textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(minHeight: 44)
            .background(
                Color(uiColor: .tertiarySystemFill),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color(uiColor: .separator).opacity(0.22), lineWidth: 0.5)
            }
            .accessibilityLabel("Custom answer for \(question.header)")
            .accessibilityIdentifier("user-input-\(request.id)-\(question.id)-custom")
        }
        .accessibilityElement(children: .contain)
    }

    private func optionButton(
        _ option: UserInputOption,
        question: UserInputQuestion
    ) -> some View {
        let selected =
            selectedOptionLabels[question.id, default: []].contains(option.label)
            && customAnswers[question.id, default: ""]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        return Button {
            if question.multiSelect {
                var selections = selectedOptionLabels[question.id, default: []]
                if selections.contains(option.label) {
                    selections.remove(option.label)
                } else {
                    selections.insert(option.label)
                }
                selectedOptionLabels[question.id] = selections
            } else {
                selectedOptionLabels[question.id] = [option.label]
            }
            customAnswers[question.id] = ""
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: option.label)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if !option.description.isEmpty {
                    Text(verbatim: option.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                selected ? Color.accentColor.opacity(0.12) : Color(uiColor: .tertiarySystemFill),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(
                        selected
                            ? Color.accentColor.opacity(0.58)
                            : Color(uiColor: .separator).opacity(0.22),
                        lineWidth: selected ? 1 : 0.5
                    )
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityLabel(option.label)
        .accessibilityValue(selected ? String(localized: "Selected") : "")
        .accessibilityHint(option.description)
    }

    private func customAnswerBinding(for questionID: String) -> Binding<String> {
        Binding(
            get: { customAnswers[questionID, default: ""] },
            set: { value in
                customAnswers[questionID] = value
                if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    selectedOptionLabels.removeValue(forKey: questionID)
                }
            }
        )
    }

    @ViewBuilder
    private var submitControl: some View {
        if isResolving {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Submitting answers…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Submitting answers")
        } else {
            Button {
                submit()
            } label: {
                Text("Submit answers")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .frame(maxWidth: .infinity, minHeight: 44)
            .disabled(effectiveAnswers == nil)
            .accessibilityHint(
                effectiveAnswers == nil
                    ? String(localized: "Answer every question before submitting")
                    : String(localized: "Send these answers to the thread")
            )
            .accessibilityIdentifier("user-input-\(request.id)-submit")
        }
    }

    private var effectiveAnswers: [String: UserInputAnswer]? {
        var answers: [String: UserInputAnswer] = [:]
        for question in request.questions {
            let custom = customAnswers[question.id, default: ""]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !custom.isEmpty {
                answers[question.id] = .text(custom)
                continue
            }
            let selected = selectedOptionLabels[question.id, default: []]
            if question.multiSelect {
                let ordered = question.options
                    .map(\.label)
                    .filter(selected.contains)
                if !ordered.isEmpty {
                    answers[question.id] = .selections(ordered)
                }
            } else if let selected = question.options.first(where: {
                selected.contains($0.label)
            }) {
                answers[question.id] = .text(selected.label)
            }
        }
        return request.normalizedAnswers(from: answers)
    }

    private func submit() {
        guard !isResolving, let answers = effectiveAnswers else { return }
        isResolving = true
        Task {
            _ = await model.resolve(request, answers: answers)
            isResolving = false
        }
    }
}

private struct InlineApprovalCard: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let approval: ApprovalRequest
    @State private var isResolving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            approvalHeader

            if let supportingDetail {
                Text(verbatim: supportingDetail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let command = approval.command, !command.isEmpty {
                commandSummary(command)
            }

            approvalMetadata
            decisionControls
        }
        .padding(16)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .id("approval-\(approval.id)")
        .accessibilityIdentifier("approval-\(approval.id)")
    }

    private var approvalHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    approvalTitle
                    Spacer(minLength: 8)
                    if let risk = approval.risk {
                        riskBadge(risk)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    approvalTitle
                    if let risk = approval.risk {
                        riskBadge(risk)
                    }
                }
            }

            Label(kindTitle, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }

    private var approvalTitle: some View {
        Text(verbatim: approval.title)
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHeading(.h3)
    }

    private func riskBadge(_ risk: ApprovalRisk) -> some View {
        Text(riskTitle(risk))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(riskColor(risk))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(riskColor(risk).opacity(0.11), in: Capsule())
    }

    private func commandSummary(_ command: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "terminal")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(verbatim: command)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Command")
        .accessibilityValue(command)
    }

    @ViewBuilder
    private var approvalMetadata: some View {
        if hasMetadata {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 5) {
                    workingDirectoryMetadata
                    expiryMetadata
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    workingDirectoryMetadata
                    Spacer(minLength: 0)
                    expiryMetadata
                }
            }
        }
    }

    @ViewBuilder
    private var workingDirectoryMetadata: some View {
        if let workingDirectory = approval.workingDirectory, !workingDirectory.isEmpty {
            Label {
                Text(verbatim: workingDirectory)
                    .font(.caption.monospaced())
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: "folder")
            }
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Working directory")
            .accessibilityValue(workingDirectory)
        }
    }

    @ViewBuilder
    private var expiryMetadata: some View {
        if let expiresAt = approval.expiresAt {
            Label {
                HStack(spacing: 3) {
                    Text("Expires")
                    Text(expiresAt, style: .relative)
                }
            } icon: {
                Image(systemName: "clock")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var decisionControls: some View {
        if isResolving {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Sending decision…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Sending approval decision")
        } else if allowedDecisions.isEmpty {
            Label("Unavailable", systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
        } else if dynamicTypeSize.isAccessibilitySize {
            stackedApprovalActions
        } else {
            ViewThatFits(in: .horizontal) {
                inlineApprovalActions
                stackedApprovalActions
            }
        }
    }

    private var inlineApprovalActions: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if allowedDecisions.contains(.deny) {
                denyButton(fullWidth: false)
            }
            ForEach(secondaryAllowDecisions, id: \.self) { decision in
                secondaryAllowButton(decision, fullWidth: false)
            }
            if let primaryAllowDecision {
                allowButton(primaryAllowDecision, fullWidth: false)
            }
        }
        .controlSize(.regular)
    }

    private var stackedApprovalActions: some View {
        VStack(spacing: 8) {
            if let primaryAllowDecision {
                allowButton(primaryAllowDecision, fullWidth: true)
            }
            ForEach(secondaryAllowDecisions, id: \.self) { decision in
                secondaryAllowButton(decision, fullWidth: true)
            }
            if allowedDecisions.contains(.deny) {
                denyButton(fullWidth: true)
            }
        }
        .controlSize(.regular)
    }

    private func denyButton(fullWidth: Bool) -> some View {
        Button {
            resolve(.deny)
        } label: {
            Text("Deny")
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(.primary)
        .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
        .contentShape(Rectangle())
    }

    private func secondaryAllowButton(_ decision: ApprovalDecision, fullWidth: Bool) -> some View {
        Button {
            resolve(decision)
        } label: {
            Text(decisionTitle(decision))
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(.primary)
        .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
        .contentShape(Rectangle())
    }

    private func allowButton(_ decision: ApprovalDecision, fullWidth: Bool) -> some View {
        Button {
            resolve(decision)
        } label: {
            Text(decisionTitle(decision))
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
        .contentShape(Rectangle())
    }

    private func resolve(_ decision: ApprovalDecision) {
        guard !isResolving else { return }
        isResolving = true
        Task {
            await model.resolve(approval, decision: decision)
            isResolving = false
        }
    }

    private var supportingDetail: String? {
        let detail = approval.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = approval.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !detail.isEmpty, detail.localizedCaseInsensitiveCompare(title) != .orderedSame else {
            return nil
        }
        return detail
    }

    private var hasMetadata: Bool {
        !(approval.workingDirectory ?? "").isEmpty || approval.expiresAt != nil
    }

    private var allowedDecisions: Set<ApprovalDecision> {
        approval.effectiveAllowedDecisions
    }

    private var primaryAllowDecision: ApprovalDecision? {
        if allowedDecisions.contains(.allowOnce) { return .allowOnce }
        if allowedDecisions.contains(.allowForSession) { return .allowForSession }
        return nil
    }

    private var secondaryAllowDecisions: [ApprovalDecision] {
        guard allowedDecisions.contains(.allowForSession), primaryAllowDecision != .allowForSession else {
            return []
        }
        return [.allowForSession]
    }

    private func decisionTitle(_ decision: ApprovalDecision) -> String {
        switch decision {
        case .allowOnce: String(localized: "Allow once")
        case .allowForSession: String(localized: "Allow for this session")
        case .deny: String(localized: "Deny")
        }
    }

    private var kindTitle: String {
        switch approval.kind {
        case .command: String(localized: "Command")
        case .fileRead: String(localized: "File read")
        case .fileAccess: String(localized: "File access")
        case .fileChange: String(localized: "File change")
        case .networkAccess: String(localized: "Network access")
        case .secretAccess: String(localized: "Secret access")
        case .externalAction: String(localized: "External action")
        }
    }

    private func riskTitle(_ risk: ApprovalRisk) -> String {
        switch risk {
        case .low: String(localized: "Low risk")
        case .medium: String(localized: "Medium risk")
        case .high: String(localized: "High risk")
        }
    }

    private func riskColor(_ risk: ApprovalRisk) -> Color {
        switch risk {
        case .low: .secondary
        case .medium: .orange
        case .high: .red
        }
    }

    private var icon: String {
        switch approval.kind {
        case .command: "terminal"
        case .fileRead: "doc.text.magnifyingglass"
        case .fileAccess: "doc"
        case .fileChange: "doc.badge.gearshape"
        case .networkAccess: "network"
        case .secretAccess: "key"
        case .externalAction: "arrow.up.forward.app"
        }
    }
}

enum ComposerReturnInsertionDetector {
    static func containsSingleNewline(from oldValue: String, to newValue: String) -> Bool {
        let oldBytes = oldValue.utf8
        let newBytes = newValue.utf8
        guard newBytes.count > oldBytes.count else { return false }

        var oldIndex = oldBytes.startIndex
        var newIndex = newBytes.startIndex
        while oldIndex != oldBytes.endIndex,
            newIndex != newBytes.endIndex,
            oldBytes[oldIndex] == newBytes[newIndex]
        {
            oldBytes.formIndex(after: &oldIndex)
            newBytes.formIndex(after: &newIndex)
        }

        let insertionStart = newIndex
        let insertedByteCount = newBytes.count - oldBytes.count
        for _ in 0..<insertedByteCount {
            guard newIndex != newBytes.endIndex else { return false }
            newBytes.formIndex(after: &newIndex)
        }

        guard oldBytes[oldIndex...].elementsEqual(newBytes[newIndex...]) else { return false }
        let inserted = String(decoding: newBytes[insertionStart..<newIndex], as: UTF8.self)
        guard inserted.count == 1, let character = inserted.first else { return false }
        return character.isNewline
    }
}

private struct ComposerReturnKeyModifier: ViewModifier {
    @Binding var text: String
    let behavior: ComposerReturnBehavior
    let submit: () -> Void
    @State private var allowsNextReturnInsertion = false

    @ViewBuilder
    func body(content: Content) -> some View {
        switch behavior {
        case .send:
            content
                .submitLabel(.send)
                .onSubmit(submit)
                .onKeyPress(.return, phases: .down) { keyPress in
                    if keyPress.modifiers.contains(.shift) {
                        allowsNextReturnInsertion = true
                        return .ignored
                    }
                    guard keyPress.modifiers.isEmpty else { return .ignored }
                    submit()
                    return .handled
                }
                .onChange(of: text) { oldValue, newValue in
                    guard
                        ComposerReturnInsertionDetector.containsSingleNewline(
                            from: oldValue,
                            to: newValue
                        )
                    else {
                        allowsNextReturnInsertion = false
                        return
                    }
                    if allowsNextReturnInsertion {
                        allowsNextReturnInsertion = false
                        return
                    }

                    text = oldValue
                    submit()
                }
        case .newline:
            content.submitLabel(.return)
        }
    }
}

private struct ComposerView: View {
    private static let composerCornerRadius: CGFloat = 24

    private enum ModelSettingsPage {
        case reasoning
        case advanced
    }

    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("marketingEffectsEnabled") private var marketingEffectsEnabled = true
    @AppStorage("composerReturnBehavior") private var composerReturnBehavior: ComposerReturnBehavior = .newline
    @StateObject private var dictation = SpeechDictationController()
    @FocusState private var isEditorFocused: Bool
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var isImporting = false
    @State private var isDropTargeted = false
    @State private var isPermissionsPresented = false
    @State private var isModelSettingsPresented = false
    @State private var modelSettingsPage = ModelSettingsPage.reasoning
    @State private var permissionsContentHeight: CGFloat = 220
    @State private var reasoningSettingsContentHeight: CGFloat = 170
    @State private var modelSettingsContentHeight: CGFloat = 300

    private var composerAnimation: Animation? {
        reduceMotion || conversationMotionTestOverride ? nil : .snappy
    }

    var body: some View {
        VStack(spacing: 12) {
            if showsNewThreadConfigurationRow {
                newThreadConfigurationRow
            }

            composerSurface
        }
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, 2)
        .onChange(of: photoItems) { _, items in
            Task { await importPhotos(items) }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.image]) { result in
            importFile(result)
        }
        .dropDestination(for: URL.self) { urls, _ in
            importDroppedFiles(urls)
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .onDisappear {
            dictation.stop()
        }
        .onChange(of: model.selectedProfileID) { _, _ in
            dismissComposerPanels()
        }
        .onChange(of: model.selectedProjectID) { _, _ in
            dismissComposerPanels()
        }
        .onChange(of: model.selectedTaskID) { _, _ in
            dismissComposerPanels()
        }
    }

    private var composerSurface: some View {
        VStack(spacing: 6) {
            if !model.composerAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.composerAttachments) { attachment in
                            HStack(spacing: 5) {
                                Image(systemName: "paperclip")
                                Text(attachment.name).lineLimit(1)
                                Button {
                                    model.composerAttachments.removeAll { $0.id == attachment.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(attachment.name)")
                            }
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.quaternary, in: Capsule())
                        }
                    }
                }
            }

            ZStack(alignment: .topLeading) {
                TextField(
                    "",
                    text: $model.composerText,
                    prompt: Text("Message \(model.activeComposerProviderDisplayName)")
                        .foregroundStyle(.primary),
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .frame(minHeight: 44, alignment: .topLeading)
                .padding(.horizontal, 4)
                .textInputAutocapitalization(.sentences)
                .autocorrectionDisabled(false)
                .focused($isEditorFocused)
                .modifier(
                    ComposerReturnKeyModifier(
                        text: $model.composerText,
                        behavior: composerReturnBehavior,
                        submit: submitComposer
                    )
                )
                .accessibilityLabel("Message \(model.activeComposerProviderDisplayName)")
                .accessibilityIdentifier("composer-editor")
            }
            .frame(minHeight: 44, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { isEditorFocused = true }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("composer-editor-surface")

            controlsRow
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
        .padding(.bottom, 6)
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: Self.composerCornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Self.composerCornerRadius, style: .continuous)
                .stroke(
                    isDropTargeted ? Color.accentColor : Color(uiColor: .separator).opacity(0.24),
                    lineWidth: isDropTargeted ? 2 : 0.5
                )
        }
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }

    private var controlsRow: some View {
        HStack(spacing: 4) {
            attachmentMenu
            permissionsButton
            Spacer(minLength: 8)
            modelSettingsButton
            microphoneButton
            submitButton
        }
        .font(.body)
    }

    private var showsNewThreadConfigurationRow: Bool {
        model.selectedTask == nil
            && (!model.projects.isEmpty || showsHarnessPicker || showsNewThreadLocationMenu)
    }

    private var newThreadConfigurationRow: some View {
        GeometryReader { geometry in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if !model.projects.isEmpty {
                        newThreadProjectMenu
                    }
                    if showsHarnessPicker {
                        harnessPickerButton
                    }
                    if showsNewThreadLocationMenu {
                        newThreadLocationMenu
                    }
                }
                .frame(minWidth: geometry.size.width, minHeight: 44, alignment: .center)
            }
            .accessibilityIdentifier("new-thread-configuration-row")
        }
        .frame(height: 44)
    }

    private var showsNewThreadLocationMenu: Bool {
        guard model.selectedTask == nil,
            let gitContext = model.projectGitContext
        else { return false }
        return gitContext.supportsWorktrees
            && !gitContext.branches.isEmpty
    }

    private var showsHarnessPicker: Bool {
        model.selectedTask == nil && model.selectableCodingHarnesses.count > 1
    }

    private var harnessPickerButton: some View {
        Menu {
            ForEach(model.selectableCodingHarnesses) { harness in
                Button {
                    model.selectComposerHarness(harness.instanceID)
                } label: {
                    harnessMenuLabel(
                        harness,
                        isSelected: harness.instanceID == model.activeComposerHarness?.instanceID
                    )
                }
            }
        } label: {
            newThreadConfigurationBadgeLabel(
                title: model.activeComposerProviderDisplayName
            ) {
                HarnessLogoView(
                    driver: model.activeComposerProviderDriver ?? "codex",
                    accessibilityName: model.activeComposerProviderDisplayName,
                    size: 14
                )
            }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Coding agent")
        .accessibilityValue(model.activeComposerProviderDisplayName)
        .accessibilityHint("Choose the coding agent for this new thread")
        .accessibilityIdentifier("composer-harness-menu")
        .help("Coding agent: \(model.activeComposerProviderDisplayName)")
    }

    private var newThreadProjectMenu: some View {
        Menu {
            ForEach(model.projects) { project in
                Button {
                    Task { await model.beginNewThread(in: project.id) }
                } label: {
                    Label(
                        project.name,
                        systemImage: project.id == model.selectedProjectID
                            ? "checkmark"
                            : "folder"
                    )
                }
            }
        } label: {
            newThreadConfigurationBadgeLabel(
                title: model.selectedProject?.name ?? String(localized: "Choose Project")
            ) {
                Image(systemName: "folder")
                    .imageScale(.small)
            }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Project")
        .accessibilityValue(model.selectedProject?.name ?? String(localized: "No project selected"))
        .accessibilityHint("Choose the project for this new thread")
        .accessibilityIdentifier("new-thread-project-menu")
        .help("Project")
    }

    private var newThreadLocationMenu: some View {
        Menu {
            if let currentBranch = model.projectGitContext?.currentBranch {
                Button {
                    model.selectNewThreadLocation(.currentBranch(currentBranch))
                } label: {
                    Label(
                        "\(String(localized: "Current Branch")) · \(currentBranch)",
                        systemImage: model.newThreadLocation == .currentBranch(currentBranch)
                            ? "checkmark"
                            : "arrow.triangle.branch"
                    )
                }
            } else {
                Button {
                    model.selectNewThreadLocation(.projectDirectory)
                } label: {
                    Label(
                        "Project Directory",
                        systemImage: model.newThreadLocation == .projectDirectory
                            ? "checkmark"
                            : "folder"
                    )
                }
            }

            if let gitContext = model.projectGitContext,
                gitContext.supportsWorktrees,
                !gitContext.branches.isEmpty
            {
                Section("New Worktree From Branch") {
                    ForEach(gitContext.branches, id: \.self) { branch in
                        Button {
                            model.selectNewThreadLocation(.newWorktree(baseBranch: branch))
                        } label: {
                            Label(
                                branch,
                                systemImage: model.newThreadLocation == .newWorktree(baseBranch: branch)
                                    ? "checkmark"
                                    : "arrow.triangle.branch"
                            )
                        }
                    }
                }
            }
        } label: {
            newThreadConfigurationBadgeLabel(title: newThreadLocationTitle) {
                Image(systemName: newThreadLocationSystemImage)
                    .imageScale(.small)
            }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Thread location")
        .accessibilityValue(newThreadLocationTitle)
        .accessibilityHint("Choose the current branch or create a new worktree from a branch")
        .accessibilityIdentifier("new-thread-workspace-menu")
        .help(newThreadLocationTitle)
    }

    private func newThreadConfigurationBadgeLabel<Icon: View>(
        title: String,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        HStack(spacing: 5) {
            icon()
                .frame(width: 14, height: 14)

            Text(title)
                .lineLimit(1)
                .layoutPriority(1)

            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            Color(uiColor: .secondarySystemFill),
            in: RoundedRectangle(cornerRadius: Self.composerCornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Self.composerCornerRadius, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.24), lineWidth: 0.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: Self.composerCornerRadius, style: .continuous))
        .frame(minHeight: 44, alignment: .bottom)
        .contentShape(Rectangle())
    }

    private var newThreadLocationTitle: String {
        switch model.newThreadLocation {
        case .projectDirectory:
            String(localized: "Project Directory")
        case .currentBranch(let branch):
            "\(String(localized: "Current Branch")) · \(branch)"
        case .newWorktree(let baseBranch):
            "\(String(localized: "New Worktree")) · \(baseBranch)"
        }
    }

    private var newThreadLocationSystemImage: String {
        model.newThreadUsesWorktree ? "folder.badge.plus" : "arrow.triangle.branch"
    }

    private var attachmentMenu: some View {
        Menu {
            PhotosPicker(
                selection: $photoItems,
                maxSelectionCount: max(1, remainingAttachmentSlots),
                matching: .images
            ) {
                Label("Photos", systemImage: "photo")
            }
            .disabled(remainingAttachmentSlots == 0)
            Button {
                isImporting = true
            } label: {
                Label("Image File", systemImage: "photo.on.rectangle")
            }
            .disabled(remainingAttachmentSlots == 0)
        } label: {
            Image(systemName: "plus")
                .font(.title3.weight(.medium))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .tint(.primary)
        .accessibilityLabel("Add attachment")
        .accessibilityIdentifier("composer-add-menu")
        .help("Add attachment")
    }

    @ViewBuilder
    private var permissionsButton: some View {
        if usesCompactComposerTools {
            permissionsButtonLabel
                .sheet(isPresented: $isPermissionsPresented) {
                    permissionsPresentation
                }
        } else {
            permissionsButtonLabel
                .popover(isPresented: $isPermissionsPresented, arrowEdge: .bottom) {
                    permissionsPresentation
                }
        }
    }

    private var permissionsButtonLabel: some View {
        Button {
            isModelSettingsPresented = false
            isPermissionsPresented.toggle()
        } label: {
            composerChoiceIcon(
                model.composerPermissionMode.systemImage,
                color: hasElevatedPermissions ? .orange : .primary
            )
        }
        .buttonStyle(.plain)
        .animation(composerAnimation, value: model.composerPermissionMode)
        .accessibilityLabel("Permissions")
        .accessibilityHint("Choose sandbox and approval behavior")
        .accessibilityValue(permissionsAccessibilityValue)
        .accessibilityIdentifier("composer-permissions-button")
        .help("Permissions")
    }

    @ViewBuilder
    private var modelSettingsButton: some View {
        if usesCompactComposerTools {
            modelSettingsButtonLabel
                .sheet(isPresented: $isModelSettingsPresented) {
                    modelSettingsPresentation
                }
        } else {
            modelSettingsButtonLabel
                .popover(isPresented: $isModelSettingsPresented, arrowEdge: .bottom) {
                    modelSettingsPresentation
                }
        }
    }

    private var modelSettingsButtonLabel: some View {
        Button {
            isPermissionsPresented = false
            if isModelSettingsPresented {
                isModelSettingsPresented = false
            } else {
                modelSettingsPage = showsQuickReasoningSettings ? .reasoning : .advanced
                isModelSettingsPresented = true
            }
        } label: {
            HStack(spacing: 4) {
                if model.composerFastModeEnabled {
                    Image(systemName: "bolt.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                }
                Text(verbatim: compactModelTitle)
                    .foregroundStyle(composerModelTint)
                if let effort = displayedReasoningEffort {
                    Text(verbatim: effort.title)
                        .foregroundStyle(.secondary)
                } else if let providerReasoningSummary {
                    Text(verbatim: providerReasoningSummary)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(composerAnimation, value: displayedReasoningEffort)
        .animation(composerAnimation, value: providerReasoningSummary)
        .animation(composerAnimation, value: model.composerFastModeEnabled)
        .accessibilityLabel("Model and reasoning")
        .accessibilityHint("Choose reasoning effort or open advanced model settings")
        .accessibilityValue(modelSettingsAccessibilityValue)
        .accessibilityIdentifier("composer-model-button")
        .help("Model and reasoning")
    }

    private func composerChoiceIcon(_ systemImage: String, color: Color) -> some View {
        Image(systemName: systemImage)
            .font(.title3.weight(.medium))
            .foregroundStyle(color)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var permissionsPresentation: some View {
        if usesCompactComposerTools {
            permissionsScrollView
                .frame(maxWidth: .infinity)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            permissionsScrollView
                .frame(width: dynamicTypeSize.isAccessibilitySize ? 440 : 360)
                .frame(height: permissionsPopoverHeight)
                .presentationSizing(.fitted)
        }
    }

    @ViewBuilder
    private var modelSettingsPresentation: some View {
        if usesCompactComposerTools {
            modelSettingsPageContent
                .frame(maxWidth: .infinity)
                .presentationDetents(modelSettingsPresentationDetents)
                .presentationDragIndicator(.visible)
        } else {
            modelSettingsPageContent
                .frame(width: dynamicTypeSize.isAccessibilitySize ? 440 : 360)
                .frame(height: activeModelSettingsPopoverHeight)
                .presentationSizing(.fitted)
        }
    }

    @ViewBuilder
    private var modelSettingsPageContent: some View {
        switch modelSettingsPage {
        case .reasoning:
            quickReasoningSettings
        case .advanced:
            modelSettingsScrollView
        }
    }

    private var usesCompactComposerTools: Bool {
        horizontalSizeClass == .compact
            || ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_COMPACT_COMPOSER_TOOLS"] == "1"
    }

    private var permissionsScrollView: some View {
        ScrollView(.vertical) {
            permissionsContent
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    guard abs(permissionsContentHeight - height) > 0.5 else { return }
                    permissionsContentHeight = height
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .animation(composerAnimation, value: permissionsContentHeight)
        .accessibilityIdentifier("composer-permissions-presentation")
    }

    private var modelSettingsScrollView: some View {
        ScrollView(.vertical) {
            modelSettingsContent
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    guard abs(modelSettingsContentHeight - height) > 0.5 else { return }
                    modelSettingsContentHeight = height
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .animation(composerAnimation, value: modelSettingsContentHeight)
        .accessibilityIdentifier("composer-model-presentation")
    }

    private var quickReasoningSettings: some View {
        VStack(spacing: 16) {
            Button {
                withAnimation(composerAnimation) {
                    modelSettingsPage = .advanced
                }
            } label: {
                HStack(spacing: 5) {
                    Text(verbatim: currentModelTitle)
                        .foregroundStyle(.primary)
                    Text(verbatim: reasoningSettingsTitle)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
                .font(.title3.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Advanced model settings")
            .accessibilityValue(modelSettingsAccessibilityValue)
            .accessibilityHint("Open model, intelligence, and speed settings")
            .accessibilityIdentifier("composer-advanced-settings-button")

            reasoningEffortBar
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            guard abs(reasoningSettingsContentHeight - height) > 0.5 else { return }
            reasoningSettingsContentHeight = height
        }
        .animation(composerAnimation, value: displayedReasoningEffort)
    }

    private var showsQuickReasoningSettings: Bool {
        marketingEffectsEnabled
            && model.activeComposerProviderDriver == "codex"
            && supportedReasoningEfforts.count > 1
    }

    private var reasoningEffortBar: some View {
        ReasoningEffortBar(
            efforts: supportedReasoningEfforts,
            selectedEffort: displayedReasoningEffort,
            modelFamily: displayedModelVisualFamily
        ) { effort in
            model.selectComposerReasoningEffort(effort)
        }
    }

    private var permissionsContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("How should \(model.activeComposerProviderDisplayName) actions be approved?")
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 4) {
                ForEach(model.availableComposerPermissionModes) { mode in
                    permissionModeButton(mode)
                }
            }
        }
    }

    private var modelSettingsContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            if showsQuickReasoningSettings {
                Button {
                    withAnimation(composerAnimation) {
                        modelSettingsPage = .reasoning
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "slider.horizontal.3")
                        Text("Advanced")
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to intelligence slider")
                .accessibilityIdentifier("composer-advanced-back-button")
            } else {
                Text("Advanced")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
                    .accessibilityAddTraits(.isHeader)
            }

            VStack(spacing: 0) {
                harnessSettingsMenu
                Divider()
                    .padding(.leading, 12)
                modelSettingsMenu
                if !supportedReasoningEfforts.isEmpty {
                    Divider()
                        .padding(.leading, 12)
                    reasoningSettingsMenu
                }
            }
            .padding(.horizontal, 12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))

            if model.composerSupportsFastMode {
                speedSettingsMenu
                    .padding(.horizontal, 12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }

            if !genericOptionDescriptors.isEmpty {
                VStack(spacing: 0) {
                    ForEach(
                        Array(genericOptionDescriptors.enumerated()),
                        id: \.element.id
                    ) { index, descriptor in
                        genericOptionControl(descriptor)
                        if index < genericOptionDescriptors.count - 1 {
                            Divider().padding(.leading, 12)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private var harnessSettingsMenu: some View {
        if model.selectedTask == nil, model.selectableCodingHarnesses.isEmpty {
            HStack(spacing: 10) {
                Text("Agent")
                Spacer(minLength: 12)
                Text("No coding agent available")
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Coding agent")
            .accessibilityValue("Unavailable")
            .accessibilityIdentifier("composer-harness-unavailable")
        } else if model.selectedTask != nil || model.selectableCodingHarnesses.count == 1 {
            HStack(spacing: 10) {
                Text("Agent")
                Spacer(minLength: 12)
                if let providerDriver = model.activeComposerProviderDriver {
                    HarnessLogoView(
                        driver: providerDriver,
                        accessibilityName: model.activeComposerProviderDisplayName,
                        size: 18
                    )
                }
                Text(verbatim: model.activeComposerProviderDisplayName)
                    .foregroundStyle(.secondary)
                if model.selectedTask != nil {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Coding agent")
            .accessibilityValue(model.activeComposerProviderDisplayName)
            .accessibilityHint(
                model.selectedTask == nil
                    ? "The only available agent on this host"
                    : "Start a new thread to choose another agent"
            )
            .accessibilityIdentifier("composer-harness-summary")
        } else {
            Menu {
                ForEach(model.selectableCodingHarnesses) { harness in
                    Button {
                        model.selectComposerHarness(harness.instanceID)
                    } label: {
                        harnessMenuLabel(
                            harness,
                            isSelected: harness.instanceID == model.activeComposerHarness?.instanceID
                        )
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Text("Agent")
                        .foregroundStyle(.primary)
                    Spacer(minLength: 12)
                    HarnessLogoView(
                        driver: model.activeComposerProviderDriver ?? "codex",
                        accessibilityName: model.activeComposerProviderDisplayName,
                        size: 18
                    )
                    Text(verbatim: model.activeComposerProviderDisplayName)
                        .foregroundStyle(.secondary)
                    settingsDisclosureIndicator
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Coding agent")
            .accessibilityValue(model.activeComposerProviderDisplayName)
            .accessibilityHint("Choose the coding agent for this new thread")
            .accessibilityIdentifier("composer-harness-advanced-menu")
        }
    }

    @ViewBuilder
    private var modelSettingsMenu: some View {
        let baseOption = model.baseComposerModelOption
        let options = model.availableComposerModelOptions.filter { $0.id != baseOption?.id }
        let modelChangeRequiresNewThread =
            model.selectedTask != nil
            && model.activeComposerHarness?.requiresNewThreadForModelChange == true
        if modelChangeRequiresNewThread || (options.isEmpty && model.composerModel == nil) {
            advancedSettingsRow("Model", value: currentModelTitle, showsDisclosure: false)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Model")
                .accessibilityValue(currentModelTitle)
                .accessibilityIdentifier("composer-model-summary")
        } else {
            Menu {
                if let baseOption {
                    Button {
                        model.clearComposerModelOverride()
                    } label: {
                        Text(verbatim: baseOption.displayName)
                    }
                    .accessibilityValue(
                        model.composerModel == nil
                            ? String(localized: "Selected")
                            : String(localized: "Not selected")
                    )
                }
                if baseOption != nil, !options.isEmpty { Divider() }
                ForEach(options) { option in
                    Button {
                        model.selectComposerModelOption(option.id)
                    } label: {
                        Text(verbatim: option.displayName)
                    }
                    .accessibilityValue(
                        option.id == model.effectiveComposerModelOption?.id
                            ? String(localized: "Selected")
                            : String(localized: "Not selected")
                    )
                }
            } label: {
                advancedSettingsRow("Model", value: currentModelTitle)
            }
            .buttonStyle(.plain)
            .id(model.activeComposerHarness?.instanceID ?? "no-provider")
            .accessibilityLabel("Model")
            .accessibilityValue(currentModelTitle)
            .accessibilityIdentifier("composer-model-menu")
        }
    }

    private var genericOptionDescriptors: [CodingHarnessOptionDescriptor] {
        let codexOnlyOptionIDs =
            model.activeComposerProviderDriver == "codex"
            ? ["reasoningEffort", "effort", "reasoning"]
            : []
        let dedicatedOptionIDs = Set(codexOnlyOptionIDs + ["serviceTier", "fastMode"])
        return (currentModelOption?.optionDescriptors ?? []).filter {
            !dedicatedOptionIDs.contains($0.id)
        }
    }

    @ViewBuilder
    private func genericOptionControl(_ descriptor: CodingHarnessOptionDescriptor) -> some View {
        switch descriptor.type {
        case .select:
            Menu {
                ForEach(descriptor.options ?? []) { option in
                    Button {
                        model.selectComposerProviderOption(
                            descriptorID: descriptor.id,
                            value: .string(option.id)
                        )
                    } label: {
                        Label(
                            option.label,
                            systemImage: selectedOptionString(descriptor) == option.id
                                ? "checkmark"
                                : "circle"
                        )
                    }
                }
            } label: {
                advancedSettingsRow(
                    LocalizedStringKey(descriptor.label),
                    value: selectedOptionLabel(descriptor)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(descriptor.label)
            .accessibilityValue(selectedOptionLabel(descriptor))
            .accessibilityHint(descriptor.description ?? "")
        case .boolean:
            Toggle(
                isOn: Binding(
                    get: {
                        if case .boolean(let value) = model.effectiveComposerProviderOptionValue(
                            for: descriptor
                        ) {
                            return value
                        }
                        return false
                    },
                    set: {
                        model.selectComposerProviderOption(
                            descriptorID: descriptor.id,
                            value: .boolean($0)
                        )
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: descriptor.label)
                    if let description = descriptor.description, !description.isEmpty {
                        Text(verbatim: description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(minHeight: 44)
        default:
            advancedSettingsRow(
                LocalizedStringKey(descriptor.label),
                value: selectedOptionLabel(descriptor),
                showsDisclosure: false
            )
        }
    }

    private func selectedOptionString(_ descriptor: CodingHarnessOptionDescriptor) -> String? {
        guard case .string(let value) = model.effectiveComposerProviderOptionValue(for: descriptor)
        else { return nil }
        return value
    }

    private func selectedOptionLabel(_ descriptor: CodingHarnessOptionDescriptor) -> String {
        switch model.effectiveComposerProviderOptionValue(for: descriptor) {
        case .string(let value):
            descriptor.options?.first(where: { $0.id == value })?.label ?? value
        case .boolean(let value):
            value ? String(localized: "On") : String(localized: "Off")
        case nil:
            String(localized: "Default")
        }
    }

    @ViewBuilder
    private var reasoningSettingsMenu: some View {
        let efforts = supportedReasoningEfforts
        if efforts.count <= 1 {
            advancedSettingsRow(
                "Intelligence",
                value: reasoningSettingsTitle,
                showsDisclosure: false
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Intelligence")
            .accessibilityValue(reasoningSettingsTitle)
            .accessibilityIdentifier("composer-reasoning-summary")
        } else {
            Menu {
                ForEach(efforts) { effort in
                    Button {
                        model.selectComposerReasoningEffort(effort)
                    } label: {
                        Text(verbatim: effort.title)
                    }
                    .accessibilityValue(
                        effort == model.composerReasoningEffort
                            ? String(localized: "Selected")
                            : String(localized: "Not selected")
                    )
                }
            } label: {
                advancedSettingsRow(
                    "Intelligence",
                    value: reasoningSettingsTitle
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Intelligence")
            .accessibilityValue(reasoningSettingsTitle)
            .accessibilityIdentifier("composer-reasoning-menu")
        }
    }

    private var speedSettingsMenu: some View {
        Menu {
            Button {
                model.setComposerFastMode(false)
            } label: {
                Label(
                    "Standard",
                    systemImage: model.composerFastModeEnabled ? "gauge.with.dots.needle.33percent" : "checkmark"
                )
            }
            Button {
                model.setComposerFastMode(true)
            } label: {
                Label(
                    "Fast",
                    systemImage: model.composerFastModeEnabled ? "checkmark" : "bolt.fill"
                )
            }
        } label: {
            advancedSettingsRow(
                "Speed",
                value: model.composerFastModeEnabled ? String(localized: "Fast") : String(localized: "Standard")
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Speed")
        .accessibilityHint("Fast responses use the priority service tier and may increase usage")
        .accessibilityValue(model.composerFastModeEnabled ? String(localized: "Fast") : String(localized: "Standard"))
        .accessibilityIdentifier("composer-speed-menu")
    }

    private func permissionModeButton(_ mode: ComposerPermissionMode) -> some View {
        Button {
            model.selectComposerPermissionMode(mode)
        } label: {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: mode.systemImage)
                    .font(.title3)
                    .foregroundStyle(mode == .fullAccess ? Color.orange : Color.primary)
                    .frame(width: 32)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: mode.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(verbatim: mode.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if model.composerPermissionMode == mode {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.title)
        .accessibilityValue(
            model.composerPermissionMode == mode
                ? String(localized: "Selected")
                : String(localized: "Not selected")
        )
        .accessibilityHint(mode.detail)
        .accessibilityIdentifier("composer-permission-\(mode.rawValue)")
    }

    private func advancedSettingsRow(
        _ title: LocalizedStringKey,
        value: String,
        showsDisclosure: Bool = true
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Text(title)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: true, vertical: true)
                Spacer(minLength: 12)
                Text(verbatim: value)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: true)
                if showsDisclosure {
                    settingsDisclosureIndicator
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: value)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if showsDisclosure {
                        settingsDisclosureIndicator
                    }
                }
            }
            .padding(.vertical, 6)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var settingsDisclosureIndicator: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
    }

    private var microphoneButton: some View {
        Button {
            isEditorFocused = true
            Task {
                await dictation.toggle(
                    currentText: model.composerText,
                    onTranscription: { model.composerText = $0 },
                    onFailure: { message in
                        model.alert = AppAlert(
                            title: String(localized: "Dictation unavailable"),
                            message: message
                        )
                    }
                )
            }
        } label: {
            Label(
                dictation.isRecording ? String(localized: "Stop dictation") : String(localized: "Dictate"),
                systemImage: dictation.isRecording ? "mic.fill" : "mic"
            )
            .labelStyle(.iconOnly)
            .font(.title3)
            .foregroundStyle(dictation.isRecording ? Color.red : Color.primary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            dictation.isRecording ? String(localized: "Stop dictation") : String(localized: "Dictate")
        )
        .accessibilityIdentifier("composer-microphone-button")
        .help(dictation.isRecording ? String(localized: "Stop dictation") : String(localized: "Dictate"))
    }

    private var permissionsPopoverHeight: CGFloat {
        let minimumHeight: CGFloat = dynamicTypeSize.isAccessibilitySize ? 300 : 190
        let maximumHeight: CGFloat = dynamicTypeSize.isAccessibilitySize ? 600 : 480
        return min(max(permissionsContentHeight, minimumHeight), maximumHeight)
    }

    private var modelSettingsPopoverHeight: CGFloat {
        let minimumHeight: CGFloat = dynamicTypeSize.isAccessibilitySize ? 360 : 280
        let maximumHeight: CGFloat = dynamicTypeSize.isAccessibilitySize ? 640 : 560
        return min(max(modelSettingsContentHeight, minimumHeight), maximumHeight)
    }

    private var activeModelSettingsPopoverHeight: CGFloat {
        guard modelSettingsPage == .reasoning else {
            return modelSettingsPopoverHeight
        }
        let minimumHeight: CGFloat = dynamicTypeSize.isAccessibilitySize ? 220 : 160
        let maximumHeight: CGFloat = dynamicTypeSize.isAccessibilitySize ? 420 : 240
        return min(max(reasoningSettingsContentHeight, minimumHeight), maximumHeight)
    }

    private var modelSettingsPresentationDetents: Set<PresentationDetent> {
        if modelSettingsPage == .reasoning {
            let minimumHeight: CGFloat = dynamicTypeSize.isAccessibilitySize ? 260 : 190
            return [.height(max(reasoningSettingsContentHeight + 20, minimumHeight))]
        }
        return [.medium, .large]
    }

    private var permissionsAccessibilityValue: String {
        model.composerPermissionMode.title
    }

    private var hasElevatedPermissions: Bool {
        model.composerPermissionMode == .fullAccess
    }

    private var modelSettingsAccessibilityValue: String {
        var values = [modelAndReasoningTitle]
        if model.composerSupportsFastMode {
            values.append(
                model.composerFastModeEnabled
                    ? String(localized: "Fast mode on")
                    : String(localized: "Fast mode off")
            )
        }
        return values.joined(separator: ". ")
    }

    private func dismissComposerPanels() {
        isPermissionsPresented = false
        isModelSettingsPresented = false
        modelSettingsPage = .reasoning
    }

    private var currentModelOption: CodexModelOption? {
        model.effectiveComposerModelOption
    }

    private var supportedReasoningEfforts: [ReasoningEffort] {
        let supported = model.availableComposerReasoningEfforts
        if !supported.isEmpty { return supported }
        if let effort = displayedReasoningEffort { return [effort] }
        return []
    }

    private var displayedModelIdentifier: String? {
        model.effectiveComposerModel
    }

    private var displayedModelVisualFamily: ModelVisualFamily {
        ModelVisualFamily(
            providerDriver: model.activeComposerProviderDriver,
            modelIdentifier: displayedModelIdentifier,
            displayName: currentModelOption?.displayName
        )
    }

    private var composerModelTint: Color {
        guard marketingEffectsEnabled else { return .primary }
        return switch displayedModelVisualFamily {
        case .sol:
            .orange
        case .terra:
            .green
        case .luna:
            .gray
        case .claude:
            Color(red: 0.85, green: 0.35, blue: 0.22)
        case .cursor, .grok, .openCode:
            .primary
        case .generic:
            .primary
        }
    }

    private var displayedReasoningEffort: ReasoningEffort? {
        model.effectiveComposerReasoningEffort
    }

    private var reasoningSettingsTitle: String {
        return displayedReasoningEffort?.title ?? String(localized: "Default")
    }

    private var modelAndReasoningTitle: String {
        let displayName = currentModelTitle
        if let effort = displayedReasoningEffort {
            return "\(displayName) \(effort.title)"
        }
        if let providerReasoningSummary {
            return "\(displayName) \(providerReasoningSummary)"
        }
        return displayName
    }

    private var providerReasoningSummary: String? {
        guard model.activeComposerProviderDriver != "codex" else { return nil }
        let reasoningIDs = Set(["effort", "reasoning", "thinking"])
        let values = (currentModelOption?.optionDescriptors ?? []).compactMap { descriptor -> String? in
            guard reasoningIDs.contains(descriptor.id),
                let value = model.effectiveComposerProviderOptionValue(for: descriptor)
            else {
                return nil
            }
            switch value {
            case .string(let rawValue):
                return descriptor.options?.first(where: { $0.id == rawValue })?.label ?? rawValue
            case .boolean(let enabled):
                return enabled ? descriptor.label : nil
            }
        }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    private var currentModelTitle: String {
        return currentModelOption?.displayName
            ?? displayedModelIdentifier
            ?? String(localized: "Default")
    }

    private var compactModelTitle: String {
        guard let providerName = currentModelOption?.providerDisplayName,
            !providerName.isEmpty
        else { return currentModelTitle }
        let suffix = " · \(providerName)"
        guard currentModelTitle.hasSuffix(suffix) else { return currentModelTitle }
        return String(currentModelTitle.dropLast(suffix.count))
    }

    private func harnessMenuLabel(
        _ harness: CodingHarness,
        isSelected: Bool
    ) -> some View {
        HStack(spacing: 10) {
            HarnessLogoView(
                driver: harness.driver.rawValue,
                accessibilityName: harness.displayName,
                size: 18
            )
            Text(verbatim: harness.displayName)
            Spacer(minLength: 8)
            if isSelected {
                Image(systemName: "checkmark")
            }
        }
    }

    @ViewBuilder
    private var submitButton: some View {
        if let task = model.selectedTask,
            task.status == .running
                || task.status == .waitingForApproval
                || task.status == .awaitingInput
        {
            Button(role: .destructive) {
                Task { await model.interruptSelectedTask() }
            } label: {
                Image(systemName: "stop.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.red, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .keyboardShortcut(".", modifiers: [.command])
            .accessibilityLabel("Stop task")
            .accessibilityHint("Press Command-period on a hardware keyboard")
            .accessibilityIdentifier("composer-stop-button")
            .help("Stop task (⌘.)")
        } else if model.isLoading || model.isSendingComposer {
            ProgressView()
                .frame(width: 44, height: 44)
                .accessibilityLabel("Sending")
        } else {
            Button {
                submitComposer()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .frame(width: 32, height: 32)
                    .background(Color.primary, in: Circle())
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: [.command])
            .disabled(!canSubmit)
            .accessibilityLabel(
                model.selectedTask == nil
                    ? String(localized: "Start task")
                    : String(localized: "Send message")
            )
            .accessibilityIdentifier("composer-send-button")
            .help(
                model.selectedTask == nil
                    ? "Start task (⌘↩)"
                    : "Send message (⌘↩)"
            )
        }
    }

    private var canSubmit: Bool {
        model.canUseWorkspace
            && model.selectedProject != nil
            && (model.selectedTask != nil || model.canStartNewThreadWithActiveHarness)
            && (!model.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !model.composerAttachments.isEmpty)
    }

    private func submitComposer() {
        guard canSubmit, !model.isLoading, !model.isSendingComposer else { return }
        if let task = model.selectedTask,
            task.status == .running
                || task.status == .waitingForApproval
                || task.status == .awaitingInput
        {
            return
        }
        dictation.stop()
        Task {
            await model.sendComposer()
            isEditorFocused = true
        }
    }

    private var remainingAttachmentSlots: Int {
        max(0, 4 - model.composerAttachments.count)
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        for (index, item) in items.enumerated() {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let contentType = item.supportedContentTypes.first ?? .image
                let fileExtension = contentType.preferredFilenameExtension ?? "img"
                guard
                    model.addComposerAttachment(
                        name: String(localized: "Photo \(index + 1).\(fileExtension)"),
                        data: data,
                        mimeType: contentType.preferredMIMEType ?? "image/\(fileExtension)"
                    )
                else { break }
            } catch {
                model.alert = AppAlert(
                    title: String(localized: "Could not add photo"),
                    message: error.localizedDescription
                )
                break
            }
        }
        photoItems = []
    }

    private func importFile(_ result: Result<URL, any Error>) {
        do {
            _ = importFile(try result.get())
        } catch {
            model.alert = AppAlert(
                title: String(localized: "Could not add image"),
                message: error.localizedDescription
            )
        }
    }

    private func importDroppedFiles(_ urls: [URL]) -> Bool {
        guard remainingAttachmentSlots > 0 else {
            model.alert = AppAlert(
                title: String(localized: "Attachment limit reached"),
                message: String(localized: "A turn can include up to four attachments.")
            )
            return false
        }
        var imported = false
        for url in urls.prefix(remainingAttachmentSlots) {
            guard importFile(url) else { break }
            imported = true
        }
        return imported
    }

    @discardableResult
    private func importFile(_ url: URL) -> Bool {
        do {
            guard url.isFileURL else {
                presentUnsupportedAttachmentAlert()
                return false
            }
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            let values = try url.resourceValues(
                forKeys: [.contentTypeKey, .fileSizeKey, .isRegularFileKey]
            )
            guard values.isRegularFile == true else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            let contentType =
                values.contentType
                ?? UTType(filenameExtension: url.pathExtension)
            guard let contentType,
                contentType.conforms(to: .image),
                let mimeType = contentType.preferredMIMEType,
                mimeType.lowercased().hasPrefix("image/")
            else {
                presentUnsupportedAttachmentAlert()
                return false
            }
            guard (values.fileSize ?? 0) <= 1_048_576 else {
                model.alert = AppAlert(
                    title: String(localized: "Image too large"),
                    message: String(localized: "Choose an image no larger than 1 MiB.")
                )
                return false
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            return model.addComposerAttachment(
                name: url.lastPathComponent,
                data: data,
                mimeType: mimeType
            )
        } catch {
            model.alert = AppAlert(
                title: String(localized: "Could not add image"),
                message: error.localizedDescription
            )
            return false
        }
    }

    private func presentUnsupportedAttachmentAlert() {
        model.alert = AppAlert(
            title: String(localized: "Image required"),
            message: String(
                localized: "T3 currently accepts image attachments only. Choose a photo or image file."
            )
        )
    }
}

enum ModelVisualFamily: String, Equatable, Sendable {
    case sol
    case terra
    case luna
    case claude
    case cursor
    case grok
    case openCode
    case generic

    init(
        providerDriver: String? = "codex",
        modelIdentifier: String?,
        displayName: String?
    ) {
        switch providerDriver {
        case nil, "codex":
            break
        case "claudeAgent":
            self = .claude
            return
        case "cursor":
            self = .cursor
            return
        case "grok":
            self = .grok
            return
        case "opencode":
            self = .openCode
            return
        default:
            self = .generic
            return
        }
        if let identifierFamily = Self.family(in: modelIdentifier) {
            self = identifierFamily
        } else if let displayNameFamily = Self.family(in: displayName) {
            self = displayNameFamily
        } else {
            self = .generic
        }
    }

    private static func family(in value: String?) -> Self? {
        guard let value else { return nil }
        let tokens = Set(
            value
                .lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        )
        if tokens.contains(Self.sol.rawValue) { return .sol }
        if tokens.contains(Self.terra.rawValue) { return .terra }
        if tokens.contains(Self.luna.rawValue) { return .luna }
        return nil
    }
}

private struct ReasoningEffortBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    let efforts: [ReasoningEffort]
    let selectedEffort: ReasoningEffort?
    let modelFamily: ModelVisualFamily
    let onSelect: (ReasoningEffort) -> Void

    @State private var dragProgress: CGFloat?
    @State private var lastDragProgress: CGFloat?
    @State private var dragDirection: CGFloat = 1

    private let edgeInset: CGFloat = 24

    private var reducesMotion: Bool {
        reduceMotion || conversationMotionTestOverride
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, edgeInset * 2)
            let height = proxy.size.height
            let selectedIndex = selectedEffort.flatMap { efforts.firstIndex(of: $0) }
            let settledProgress = selectedIndex.map(normalizedProgress)
            let visibleProgress = clampedProgress(dragProgress ?? settledProgress ?? 0)
            let hasSelection = dragProgress != nil || selectedIndex != nil
            let thumbX = position(for: visibleProgress, totalWidth: width)
            let fillWidth = hasSelection ? min(width, thumbX + edgeInset) : 0
            let visibleIndex = hasSelection ? nearestIndex(to: visibleProgress) : nil
            let visibleEffort = visibleIndex.map { efforts[$0] }
            let visualStyle = ReasoningVisualStyle(
                effort: visibleEffort ?? selectedEffort ?? efforts.first ?? .low,
                modelFamily: modelFamily,
                colorScheme: colorScheme
            )

            ZStack {
                Capsule()
                    .fill(.quaternary)
                    .overlay {
                        Capsule()
                            .stroke(Color(uiColor: .separator).opacity(0.25), lineWidth: 0.5)
                    }

                if hasSelection {
                    ReasoningBarBase(style: visualStyle)
                        .frame(width: fillWidth, height: height)
                        .clipShape(Capsule())
                        .shadow(
                            color: visualStyle.glowColor.opacity(visualStyle.glowOpacity),
                            radius: visualStyle.glowRadius
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityHidden(true)

                    ReasoningEnergyField(
                        style: visualStyle,
                        activeWidth: fillWidth,
                        barHeight: height,
                        isDragging: dragProgress != nil,
                        direction: dragDirection,
                        reduceMotion: reducesMotion
                    )
                    .frame(width: width, height: height + 28)
                    .position(x: width / 2, y: height / 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }

                ForEach(efforts.indices, id: \.self) { index in
                    let pointX = position(
                        for: normalizedProgress(for: index),
                        totalWidth: width
                    )

                    if !hasSelection || pointX > fillWidth + 2 {
                        Circle()
                            .fill(Color.secondary.opacity(0.55))
                            .frame(width: 7, height: 7)
                            .position(x: pointX, y: height / 2)
                            .transition(.opacity.combined(with: .scale))
                            .accessibilityHidden(true)
                    }
                }

                if hasSelection {
                    Circle()
                        .fill(Color.white.opacity(0.82 + (visualStyle.intensity * 0.14)))
                        .frame(width: 18, height: 18)
                        .overlay {
                            Circle()
                                .stroke(
                                    visualStyle.highlightColor.opacity(
                                        0.32 + (visualStyle.intensity * 0.58)
                                    ),
                                    lineWidth: 1 + CGFloat(visualStyle.intensity)
                                )
                        }
                        .shadow(
                            color: visualStyle.glowColor.opacity(
                                0.18 + (visualStyle.intensity * 0.58)
                            ),
                            radius: 2 + (CGFloat(visualStyle.intensity) * 5)
                        )
                        .scaleEffect(dragProgress == nil ? 1 : 1.12)
                        .position(x: thumbX, y: height / 2)
                        .accessibilityHidden(true)
                }

                ForEach(efforts.indices, id: \.self) { index in
                    let effort = efforts[index]
                    Button {
                        select(effort)
                    } label: {
                        Color.clear
                            .frame(width: 44, height: 56)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .position(
                        x: position(
                            for: normalizedProgress(for: index),
                            totalWidth: width
                        ),
                        y: height / 2
                    )
                    .accessibilityLabel(effort.title)
                    .accessibilityValue(
                        effort == selectedEffort
                            ? String(localized: "Selected")
                            : String(localized: "Not selected")
                    )
                    .accessibilityHint("Set reasoning effort for this turn")
                    .accessibilityIdentifier("composer-reasoning-effort-\(effort.rawValue)")
                }
            }
            .contentShape(Capsule())
            .simultaneousGesture(reasoningDragGesture(totalWidth: width))
            .animation(selectionAnimation, value: selectedEffort)
            .animation(selectionAnimation, value: visibleEffort)
            .animation(selectionAnimation, value: modelFamily)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Reasoning effort")
            .accessibilityValue(selectedEffort?.title ?? String(localized: "Default"))
            .accessibilityHint("Drag left or right, tap a level, or swipe up and down to adjust")
            .accessibilityAdjustableAction(adjustReasoningEffort)
            .accessibilityIdentifier("composer-reasoning-bar")
        }
        .frame(height: 64)
    }

    private var selectionAnimation: Animation? {
        reducesMotion ? nil : .smooth(duration: 0.24)
    }

    private var settlingAnimation: Animation? {
        reducesMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)
    }

    private func normalizedProgress(for index: Int) -> CGFloat {
        guard efforts.count > 1 else { return 0.5 }
        return CGFloat(index) / CGFloat(efforts.count - 1)
    }

    private func clampedProgress(_ progress: CGFloat) -> CGFloat {
        min(max(progress, 0), 1)
    }

    private func position(for progress: CGFloat, totalWidth: CGFloat) -> CGFloat {
        let availableWidth = max(0, totalWidth - (edgeInset * 2))
        return edgeInset + (availableWidth * clampedProgress(progress))
    }

    private func progress(at locationX: CGFloat, totalWidth: CGFloat) -> CGFloat {
        let availableWidth = max(1, totalWidth - (edgeInset * 2))
        return clampedProgress((locationX - edgeInset) / availableWidth)
    }

    private func nearestIndex(to progress: CGFloat) -> Int {
        guard efforts.count > 1 else { return 0 }
        return min(
            efforts.count - 1,
            max(0, Int((clampedProgress(progress) * CGFloat(efforts.count - 1)).rounded()))
        )
    }

    private func select(_ effort: ReasoningEffort) {
        guard efforts.contains(effort) else { return }
        withAnimation(selectionAnimation) {
            onSelect(effort)
        }
    }

    private func reasoningDragGesture(totalWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard !efforts.isEmpty else { return }
                let newProgress = progress(at: value.location.x, totalWidth: totalWidth)

                if dragProgress == nil {
                    if let selectedIndex = selectedEffort.flatMap({ efforts.firstIndex(of: $0) }) {
                        let selectedProgress = normalizedProgress(for: selectedIndex)
                        if abs(newProgress - selectedProgress) > 0.002 {
                            dragDirection = newProgress > selectedProgress ? 1 : -1
                        }
                    }
                } else if let previousProgress = lastDragProgress,
                    abs(newProgress - previousProgress) > 0.002
                {
                    dragDirection = newProgress > previousProgress ? 1 : -1
                }

                dragProgress = newProgress
                lastDragProgress = newProgress
            }
            .onEnded { value in
                guard !efforts.isEmpty else { return }
                let finalProgress = progress(at: value.location.x, totalWidth: totalWidth)
                let finalIndex = nearestIndex(to: finalProgress)
                onSelect(efforts[finalIndex])

                withAnimation(settlingAnimation) {
                    dragProgress = nil
                }
                lastDragProgress = nil
            }
    }

    private func adjustReasoningEffort(_ direction: AccessibilityAdjustmentDirection) {
        guard !efforts.isEmpty else { return }
        let currentIndex = selectedEffort.flatMap { efforts.firstIndex(of: $0) } ?? 0
        let targetIndex: Int
        switch direction {
        case .increment:
            targetIndex = min(efforts.count - 1, currentIndex + 1)
        case .decrement:
            targetIndex = max(0, currentIndex - 1)
        @unknown default:
            return
        }
        select(efforts[targetIndex])
    }
}

private struct ReasoningVisualStyle {
    private typealias RGB = (red: Double, green: Double, blue: Double)

    private struct RGBPalette {
        let base: RGB
        let secondary: RGB
        let accent: RGB
        let highlight: RGB
        let glow: RGB
    }

    private struct ColorPalette {
        let base: Color
        let secondary: Color
        let accent: Color
        let highlight: Color
        let glow: Color
    }

    let baseColor: Color
    let secondaryColor: Color
    let accentColor: Color
    let highlightColor: Color
    let glowColor: Color
    let intensity: Double
    let motionSpeed: Double
    let particleCount: Int
    let escapeChance: Double
    let isUltra: Bool

    var frameInterval: TimeInterval {
        isUltra ? 1.0 / 60.0 : 1.0 / 30.0
    }

    var glowOpacity: Double {
        0.04 + (intensity * 0.38)
    }

    var glowRadius: CGFloat {
        1 + CGFloat(intensity * 7)
    }

    init(
        effort: ReasoningEffort,
        modelFamily: ModelVisualFamily,
        colorScheme: ColorScheme
    ) {
        let base: Color
        let secondary: Color
        let accent: Color
        let highlight: Color
        let glow: Color
        let intensity: Double
        let speed: Double
        let particleCount: Int
        let escapeChance: Double

        switch effort {
        case .none:
            base = Self.adaptive(colorScheme, light: (0.19, 0.22, 0.27), dark: (0.28, 0.31, 0.36))
            secondary = Self.adaptive(colorScheme, light: (0.30, 0.34, 0.40), dark: (0.42, 0.46, 0.53))
            accent = Self.adaptive(colorScheme, light: (0.46, 0.53, 0.62), dark: (0.58, 0.66, 0.76))
            highlight = Self.adaptive(colorScheme, light: (0.72, 0.78, 0.86), dark: (0.84, 0.88, 0.94))
            glow = accent
            intensity = 0.04
            speed = 0.12
            particleCount = 0
            escapeChance = 0
        case .minimal:
            base = Self.adaptive(colorScheme, light: (0.15, 0.25, 0.30), dark: (0.22, 0.38, 0.44))
            secondary = Self.adaptive(colorScheme, light: (0.21, 0.37, 0.43), dark: (0.31, 0.55, 0.62))
            accent = Self.adaptive(colorScheme, light: (0.37, 0.58, 0.66), dark: (0.48, 0.74, 0.80))
            highlight = Self.adaptive(colorScheme, light: (0.66, 0.80, 0.85), dark: (0.76, 0.90, 0.93))
            glow = accent
            intensity = 0.10
            speed = 0.20
            particleCount = 1
            escapeChance = 0
        case .low:
            base = Self.adaptive(colorScheme, light: (0.08, 0.27, 0.31), dark: (0.16, 0.37, 0.40))
            secondary = Self.adaptive(colorScheme, light: (0.22, 0.44, 0.47), dark: (0.47, 0.78, 0.82))
            accent = Self.adaptive(colorScheme, light: (0.33, 0.65, 0.69), dark: (0.64, 0.88, 0.91))
            highlight = Self.adaptive(colorScheme, light: (0.60, 0.84, 0.87), dark: (0.82, 0.95, 0.97))
            glow = secondary
            intensity = 0.22
            speed = 0.42
            particleCount = 2
            escapeChance = 0
        case .medium:
            base = Self.adaptive(colorScheme, light: (0.04, 0.32, 0.43), dark: (0.08, 0.40, 0.52))
            secondary = Self.adaptive(colorScheme, light: (0.09, 0.49, 0.62), dark: (0.23, 0.78, 0.87))
            accent = Self.adaptive(colorScheme, light: (0.20, 0.70, 0.80), dark: (0.42, 0.90, 0.95))
            highlight = Self.adaptive(colorScheme, light: (0.62, 0.90, 0.95), dark: (0.80, 0.97, 0.99))
            glow = secondary
            intensity = 0.38
            speed = 0.58
            particleCount = 3
            escapeChance = 0.04
        case .high:
            base = Self.adaptive(colorScheme, light: (0.05, 0.22, 0.55), dark: (0.10, 0.30, 0.65))
            secondary = Self.adaptive(colorScheme, light: (0.15, 0.40, 0.78), dark: (0.34, 0.58, 1.00))
            accent = Self.adaptive(colorScheme, light: (0.30, 0.58, 0.95), dark: (0.56, 0.75, 1.00))
            highlight = Self.adaptive(colorScheme, light: (0.65, 0.80, 1.00), dark: (0.80, 0.88, 1.00))
            glow = secondary
            intensity = 0.58
            speed = 0.84
            particleCount = 5
            escapeChance = 0.10
        case .xhigh:
            base = Self.adaptive(colorScheme, light: (0.20, 0.14, 0.58), dark: (0.30, 0.22, 0.72))
            secondary = Self.adaptive(colorScheme, light: (0.35, 0.27, 0.83), dark: (0.55, 0.47, 1.00))
            accent = Self.adaptive(colorScheme, light: (0.55, 0.47, 1.00), dark: (0.72, 0.64, 1.00))
            highlight = Self.adaptive(colorScheme, light: (0.82, 0.74, 1.00), dark: (0.91, 0.87, 1.00))
            glow = secondary
            intensity = 0.76
            speed = 1.12
            particleCount = 7
            escapeChance = 0.17
        case .max:
            base = Self.adaptive(colorScheme, light: (0.38, 0.09, 0.60), dark: (0.48, 0.12, 0.72))
            secondary = Self.adaptive(colorScheme, light: (0.66, 0.15, 0.76), dark: (0.78, 0.25, 0.90))
            accent = Self.adaptive(colorScheme, light: (0.91, 0.29, 0.84), dark: (1.00, 0.44, 0.91))
            highlight = Self.adaptive(colorScheme, light: (1.00, 0.62, 0.93), dark: (1.00, 0.72, 0.96))
            glow = secondary
            intensity = 0.90
            speed = 1.48
            particleCount = 9
            escapeChance = 0.23
        case .ultra:
            base = Self.adaptive(colorScheme, light: (0.32, 0.03, 0.60), dark: (0.45, 0.06, 0.75))
            secondary = Self.adaptive(colorScheme, light: (0.72, 0.08, 0.84), dark: (0.88, 0.18, 0.96))
            accent = Self.adaptive(colorScheme, light: (0.30, 0.92, 1.00), dark: (0.39, 0.95, 1.00))
            highlight = Self.adaptive(colorScheme, light: (1.00, 0.40, 0.98), dark: (1.00, 0.52, 1.00))
            glow = highlight
            intensity = 1.00
            speed = 2.30
            particleCount = 12
            escapeChance = 0.25
        }

        let themedPalette = Self.themedPalette(
            for: modelFamily,
            colorScheme: colorScheme,
            intensity: intensity
        )
        baseColor = themedPalette?.base ?? base
        secondaryColor = themedPalette?.secondary ?? secondary
        accentColor = themedPalette?.accent ?? accent
        highlightColor = themedPalette?.highlight ?? highlight
        glowColor = themedPalette?.glow ?? glow
        self.intensity = intensity
        let motion = Self.motionProfile(for: modelFamily)
        motionSpeed = speed * motion.speed
        self.particleCount = max(0, Int((Double(particleCount) * motion.particles).rounded()))
        self.escapeChance = escapeChance * motion.escape
        isUltra = effort == .ultra
    }

    private static func themedPalette(
        for family: ModelVisualFamily,
        colorScheme: ColorScheme,
        intensity: Double
    ) -> ColorPalette? {
        guard family != .generic else { return nil }

        let full: RGBPalette
        switch family {
        case .sol:
            full =
                colorScheme == .dark
                ? RGBPalette(
                    base: (0.86, 0.14, 0.01),
                    secondary: (1.00, 0.36, 0.02),
                    accent: (1.00, 0.76, 0.06),
                    highlight: (1.00, 0.97, 0.68),
                    glow: (1.00, 0.64, 0.03)
                )
                : RGBPalette(
                    base: (0.68, 0.09, 0.01),
                    secondary: (0.95, 0.28, 0.01),
                    accent: (1.00, 0.68, 0.02),
                    highlight: (1.00, 0.95, 0.55),
                    glow: (1.00, 0.58, 0.02)
                )
        case .terra:
            full =
                colorScheme == .dark
                ? RGBPalette(
                    base: (0.04, 0.29, 0.62),
                    secondary: (0.02, 0.64, 0.88),
                    accent: (0.18, 0.78, 0.45),
                    highlight: (0.88, 0.94, 0.68),
                    glow: (0.18, 0.76, 0.88)
                )
                : RGBPalette(
                    base: (0.02, 0.18, 0.48),
                    secondary: (0.01, 0.48, 0.72),
                    accent: (0.08, 0.62, 0.33),
                    highlight: (0.78, 0.88, 0.58),
                    glow: (0.10, 0.62, 0.72)
                )
        case .luna:
            full =
                colorScheme == .dark
                ? RGBPalette(
                    base: (0.22, 0.26, 0.34),
                    secondary: (0.44, 0.51, 0.64),
                    accent: (0.72, 0.82, 0.95),
                    highlight: (0.98, 0.99, 1.00),
                    glow: (0.78, 0.87, 1.00)
                )
                : RGBPalette(
                    base: (0.13, 0.16, 0.23),
                    secondary: (0.32, 0.39, 0.50),
                    accent: (0.63, 0.72, 0.84),
                    highlight: (0.94, 0.97, 1.00),
                    glow: (0.70, 0.80, 0.94)
                )
        case .claude:
            full =
                colorScheme == .dark
                ? RGBPalette(
                    base: (0.45, 0.16, 0.10),
                    secondary: (0.73, 0.28, 0.18),
                    accent: (0.85, 0.47, 0.32),
                    highlight: (1.00, 0.83, 0.68),
                    glow: (0.85, 0.35, 0.22)
                )
                : RGBPalette(
                    base: (0.51, 0.13, 0.07),
                    secondary: (0.72, 0.25, 0.14),
                    accent: (0.85, 0.40, 0.25),
                    highlight: (0.98, 0.75, 0.58),
                    glow: (0.85, 0.35, 0.22)
                )
        case .cursor:
            full =
                colorScheme == .dark
                ? RGBPalette(
                    base: (0.16, 0.16, 0.14),
                    secondary: (0.36, 0.37, 0.35),
                    accent: (0.68, 0.70, 0.68),
                    highlight: (0.93, 0.93, 0.91),
                    glow: (0.78, 0.80, 0.78)
                )
                : RGBPalette(
                    base: (0.10, 0.10, 0.09),
                    secondary: (0.25, 0.25, 0.23),
                    accent: (0.48, 0.49, 0.46),
                    highlight: (0.84, 0.85, 0.82),
                    glow: (0.56, 0.58, 0.55)
                )
        case .grok:
            full =
                colorScheme == .dark
                ? RGBPalette(
                    base: (0.08, 0.08, 0.08),
                    secondary: (0.28, 0.28, 0.29),
                    accent: (0.66, 0.67, 0.70),
                    highlight: (0.98, 0.98, 0.99),
                    glow: (0.88, 0.89, 0.92)
                )
                : RGBPalette(
                    base: (0.03, 0.03, 0.03),
                    secondary: (0.18, 0.18, 0.19),
                    accent: (0.42, 0.43, 0.45),
                    highlight: (0.88, 0.89, 0.91),
                    glow: (0.58, 0.59, 0.62)
                )
        case .openCode:
            full =
                colorScheme == .dark
                ? RGBPalette(
                    base: (0.16, 0.14, 0.14),
                    secondary: (0.29, 0.27, 0.27),
                    accent: (0.56, 0.54, 0.53),
                    highlight: (0.95, 0.93, 0.93),
                    glow: (0.72, 0.69, 0.68)
                )
                : RGBPalette(
                    base: (0.13, 0.12, 0.12),
                    secondary: (0.25, 0.23, 0.23),
                    accent: (0.48, 0.46, 0.45),
                    highlight: (0.82, 0.81, 0.80),
                    glow: (0.58, 0.56, 0.55)
                )
        case .generic:
            return nil
        }

        let neutral =
            colorScheme == .dark
            ? RGBPalette(
                base: (0.24, 0.26, 0.30),
                secondary: (0.35, 0.38, 0.43),
                accent: (0.52, 0.56, 0.62),
                highlight: (0.80, 0.83, 0.88),
                glow: (0.62, 0.66, 0.72)
            )
            : RGBPalette(
                base: (0.18, 0.20, 0.23),
                secondary: (0.28, 0.31, 0.35),
                accent: (0.44, 0.47, 0.51),
                highlight: (0.72, 0.74, 0.77),
                glow: (0.48, 0.50, 0.54)
            )
        let strength = min(1, max(0, 0.24 + (intensity * 0.76)))
        return ColorPalette(
            base: color(mix(neutral.base, full.base, amount: strength)),
            secondary: color(mix(neutral.secondary, full.secondary, amount: strength)),
            accent: color(mix(neutral.accent, full.accent, amount: strength)),
            highlight: color(mix(neutral.highlight, full.highlight, amount: strength)),
            glow: color(mix(neutral.glow, full.glow, amount: strength))
        )
    }

    private static func motionProfile(
        for family: ModelVisualFamily
    ) -> (speed: Double, particles: Double, escape: Double) {
        switch family {
        case .claude:
            (0.78, 0.72, 0.55)
        case .cursor:
            (1.08, 0.86, 0.72)
        case .grok:
            (1.28, 1.08, 1.15)
        case .openCode:
            (0.90, 0.62, 0.45)
        case .sol, .terra, .luna, .generic:
            (1, 1, 1)
        }
    }

    private static func mix(_ start: RGB, _ end: RGB, amount: Double) -> RGB {
        let amount = min(1, max(0, amount))
        return (
            red: start.red + ((end.red - start.red) * amount),
            green: start.green + ((end.green - start.green) * amount),
            blue: start.blue + ((end.blue - start.blue) * amount)
        )
    }

    private static func color(_ value: RGB) -> Color {
        Color(red: value.red, green: value.green, blue: value.blue)
    }

    private static func adaptive(
        _ colorScheme: ColorScheme,
        light: RGB,
        dark: RGB
    ) -> Color {
        let value = colorScheme == .dark ? dark : light
        return color(value)
    }
}

private struct ReasoningBarBase: View {
    let style: ReasoningVisualStyle

    var body: some View {
        LinearGradient(
            colors: [
                style.baseColor.opacity(0.84 + (style.intensity * 0.10)),
                style.secondaryColor.opacity(0.78 + (style.intensity * 0.18)),
                style.accentColor.opacity(0.54 + (style.intensity * 0.30)),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .overlay {
            Capsule()
                .stroke(
                    LinearGradient(
                        colors: [
                            style.highlightColor.opacity(0.15 + (style.intensity * 0.48)),
                            style.accentColor.opacity(0.10 + (style.intensity * 0.30)),
                            style.highlightColor.opacity(0.08 + (style.intensity * 0.28)),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.5 + CGFloat(style.intensity * 0.75)
                )
        }
    }
}

private struct ReasoningEnergyField: View {
    let style: ReasoningVisualStyle
    let activeWidth: CGFloat
    let barHeight: CGFloat
    let isDragging: Bool
    let direction: CGFloat
    let reduceMotion: Bool

    var body: some View {
        TimelineView(
            .animation(
                minimumInterval: style.frameInterval,
                paused: reduceMotion || style.motionSpeed < 0.15
            )
        ) { timeline in
            Canvas(rendersAsynchronously: true) { context, size in
                let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                drawPlasma(in: &context, size: size, time: time)
                if !reduceMotion {
                    if isDragging {
                        drawDirectionalSweep(in: &context, size: size, time: time)
                    }
                    drawParticles(in: &context, size: size, time: time)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func fillGeometry(in size: CGSize) -> (rect: CGRect, path: Path) {
        let resolvedHeight = min(barHeight, size.height)
        let resolvedWidth = min(max(activeWidth, 0), size.width)
        let rect = CGRect(
            x: 0,
            y: (size.height - resolvedHeight) / 2,
            width: resolvedWidth,
            height: resolvedHeight
        )
        return (rect, Path(roundedRect: rect, cornerRadius: resolvedHeight / 2))
    }

    private func drawPlasma(
        in context: inout GraphicsContext,
        size: CGSize,
        time: TimeInterval
    ) {
        let geometry = fillGeometry(in: size)
        guard geometry.rect.width > 0, geometry.rect.height > 0 else { return }

        var plasma = context
        plasma.clip(to: geometry.path)
        plasma.addFilter(
            .blur(radius: max(1.4, 4.6 - CGFloat(style.intensity * 1.8)))
        )

        let phaseTime = time * style.motionSpeed
        let flowRate = style.motionSpeed * (0.10 + (style.intensity * 0.06))
        let lobeCount = 3 + (style.intensity >= 0.56 ? 1 : 0) + (style.isUltra ? 1 : 0)
        for index in 0..<lobeCount {
            let seed = unitSeed(index, salt: 0.37)
            let lobeWidth = max(
                42,
                geometry.rect.width * CGFloat(0.34 + (seed * 0.24) + (style.intensity * 0.08))
            )
            let lobeHeight = max(
                42,
                geometry.rect.height * CGFloat(1.02 + (seed * 0.55) + (style.intensity * 0.30))
            )
            let stagger = Double(index) / Double(lobeCount)
            let rawFlow = (time * flowRate) + stagger + (seed * 0.035)
            let cycle = rawFlow - rawFlow.rounded(.down)
            let travel = 1 - cycle
            let verticalWave = sin(
                (phaseTime * (0.30 + (seed * 0.16))) + (seed * .pi * 2)
            )
            let laneOffset = (seed - 0.5) * Double(geometry.rect.height) * 0.24
            let center = CGPoint(
                x: geometry.rect.minX
                    - (lobeWidth / 2)
                    + (CGFloat(travel) * (geometry.rect.width + lobeWidth)),
                y: geometry.rect.midY
                    + CGFloat(laneOffset)
                    + (CGFloat(verticalWave)
                        * geometry.rect.height
                        * CGFloat(0.025 + (style.intensity * 0.025)))
            )
            let rect = CGRect(
                x: center.x - (lobeWidth / 2),
                y: center.y - (lobeHeight / 2),
                width: lobeWidth,
                height: lobeHeight
            )
            let color = plasmaColor(for: index)
            let shading = GraphicsContext.Shading.radialGradient(
                Gradient(colors: [
                    Color.white.opacity(0.06 + (style.intensity * 0.30)),
                    color.opacity(0.16 + (style.intensity * 0.54)),
                    color.opacity(0),
                ]),
                center: center,
                startRadius: 0,
                endRadius: max(lobeWidth, lobeHeight) / 2
            )
            plasma.fill(Path(ellipseIn: rect), with: shading)
        }

        guard style.intensity >= 0.56 else { return }
        var filaments = context
        filaments.clip(to: geometry.path)
        let filamentCount = style.isUltra ? 2 : 1
        for filament in 0..<filamentCount {
            var path = Path()
            let verticalOffset = CGFloat(filament * 12) - CGFloat((filamentCount - 1) * 6)
            for step in 0...10 {
                let progress = CGFloat(step) / 10
                let x = geometry.rect.minX + (geometry.rect.width * progress)
                let wave = sin(
                    (Double(progress) * .pi * 3.2)
                        + (phaseTime * (1.45 + (Double(filament) * 0.35)))
                )
                let y =
                    geometry.rect.midY
                    + verticalOffset
                    + (CGFloat(wave) * geometry.rect.height * CGFloat(0.055 + (style.intensity * 0.045)))
                if step == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
            filaments.stroke(
                path,
                with: .linearGradient(
                    Gradient(colors: [
                        .clear,
                        style.highlightColor.opacity(0.10 + (style.intensity * 0.34)),
                        style.accentColor.opacity(0.06 + (style.intensity * 0.24)),
                        .clear,
                    ]),
                    startPoint: CGPoint(x: 0, y: geometry.rect.midY),
                    endPoint: CGPoint(x: geometry.rect.width, y: geometry.rect.midY)
                ),
                lineWidth: 0.6 + CGFloat(style.intensity * 0.9)
            )
        }
    }

    private func drawDirectionalSweep(
        in context: inout GraphicsContext,
        size: CGSize,
        time: TimeInterval
    ) {
        let geometry = fillGeometry(in: size)
        guard geometry.rect.width > 0 else { return }
        let duration = max(0.30, 0.78 - (style.intensity * 0.46))
        let cycle = time.truncatingRemainder(dividingBy: duration) / duration
        let phase = direction >= 0 ? cycle : 1 - cycle
        let beamWidth = max(28, geometry.rect.width * 0.22)
        let beamX = (-beamWidth / 2) + (CGFloat(phase) * (geometry.rect.width + beamWidth))
        let beamRect = CGRect(
            x: beamX - (beamWidth / 2),
            y: geometry.rect.minY - 4,
            width: beamWidth,
            height: geometry.rect.height + 8
        )

        var sweep = context
        sweep.clip(to: geometry.path)
        sweep.fill(
            Path(roundedRect: beamRect, cornerRadius: beamWidth / 2),
            with: .linearGradient(
                Gradient(colors: [
                    .clear,
                    style.highlightColor.opacity(0.24 + (style.intensity * 0.62)),
                    .clear,
                ]),
                startPoint: CGPoint(x: beamRect.minX, y: beamRect.midY),
                endPoint: CGPoint(x: beamRect.maxX, y: beamRect.midY)
            )
        )
    }

    private func drawParticles(
        in context: inout GraphicsContext,
        size: CGSize,
        time: TimeInterval
    ) {
        guard style.particleCount > 0, activeWidth > 12 else { return }
        let geometry = fillGeometry(in: size)
        let fillFraction = min(1, max(0, geometry.rect.width / max(size.width, 1)))
        let resolvedCount = max(
            1,
            Int((Double(style.particleCount) * max(0.42, Double(fillFraction))).rounded())
        )
        let escapedCount = Int(
            (Double(resolvedCount) * style.escapeChance).rounded()
        )

        for index in 0..<resolvedCount {
            let seed = unitSeed(index, salt: 0.71)
            let verticalSeed = unitSeed(index, salt: 1.93)
            let velocity = 0.07 + (style.motionSpeed * (0.045 + (seed * 0.022)))
            let rawPhase = (time * velocity) + seed
            let cycle = rawPhase - rawPhase.rounded(.down)
            let padding: CGFloat = 6
            let x =
                geometry.rect.maxX
                + padding
                - (CGFloat(cycle) * (geometry.rect.width + (padding * 2)))
            let wave = sin(
                (time * style.motionSpeed * (0.72 + (verticalSeed * 0.44)))
                    + (verticalSeed * .pi * 2)
            )
            let escapes =
                escapedCount > 0
                && ((index * 7) % resolvedCount) < escapedCount
            let y: CGFloat
            if escapes {
                let distance = 3 + (CGFloat(abs(wave)) * (5 + CGFloat(style.intensity * 4)))
                y =
                    index.isMultiple(of: 2)
                    ? geometry.rect.minY - distance
                    : geometry.rect.maxY + distance
            } else {
                y =
                    geometry.rect.midY
                    + (CGFloat(wave) * geometry.rect.height * CGFloat(0.18 + (style.intensity * 0.14)))
            }

            let edgeFade = max(0, sin(cycle * .pi))
            let opacity =
                (0.08 + (style.intensity * 0.47))
                * (0.70 + (seed * 0.30))
                * edgeFade
            let diameter = CGFloat(1.2 + (style.intensity * 2.0) + (seed * 1.2))
            let color = particleColor(for: index)
            let haloRect = CGRect(
                x: x - diameter,
                y: y - diameter,
                width: diameter * 2,
                height: diameter * 2
            )
            let coreRect = CGRect(
                x: x - (diameter / 2),
                y: y - (diameter / 2),
                width: diameter,
                height: diameter
            )
            context.fill(
                Path(ellipseIn: haloRect),
                with: .color(color.opacity(opacity * 0.20))
            )
            context.fill(
                Path(ellipseIn: coreRect),
                with: .color(color.opacity(opacity))
            )
        }
    }

    private func plasmaColor(for index: Int) -> Color {
        switch index % 4 {
        case 0: style.secondaryColor
        case 1: style.accentColor
        case 2: style.highlightColor
        default: style.baseColor
        }
    }

    private func particleColor(for index: Int) -> Color {
        switch index % 3 {
        case 0: style.highlightColor
        case 1: style.accentColor
        default: .white
        }
    }

    private func unitSeed(_ index: Int, salt: Double) -> Double {
        abs(sin((Double(index + 1) * 12.9898) + (salt * 78.233)) * 43_758.5453)
            .truncatingRemainder(dividingBy: 1)
    }
}
