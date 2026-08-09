import SwiftUI
import UIKit

struct WorkspaceInspectorView: View {
    private enum FullScreenDestination: Identifiable {
        case files
        case subagent(CodexTask)

        var id: String {
            switch self {
            case .files:
                "files"
            case .subagent(let task):
                "subagent-\(task.id)"
            }
        }
    }

    @Binding var selection: InspectorTab
    @Binding var isPresented: Bool
    let openPlan: (TimelineItem) -> Void
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var fullScreenDestination: FullScreenDestination?
    @State private var fullScreenRequest = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(selection.title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("workspace-tool-title")
                    Spacer(minLength: 0)
                    if let fullScreenControl {
                        FullScreenIconButton(
                            title: fullScreenControl.title,
                            accessibilityIdentifier: fullScreenControl.identifier,
                            action: openSelectedToolFullScreen
                        )
                    }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 44)

                Divider()

                InspectorContainerView(
                    tab: selection,
                    openPlan: openPlan,
                    openSubagent: { fullScreenDestination = .subagent($0) },
                    fullScreenRequest: fullScreenRequest
                )
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isPresented {
                    inspectorToolbar
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .fullScreenCover(item: $fullScreenDestination) { destination in
            switch destination {
            case .files:
                FullScreenFilesView()
                    .environmentObject(model)
            case .subagent(let task):
                SubagentOutputView(task: task)
                    .environmentObject(model)
            }
        }
        .onChange(of: model.selectedTaskID) {
            fullScreenDestination = nil
        }
        .onAppear { reconcileSelectionWithCapabilities() }
        .onChange(of: model.selectedProfile?.capabilities) { _, _ in
            reconcileSelectionWithCapabilities()
        }
    }

    private var fullScreenControl: (title: String, identifier: String)? {
        switch selection {
        case .changes:
            (String(localized: "Open review full screen"), "changes-popout-button")
        case .files:
            (String(localized: "Open files full screen"), "files-popout-button")
        case .terminal:
            (String(localized: "Open terminal full screen"), "terminal-popout-button")
        case .subagents, .sources, .plans:
            nil
        }
    }

    private func openSelectedToolFullScreen() {
        if selection == .files {
            fullScreenDestination = .files
        } else {
            fullScreenRequest &+= 1
        }
    }

    @ToolbarContentBuilder
    private var inspectorToolbar: some ToolbarContent {
        inspectorToolbarItem(.changes)
        if model.selectedProfile?.capabilities.supportsFiles == true {
            inspectorToolbarItem(.files)
        }
        if model.selectedProfile?.capabilities.supportsTerminal == true {
            inspectorToolbarItem(.terminal)
        }

        ToolbarSpacer(.fixed, placement: .topBarTrailing)

        ToolbarOverflowMenu {
            inspectorOverflowButton(.subagents)
            inspectorOverflowButton(.sources)
            inspectorOverflowButton(.plans)
        }

        if horizontalSizeClass == .compact {
            ToolbarItem(placement: .topBarPinnedTrailing) {
                Button {
                    isPresented = false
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
        }
    }

    private func inspectorToolbarItem(_ tab: InspectorTab) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                selection = tab
            } label: {
                Image(systemName: tab.systemImage)
            }
            .id("\(tab.rawValue)-\(tab == selection)")
            .foregroundStyle(tab == selection ? Color.accentColor : Color.secondary)
            .accessibilityLabel(tab.title)
            .accessibilityValue(tab == selection ? String(localized: "Selected") : "")
            .accessibilityAddTraits(tab == selection ? .isSelected : [])
            .accessibilityIdentifier("workspace-tool-\(tab.rawValue)")
            .help(tab.title)
        }
        .visibilityPriority(tab == selection ? .high : .automatic)
    }

    private func inspectorOverflowButton(_ tab: InspectorTab) -> some View {
        Button {
            selection = tab
        } label: {
            Label(tab.title, systemImage: tab.systemImage)
        }
        .accessibilityValue(tab == selection ? String(localized: "Selected") : "")
        .accessibilityIdentifier("workspace-tool-\(tab.rawValue)")
        .help(tab.title)
    }

    private func reconcileSelectionWithCapabilities() {
        let capabilities = model.selectedProfile?.capabilities
        let isAvailable =
            switch selection {
            case .files:
                capabilities?.supportsFiles == true
            case .terminal:
                capabilities?.supportsTerminal == true
            case .changes, .subagents, .sources, .plans:
                true
            }
        if !isAvailable { selection = .changes }
    }
}

struct InspectorContainerView: View {
    let tab: InspectorTab
    let openPlan: (TimelineItem) -> Void
    let openSubagent: (CodexTask) -> Void
    let fullScreenRequest: Int

    var body: some View {
        Group {
            switch tab {
            case .changes: ChangesView(fullScreenRequest: fullScreenRequest)
            case .files: FilesView()
            case .terminal: TerminalView(fullScreenRequest: fullScreenRequest)
            case .subagents: SubagentsView(openSubagent: openSubagent)
            case .sources: SourcesView()
            case .plans: PlansView(openPlan: openPlan)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}

struct FullScreenIconButton: View {
    let title: String
    let accessibilityIdentifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .accessibilityLabel(title)
        .accessibilityIdentifier(accessibilityIdentifier)
        .help(title)
    }
}

struct FullScreenSurfaceLayout<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let exitAccessibilityIdentifier: String
    private let leadingToolbarContent: AnyView
    private let toolbarContent: AnyView
    private let content: Content

    init(
        title: String,
        exitAccessibilityIdentifier: String,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.exitAccessibilityIdentifier = exitAccessibilityIdentifier
        self.leadingToolbarContent = AnyView(EmptyView())
        self.toolbarContent = AnyView(EmptyView())
        self.content = content()
    }

    init<LeadingToolbarContent: View>(
        title: String,
        exitAccessibilityIdentifier: String,
        @ViewBuilder leadingToolbarContent: () -> LeadingToolbarContent,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.exitAccessibilityIdentifier = exitAccessibilityIdentifier
        self.leadingToolbarContent = AnyView(leadingToolbarContent())
        self.toolbarContent = AnyView(EmptyView())
        self.content = content()
    }

    init<ToolbarContent: View>(
        title: String,
        exitAccessibilityIdentifier: String,
        @ViewBuilder toolbarContent: () -> ToolbarContent,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.exitAccessibilityIdentifier = exitAccessibilityIdentifier
        self.leadingToolbarContent = AnyView(EmptyView())
        self.toolbarContent = AnyView(toolbarContent())
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                leadingToolbarContent

                Text(verbatim: title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("full-screen-title")

                Spacer(minLength: 0)

                toolbarContent

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("Exit full screen")
                .accessibilityIdentifier(exitAccessibilityIdentifier)
                .help("Exit full screen")
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(minHeight: 52)

            Divider()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(uiColor: .systemBackground))
    }
}

private struct SubagentsView: View {
    @EnvironmentObject private var model: AppModel
    let openSubagent: (CodexTask) -> Void

    var body: some View {
        let subagents = model.selectedTaskSubagents
        let reportedStatuses = model.selectedTaskSubagentStatuses
        let activeSubagents = subagents.filter {
            !model.subagentLifecycleStatus(for: $0, reportedStatuses: reportedStatuses).isTerminal
        }
        let completedSubagents = subagents.filter {
            model.subagentLifecycleStatus(for: $0, reportedStatuses: reportedStatuses).isTerminal
        }

        Group {
            if model.selectedTask == nil {
                ContentUnavailableView(
                    "Choose a Task",
                    systemImage: "person.2",
                    description: Text("Select a task to see its subagents.")
                )
            } else if model.isLoadingSelectedTaskDetails,
                reportedStatuses.isEmpty
            {
                ProgressView("Loading subagents…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if subagents.isEmpty {
                ContentUnavailableView(
                    "No Subagents",
                    systemImage: "person.2",
                    description: Text("Subagents created by this task will appear here.")
                )
            } else {
                List {
                    agentSection("Active", tasks: activeSubagents, reportedStatuses: reportedStatuses)
                    agentSection("Done", tasks: completedSubagents, reportedStatuses: reportedStatuses)
                }
                .listStyle(.plain)
            }
        }
        .accessibilityIdentifier("subagents-view")
    }

    @ViewBuilder
    private func agentSection(
        _ title: LocalizedStringKey,
        tasks: [CodexTask],
        reportedStatuses: [String: SubagentLifecycleStatus]
    ) -> some View {
        Section {
            if tasks.isEmpty {
                Text("None")
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(tasks) { task in
                    Button {
                        openSubagent(task)
                    } label: {
                        SubagentRow(
                            task: task,
                            lifecycleStatus: model.subagentLifecycleStatus(
                                for: task,
                                reportedStatuses: reportedStatuses
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("subagent-\(task.id)")
                    .accessibilityLabel(subagentAccessibilityLabel(task, reportedStatuses: reportedStatuses))
                    .accessibilityHint("Opens this subagent's output full screen")
                }
            }
        } header: {
            HStack {
                Text(title)
                Spacer()
                Text(verbatim: "\(tasks.count)")
                    .monospacedDigit()
            }
        }
    }

    private func subagentAccessibilityLabel(
        _ task: CodexTask,
        reportedStatuses: [String: SubagentLifecycleStatus]
    ) -> String {
        let name = task.agentNickname ?? task.title
        let status = model.subagentLifecycleStatus(for: task, reportedStatuses: reportedStatuses).title
        guard let role = task.agentRole, !role.isEmpty else {
            return "\(name), \(status)"
        }
        return "\(name), \(role), \(status)"
    }
}

private struct SubagentRow: View {
    let task: CodexTask
    let lifecycleStatus: SubagentLifecycleStatus

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
                .padding(.top, 6)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: task.agentNickname ?? task.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(task.updatedAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }

                if let role = task.agentRole, !role.isEmpty {
                    Text(verbatim: role)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if task.agentNickname != nil {
                    Text(verbatim: task.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Text(lifecycleStatus.title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(statusColor)
            }

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .frame(minHeight: 44)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(lifecycleStatus.title)
    }

    private var statusColor: Color {
        switch lifecycleStatus {
        case .pendingInit: .secondary
        case .running: .blue
        case .interrupted, .errored: .red
        case .completed, .shutdown: .green
        case .notFound: .secondary
        }
    }
}

private struct SubagentOutputView: View {
    @EnvironmentObject private var model: AppModel
    let task: CodexTask
    @State private var loadState: SurfaceLoadState = .idle
    @State private var loadGeneration: UUID?

    var body: some View {
        let currentTask = model.tasks.first(where: { $0.id == task.id }) ?? task
        let timelineItems = model.timelineItems(for: task.id)
        let reportedStatuses = model.selectedTaskSubagentStatuses
        let lifecycleStatus = model.subagentLifecycleStatus(
            for: currentTask,
            reportedStatuses: reportedStatuses
        )

        FullScreenSurfaceLayout(
            title: displayName(for: currentTask),
            exitAccessibilityIdentifier: "subagent-output-exit",
            toolbarContent: {
                if loadState.isLoading, !timelineItems.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Refreshing subagent output")
                }

                Button {
                    Task { await loadOutput() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .disabled(loadState.isLoading)
                .accessibilityLabel("Refresh subagent output")
                .accessibilityIdentifier("subagent-output-refresh")
                .help("Refresh subagent output")
            }
        ) {
            VStack(spacing: 0) {
                summary(currentTask: currentTask, lifecycleStatus: lifecycleStatus)
                Divider()
                outputContent(timelineItems: timelineItems, lifecycleStatus: lifecycleStatus)
            }
        }
        .task(id: task.id) {
            await loadOutput()
        }
    }

    private func displayName(for task: CodexTask) -> String {
        task.agentNickname ?? task.title
    }

    private func summary(
        currentTask: CodexTask,
        lifecycleStatus: SubagentLifecycleStatus
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(lifecycleStatus.title, systemImage: lifecycleStatus.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(lifecycleStatus.tintColor)
                    .accessibilityIdentifier("subagent-output-status")

                Spacer(minLength: 8)

                Text(currentTask.updatedAt, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            if let role = currentTask.agentRole, !role.isEmpty {
                Text(verbatim: role)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("subagent-output-role")
            }

            if currentTask.agentNickname != nil {
                Text(verbatim: currentTask.title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            subagentSummaryAccessibilityLabel(
                currentTask: currentTask,
                lifecycleStatus: lifecycleStatus
            )
        )
        .accessibilityIdentifier("subagent-output-summary")
    }

    private func subagentSummaryAccessibilityLabel(
        currentTask: CodexTask,
        lifecycleStatus: SubagentLifecycleStatus
    ) -> String {
        let role = currentTask.agentRole.flatMap { $0.isEmpty ? nil : $0 }
        let underlyingTitle = currentTask.agentNickname == nil ? nil : currentTask.title
        return [displayName(for: currentTask), role, underlyingTitle, lifecycleStatus.title]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    @ViewBuilder
    private func outputContent(
        timelineItems: [TimelineItem],
        lifecycleStatus: SubagentLifecycleStatus
    ) -> some View {
        if loadState.isLoading, timelineItems.isEmpty {
            ProgressView("Loading subagent output…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("subagent-output-loading")
        } else if let message = loadState.errorMessage, timelineItems.isEmpty {
            ContentUnavailableView {
                Label("Couldn’t Load Output", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: message)
            } actions: {
                Button("Try Again") {
                    Task { await loadOutput() }
                }
                .accessibilityIdentifier("subagent-output-retry")
            }
            .accessibilityIdentifier("subagent-output-error")
        } else if timelineItems.isEmpty {
            ContentUnavailableView {
                Label("No Output Yet", systemImage: "text.bubble")
            } description: {
                Text(emptyOutputDescription(lifecycleStatus: lifecycleStatus))
            }
            .accessibilityIdentifier("subagent-output-empty")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if let message = loadState.errorMessage {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Label("Refresh Failed", systemImage: "exclamationmark.triangle")
                                .font(.callout.weight(.semibold))
                            Text(verbatim: message)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            Button("Retry") {
                                Task { await loadOutput() }
                            }
                        }
                        .padding(12)
                        .background(Color.orange.opacity(0.12), in: .rect(cornerRadius: 12))
                        .accessibilityIdentifier("subagent-output-refresh-error")
                    }

                    ForEach(timelineItems) { item in
                        SubagentTimelineItemView(item: item)
                    }
                }
                .frame(maxWidth: 800)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
            }
            .refreshable {
                await loadOutput()
            }
            .accessibilityIdentifier("subagent-output-timeline")
        }
    }

    private func emptyOutputDescription(
        lifecycleStatus: SubagentLifecycleStatus
    ) -> LocalizedStringKey {
        lifecycleStatus.isTerminal
            ? "This subagent did not produce any timeline output."
            : "This subagent is working. Its timeline output will appear here."
    }

    private func loadOutput() async {
        let generation = UUID()
        loadGeneration = generation
        loadState = .loading
        do {
            try await model.loadSubagentOutput(taskID: task.id)
            guard !Task.isCancelled, loadGeneration == generation else { return }
            loadState = .loaded
        } catch {
            guard !Task.isCancelled, loadGeneration == generation else { return }
            loadState = .failed(message: error.localizedDescription)
        }
    }
}

private struct SubagentTimelineItemView: View {
    let item: TimelineItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(title, systemImage: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(item.kind == .error ? Color.red : Color.secondary)

                Spacer(minLength: 8)

                if item.state == .streaming || item.state == .pending {
                    Text(item.state == .streaming ? "Live" : "Pending")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.blue)
                } else if item.state == .failed || item.state == .cancelled {
                    Text(item.state == .failed ? "Failed" : "Cancelled")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.red)
                }

                Text(item.createdAt, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            timelineBody

            if let cwd = item.metadata["cwd"], !cwd.isEmpty {
                Text(verbatim: cwd)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
            }
        }
        .padding(item.kind == .userMessage || item.kind == .notice || item.kind == .error ? 12 : 0)
        .background {
            if item.kind == .userMessage || item.kind == .notice || item.kind == .error {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(
                        item.kind == .error
                            ? Color.red.opacity(0.08)
                            : Color(uiColor: .secondarySystemBackground))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            if item.kind != .userMessage && item.kind != .notice && item.kind != .error {
                Divider().opacity(0.45)
            }
        }
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("subagent-output-item-\(item.id)")
    }

    @ViewBuilder
    private var timelineBody: some View {
        switch item.kind {
        case .assistantMessage, .reasoning, .plan:
            ChatMarkdownView(
                source: item.body,
                isStreaming: item.state == .streaming
            )
        case .command, .commandOutput:
            Text(verbatim: item.body)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .fileChange:
            Text(verbatim: item.body)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .mcpToolCall, .dynamicToolCall, .collaboration, .webSearch, .imageView,
            .userMessage, .approval, .notice, .error:
            Text(verbatim: item.body)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var title: String {
        if let title = item.title, !title.isEmpty { return title }
        return switch item.kind {
        case .userMessage: String(localized: "Prompt")
        case .assistantMessage: String(localized: "Response")
        case .reasoning: String(localized: "Reasoning")
        case .command: String(localized: "Command")
        case .commandOutput: String(localized: "Command Output")
        case .fileChange: String(localized: "File Change")
        case .mcpToolCall: String(localized: "MCP Tool")
        case .dynamicToolCall: String(localized: "Tool")
        case .collaboration: String(localized: "Collaboration")
        case .webSearch: String(localized: "Web Search")
        case .imageView: String(localized: "Image View")
        case .plan: String(localized: "Plan")
        case .approval: String(localized: "Approval")
        case .notice: String(localized: "Notice")
        case .error: String(localized: "Error")
        }
    }

    private var systemImage: String {
        switch item.kind {
        case .userMessage: "person.crop.circle"
        case .assistantMessage: "text.bubble"
        case .reasoning: "brain"
        case .command, .commandOutput: "terminal"
        case .fileChange: "doc.badge.gearshape"
        case .mcpToolCall: "shippingbox"
        case .dynamicToolCall: "wrench.and.screwdriver"
        case .collaboration: "person.2"
        case .webSearch: "magnifyingglass"
        case .imageView: "photo"
        case .plan: "list.bullet.clipboard"
        case .approval: "hand.raised"
        case .notice: "info.circle"
        case .error: "exclamationmark.triangle"
        }
    }
}

extension SubagentLifecycleStatus {
    fileprivate var tintColor: Color {
        switch self {
        case .pendingInit, .notFound: .secondary
        case .running: .blue
        case .interrupted, .errored: .red
        case .completed, .shutdown: .green
        }
    }

    fileprivate var systemImage: String {
        switch self {
        case .pendingInit: "clock"
        case .running: "bolt.fill"
        case .interrupted: "pause.circle.fill"
        case .completed, .shutdown: "checkmark.circle.fill"
        case .errored: "xmark.circle.fill"
        case .notFound: "questionmark.circle"
        }
    }
}

private struct SourcesView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if model.selectedTask == nil {
                ContentUnavailableView(
                    "Choose a Task",
                    systemImage: "link",
                    description: Text("Select a task to see its sources.")
                )
            } else if sources.isEmpty, model.isLoadingSelectedTaskDetails {
                ProgressView("Loading sources…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sources.isEmpty {
                ContentUnavailableView(
                    "No Sources",
                    systemImage: "link",
                    description: Text("Sources used by this task will appear here.")
                )
            } else {
                List(sources) { source in
                    if let url = source.openURL {
                        Link(destination: url) {
                            SourceRow(source: source, showsDisclosure: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("source-\(source.id)")
                    } else {
                        SourceRow(source: source, showsDisclosure: false)
                            .accessibilityIdentifier("source-\(source.id)")
                    }
                }
                .listStyle(.plain)
            }
        }
        .accessibilityIdentifier("sources-view")
    }

    private var sources: [InspectorSource] {
        var seen = Set<String>()
        var sources: [InspectorSource] = []
        for item in model.selectedTaskTimeline {
            if let encoded = item.metadata["source_refs"]?.data(using: .utf8),
                let references = try? JSONDecoder().decode([InspectorSourceReference].self, from: encoded)
            {
                for (index, reference) in references.enumerated() {
                    let source = InspectorSource(itemID: item.id, index: index, reference: reference)
                    if seen.insert(source.deduplicationKey).inserted {
                        sources.append(source)
                    }
                }
            }
            if let source = InspectorSource(item: item),
                seen.insert(source.deduplicationKey).inserted
            {
                sources.append(source)
            }
        }
        return sources
    }
}

struct InspectorSourceReference: Decodable {
    let kind: String
    let title: String
    let path: String?
    let url: String?
}

struct InspectorSource: Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let kind: String
    let rawURL: String?
    let rawPath: String?

    init(itemID: String, index: Int, reference: InspectorSourceReference) {
        id = "\(itemID)-\(index)"
        title = reference.title
        kind = reference.kind
        rawURL = reference.url
        rawPath = reference.path
        if let rawURL = reference.url,
            let host = URL(string: rawURL)?.host,
            !host.isEmpty
        {
            subtitle = host
        } else {
            subtitle = reference.path
        }
    }

    init?(item: TimelineItem) {
        let metadata = item.metadata
        let itemType = metadata["item_type"] ?? ""
        let knownTypes = [
            "webSearch",
            "mcpToolCall",
            "dynamicToolCall",
            "web_search",
            "mcp_tool_call",
            "dynamic_tool_call",
        ]
        let sourceKind = metadata["source_kind"] ?? ""
        let knownKinds = ["web_search", "mcp", "tool"]
        guard knownTypes.contains(itemType) || knownKinds.contains(sourceKind) else { return nil }

        let toolData = Self.decodedToolData(metadata["data"])
        let dataQuery = Self.firstString(
            in: toolData,
            paths: [
                ["query"],
                ["rawInput", "query"],
                ["item", "arguments", "query"],
            ]
        )
        let dataServer = Self.firstString(
            in: toolData,
            paths: [["server"], ["item", "server"]]
        )
        let dataTool = Self.firstString(
            in: toolData,
            paths: [["tool"], ["item", "tool"]]
        )
        id = item.id
        kind = sourceKind.isEmpty ? itemType : sourceKind
        rawURL =
            metadata["source_url"]
            ?? Self.firstString(
                in: toolData,
                paths: [
                    ["url"],
                    ["rawInput", "url"],
                    ["item", "url"],
                    ["item", "arguments", "url"],
                ]
            )
        rawPath =
            metadata["source_path"]
            ?? Self.firstString(
                in: toolData,
                paths: [
                    ["path"],
                    ["filename"],
                    ["rawInput", "path"],
                    ["item", "path"],
                    ["item", "arguments", "path"],
                ]
            )
        let toolFirstTitle = [
            "mcpToolCall",
            "dynamicToolCall",
            "mcp_tool_call",
            "dynamic_tool_call",
        ].contains(itemType)
        let derivedTitle =
            toolFirstTitle
            ? (dataTool ?? dataQuery)
            : (dataQuery ?? dataTool)
        title =
            metadata["source_title"]
            ?? metadata["query"]
            ?? derivedTitle
            ?? rawPath
            ?? item.title
            ?? item.body.split(separator: "\n", maxSplits: 1).first.map(String.init)
            ?? String(localized: "Source")

        if let rawURL,
            let host = URL(string: rawURL)?.host,
            !host.isEmpty
        {
            subtitle = host
        } else if let server = metadata["server"] ?? dataServer, !server.isEmpty {
            subtitle = server
        } else if let query = metadata["query"] ?? dataQuery, query != title {
            subtitle = query
        } else if let rawPath, rawPath != title {
            subtitle = rawPath
        } else {
            subtitle = nil
        }
    }

    private static func decodedToolData(_ encoded: String?) -> JSONValue? {
        guard let data = encoded?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    private static func firstString(
        in value: JSONValue?,
        paths: [[String]]
    ) -> String? {
        for path in paths {
            var candidate = value
            for component in path {
                candidate = candidate?[component]
            }
            if let rawString = candidate?.stringValue {
                let string = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !string.isEmpty else { continue }
                return string
            }
        }
        return nil
    }

    var openURL: URL? {
        guard let rawURL, let url = URL(string: rawURL),
            ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        else { return nil }
        return url
    }

    var deduplicationKey: String {
        [kind.lowercased(), rawURL ?? "", rawPath ?? "", title].joined(separator: "|")
    }

    var systemImage: String {
        switch kind {
        case "web_search", "webSearch": "magnifyingglass"
        case "mcp", "mcpToolCall", "mcp_tool_call": "shippingbox"
        case "tool", "dynamicToolCall", "dynamic_tool_call": "wrench.and.screwdriver"
        case "image": "photo"
        case "file": "doc"
        case "skill": "bolt"
        default: "link"
        }
    }
}

private struct SourceRow: View {
    let source: InspectorSource
    let showsDisclosure: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: source.systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: source.title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if let subtitle = source.subtitle {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)
            if showsDisclosure {
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

private struct PlansView: View {
    @EnvironmentObject private var model: AppModel
    let openPlan: (TimelineItem) -> Void

    var body: some View {
        Group {
            if model.selectedTask == nil {
                ContentUnavailableView(
                    "Choose a Task",
                    systemImage: "list.bullet.clipboard",
                    description: Text("Select a task to see its plans.")
                )
            } else if plans.isEmpty, model.isLoadingSelectedTaskDetails {
                ProgressView("Loading plans…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if plans.isEmpty {
                ContentUnavailableView(
                    "No Plans",
                    systemImage: "list.bullet.clipboard",
                    description: Text("Plans created in this task will appear here.")
                )
            } else {
                List(plans) { plan in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .center, spacing: 8) {
                            Text(verbatim: plan.title ?? String(localized: "Plan"))
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 8)
                            Text(plan.createdAt, style: .time)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            FullScreenIconButton(
                                title: String(localized: "Open plan full screen"),
                                accessibilityIdentifier: "sidebar-plan-full-screen-\(plan.id)",
                                action: { openPlan(plan) }
                            )
                        }
                        ChatMarkdownView(
                            source: plan.body,
                            isStreaming: plan.state == .streaming
                        )
                        .font(.callout)
                    }
                    .padding(.vertical, 6)
                }
                .listStyle(.plain)
            }
        }
        .accessibilityIdentifier("plans-view")
    }

    private var plans: [TimelineItem] {
        var newestByTurn: [String: TimelineItem] = [:]
        for plan in model.selectedTaskTimeline.filter({ $0.kind == .plan }) {
            let key = plan.turnID ?? plan.id
            if newestByTurn[key].map({ $0.createdAt < plan.createdAt }) ?? true {
                newestByTurn[key] = plan
            }
        }
        return newestByTurn.values.sorted { $0.createdAt > $1.createdAt }
    }
}

private struct ChangesView: View {
    @EnvironmentObject private var model: AppModel
    let allowsExpansion: Bool
    let fullScreenRequest: Int
    @State private var selectedPath: String?
    @State private var isPoppedOut = false

    init(
        allowsExpansion: Bool = true,
        fullScreenRequest: Int = 0,
        selectedPath: String? = nil
    ) {
        self.allowsExpansion = allowsExpansion
        self.fullScreenRequest = fullScreenRequest
        _selectedPath = State(initialValue: selectedPath)
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.diffs.count > 1 {
                Menu {
                    Picker("Changed file", selection: $selectedPath) {
                        ForEach(model.diffs) { diff in
                            Text("\(diff.path)  +\(diff.additions) −\(diff.deletions)")
                                .tag(Optional(diff.path))
                        }
                    }
                } label: {
                    changedFileHeader(showsDisclosure: true)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .accessibilityLabel("Changed file")
                .accessibilityValue(selectedDiffAccessibilityValue)
                .accessibilityHint("Choose a changed file to review")
                .accessibilityIdentifier("changed-file-menu")
                Divider()
            } else if !model.diffs.isEmpty {
                changedFileHeader(showsDisclosure: false)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("changed-file-summary")
                    .accessibilityLabel("Changed file")
                    .accessibilityValue(selectedDiffAccessibilityValue)
                Divider()
            }

            if let diff = selectedDiff {
                if diff.isBinary {
                    ContentUnavailableView(
                        "Binary File Changed",
                        systemImage: "doc.badge.ellipsis",
                        description: Text(diff.path)
                    )
                } else {
                    GeometryReader { geometry in
                        ScrollView([.vertical, .horizontal]) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(diff.lines) { line in
                                    HStack(spacing: 8) {
                                        Text(line.oldLine.map(String.init) ?? " ")
                                            .frame(width: 30, alignment: .trailing)
                                            .foregroundStyle(.tertiary)
                                        Text(line.newLine.map(String.init) ?? " ")
                                            .frame(width: 30, alignment: .trailing)
                                            .foregroundStyle(.tertiary)
                                        Text(verbatim: prefix(line.kind) + line.text)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .frame(minWidth: geometry.size.width, alignment: .leading)
                                    .font(.caption.monospaced())
                                    .padding(.vertical, 2)
                                    .background(color(line.kind))
                                }
                            }
                            .frame(minWidth: geometry.size.width, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(.vertical)
                        }
                    }
                }
            } else if model.isLoadingSelectedTaskDetails || model.isLoadingTaskDiff,
                model.selectedTask != nil
            {
                ProgressView("Loading changes…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let message = model.selectedTaskDetailsState.errorMessage {
                ContentUnavailableView {
                    Label("Could Not Load Changes", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") {
                        Task { await model.refreshSelectedTaskDetails() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if model.selectedTask == nil {
                ContentUnavailableView(
                    "Choose a Task",
                    systemImage: "text.bubble",
                    description: Text("Select a task to inspect its changes.")
                )
            } else {
                ContentUnavailableView(
                    "No Changes Yet",
                    systemImage: "checkmark.circle",
                    description: Text("Changes will appear here as they arrive.")
                )
            }
        }
        .onAppear(perform: reconcileSelection)
        .onChange(of: fullScreenRequest) { _, _ in
            if allowsExpansion { isPoppedOut = true }
        }
        .onChange(of: model.diffs.map(\.path)) { _, _ in reconcileSelection() }
        .onChange(of: model.selectedTaskID) { _, _ in reconcileSelection() }
        .fullScreenCover(isPresented: $isPoppedOut) {
            FullScreenSurfaceLayout(
                title: String(localized: "Review changes"),
                exitAccessibilityIdentifier: "changes-popout-close"
            ) {
                ChangesView(allowsExpansion: false, selectedPath: selectedDiff?.path)
                    .environmentObject(model)
            }
        }
    }

    private var changeSummary: String {
        let additions = model.diffs.reduce(0) { $0 + $1.additions }
        let deletions = model.diffs.reduce(0) { $0 + $1.deletions }
        return "+\(additions) −\(deletions)"
    }

    private func changedFileHeader(showsDisclosure: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.text")
                .foregroundStyle(.secondary)
            Text(selectedDiff?.path ?? String(localized: "Choose Changed File"))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(changeSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            if showsDisclosure {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    private var selectedDiff: FileDiff? {
        model.diffs.first(where: { $0.path == (selectedPath ?? model.diffs.first?.path) })
    }

    private var selectedDiffAccessibilityValue: String {
        guard let selectedDiff else { return String(localized: "No changed file selected") }
        return String(
            localized: "\(selectedDiff.path), \(selectedDiff.additions) additions, \(selectedDiff.deletions) deletions"
        )
    }

    private func reconcileSelection() {
        if let selectedPath, model.diffs.contains(where: { $0.path == selectedPath }) { return }
        selectedPath = model.diffs.first?.path
    }

    private func prefix(_ kind: DiffLineKind) -> String { kind == .addition ? "+ " : kind == .deletion ? "− " : "  " }
    private func color(_ kind: DiffLineKind) -> Color {
        kind == .addition ? .green.opacity(0.15) : kind == .deletion ? .red.opacity(0.15) : .clear
    }
}

private struct FullScreenFilesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showsFileTree = true

    var body: some View {
        FullScreenSurfaceLayout(
            title: fullScreenTitle,
            exitAccessibilityIdentifier: "files-popout-close",
            leadingToolbarContent: {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showsFileTree.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.leading")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel(fileTreeToggleTitle)
                .accessibilityIdentifier("files-sidebar-toggle")
                .help(fileTreeToggleTitle)
            }
        ) {
            FilesView(isFullScreen: true, showsFileTree: showsFileTree)
                .environmentObject(model)
        }
    }

    private var fullScreenTitle: String {
        guard let path = model.fileDocument?.path else { return String(localized: "Files") }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    private var fileTreeToggleTitle: String {
        showsFileTree ? String(localized: "Hide file tree") : String(localized: "Show file tree")
    }
}

private struct FileTreeRow: Identifiable {
    let file: RemoteFile
    let depth: Int

    var id: String { "\(depth)-\(file.path)" }
}

private struct FilesView: View {
    @EnvironmentObject private var model: AppModel
    private let isFullScreen: Bool
    private let showsFileTree: Bool
    @State private var history: [String] = []
    @State private var openingFilePath: String?
    @State private var directoryCache: [String: [RemoteFile]] = [:]
    @State private var expandedDirectories = Set<String>()

    init(isFullScreen: Bool = false, showsFileTree: Bool = false) {
        self.isFullScreen = isFullScreen
        self.showsFileTree = showsFileTree
    }

    var body: some View {
        Group {
            if isFullScreen {
                HStack(spacing: 0) {
                    if showsFileTree {
                        fileTreeSidebar
                            .frame(minWidth: 220, idealWidth: 280, maxWidth: 340)
                        Divider()
                    }
                    ZStack(alignment: .topLeading) {
                        Color.clear
                            .accessibilityHidden(true)
                        fileContent
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .layoutPriority(1)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("file-content-pane")
                }
            } else {
                fileContent
            }
        }
        .task(id: model.selectedProjectID) {
            openingFilePath = nil
            history = []
            directoryCache = [:]
            expandedDirectories = []
            if model.selectedProject != nil, model.filesState == .idle {
                await model.loadFiles()
            }
            captureCurrentDirectory()
        }
        .onChange(of: model.fileDocument?.path) { _, path in
            if path != nil {
                openingFilePath = nil
            }
        }
        .onChange(of: model.filesState) { _, _ in
            captureCurrentDirectory()
        }
        .onChange(of: model.fileEntries) { _, _ in
            captureCurrentDirectory()
        }
        .onChange(of: model.currentFileDirectory) { _, _ in
            expandCurrentPath()
        }
    }

    @ViewBuilder
    private var fileContent: some View {
        if model.selectedProfile?.capabilities.supportsFiles != true {
            ContentUnavailableView(
                "Files Unavailable",
                systemImage: "folder.badge.questionmark",
                description: Text("This T3 connection does not expose file browsing yet.")
            )
        } else if let document = model.fileDocument {
            filePreview(document)
        } else if let openingFilePath {
            VStack(spacing: 0) {
                filePreviewHeader(path: openingFilePath, byteCount: nil)
                Divider()
                ProgressView("Opening file…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            VStack(spacing: 0) {
                fileNavigationBar
                Divider()
                fileBrowser
            }
        }
    }

    private func filePreview(_ document: RemoteFileContent) -> some View {
        VStack(spacing: 0) {
            filePreviewHeader(path: document.path, byteCount: document.byteCount)
            Divider()
            ScrollView(.vertical) {
                FormattedFileContentView(path: document.path, source: document.text)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(16)
            }
            .accessibilityIdentifier("file-preview")
        }
    }

    private func filePreviewHeader(path: String, byteCount: Int64?) -> some View {
        HStack(spacing: 8) {
            Button(action: closePreview) {
                Label("Back to Files", systemImage: "chevron.left")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
            }
            .accessibilityIdentifier("file-preview-close")

            Image(systemName: "doc.text")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if let byteCount {
                Text(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 16)
        .padding(.vertical, 4)
        .frame(minHeight: 52)
    }

    private var fileNavigationBar: some View {
        HStack(spacing: 4) {
            Button(action: goBack) {
                Label("Back", systemImage: "chevron.left")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
            }
            .disabled(history.isEmpty || model.isLoadingFiles)

            Button(action: goUp) {
                Label("Up One Folder", systemImage: "arrow.up")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
            }
            .disabled(model.currentFileDirectory.isEmpty || model.isLoadingFiles)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button {
                        navigate(to: "", recordsHistory: true)
                    } label: {
                        Label(model.selectedProject?.name ?? String(localized: "Project"), systemImage: "folder")
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                    }
                    .disabled(model.currentFileDirectory.isEmpty)
                    .accessibilityLabel(model.selectedProject?.name ?? String(localized: "Project root"))

                    ForEach(breadcrumbs, id: \.path) { crumb in
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                        Button(crumb.name) {
                            navigate(to: crumb.path, recordsHistory: true)
                        }
                        .buttonStyle(.plain)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .disabled(crumb.path == model.currentFileDirectory)
                    }
                }
            }

            Button {
                Task { await model.loadFiles() }
            } label: {
                Label("Refresh Current Folder", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
            }
            .disabled(model.selectedProject == nil || model.isLoadingFiles)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var fileBrowser: some View {
        switch model.filesState {
        case .idle, .loading:
            ProgressView("Loading \(currentDirectoryName)…")
                .frame(maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Could Not Load Files", systemImage: "exclamationmark.triangle.fill")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { Task { await model.loadFiles() } }
                    .buttonStyle(.borderedProminent)
            }
            .frame(minHeight: 180)
        case .loaded:
            if model.fileEntries.isEmpty {
                ContentUnavailableView(
                    "Empty Folder",
                    systemImage: "folder",
                    description: Text(currentDirectoryName)
                )
                .frame(minHeight: 180)
            } else {
                List(model.fileEntries) { file in
                    Button {
                        open(file)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: fileImage(file.kind))
                                .foregroundStyle(file.kind == .directory ? Color.accentColor : Color.secondary)
                                .frame(width: 22)
                            Text(file.name)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            if let count = file.byteCount, file.kind == .file {
                                Text(ByteCountFormatter.string(fromByteCount: count, countStyle: .file))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if file.kind == .directory {
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("file-entry-\(file.path)")
                    .accessibilityHint(
                        file.kind == .directory
                            ? String(localized: "Opens folder")
                            : String(localized: "Opens file preview")
                    )
                }
                .listStyle(.plain)
                .frame(minHeight: 180)
            }
        }
    }

    private var fileTreeSidebar: some View {
        let rows = fileTreeRows

        return VStack(spacing: 0) {
            Button {
                navigateFromTree(to: "")
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 22)
                    Text(model.selectedProject?.name ?? String(localized: "Project"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Project root")
            .accessibilityIdentifier("file-tree-root")

            Divider()

            if rows.isEmpty, model.filesState == .loading {
                ProgressView("Loading files…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty {
                ContentUnavailableView(
                    "No Files",
                    systemImage: "folder",
                    description: Text("Open or refresh a folder to populate the file tree.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            fileTreeRow(row)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .scrollIndicators(.visible)
            }
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .accessibilityIdentifier("file-tree-sidebar")
    }

    private func fileTreeRow(_ row: FileTreeRow) -> some View {
        HStack(spacing: 0) {
            Color.clear
                .frame(width: CGFloat(row.depth) * 16)
                .accessibilityHidden(true)

            if row.file.kind == .directory {
                Button {
                    toggleDirectory(row.file)
                } label: {
                    Image(systemName: expandedDirectories.contains(row.file.path) ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    "\(expandedDirectories.contains(row.file.path) ? String(localized: "Collapse") : String(localized: "Expand")) \(row.file.name)"
                )
            } else {
                Color.clear
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
            }

            Button {
                selectTreeEntry(row.file)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: fileImage(row.file.kind))
                        .foregroundStyle(row.file.kind == .directory ? Color.accentColor : Color.secondary)
                        .frame(width: 20)
                    Text(row.file.name)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                }
                .padding(.trailing, 12)
                .frame(minWidth: 132, maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("file-tree-entry-\(row.file.path)")
            .accessibilityHint(
                row.file.kind == .directory
                    ? String(localized: "Opens folder")
                    : String(localized: "Opens file preview")
            )
        }
        .background(isSelectedTreeEntry(row.file) ? Color.accentColor.opacity(0.14) : Color.clear)
    }

    private var fileTreeRows: [FileTreeRow] {
        var rows: [FileTreeRow] = []
        var visitedDirectories = Set<String>()

        if let entries = directoryCache[""] {
            appendTreeRows(
                entries,
                depth: 0,
                rows: &rows,
                visitedDirectories: &visitedDirectories
            )
        } else if !model.currentFileDirectory.isEmpty {
            let components = model.currentFileDirectory.split(separator: "/").map(String.init)
            for index in components.indices {
                let path = components.prefix(index + 1).joined(separator: "/")
                rows.append(
                    FileTreeRow(
                        file: RemoteFile(path: path, name: components[index], kind: .directory),
                        depth: index
                    )
                )
            }
            if let entries = directoryCache[model.currentFileDirectory] {
                appendTreeRows(
                    entries,
                    depth: components.count,
                    rows: &rows,
                    visitedDirectories: &visitedDirectories
                )
            }
        }

        return rows
    }

    private func appendTreeRows(
        _ entries: [RemoteFile],
        depth: Int,
        rows: inout [FileTreeRow],
        visitedDirectories: inout Set<String>
    ) {
        for file in entries {
            rows.append(FileTreeRow(file: file, depth: depth))
            guard file.kind == .directory,
                expandedDirectories.contains(file.path),
                !visitedDirectories.contains(file.path),
                let children = directoryCache[file.path]
            else { continue }
            visitedDirectories.insert(file.path)
            appendTreeRows(
                children,
                depth: depth + 1,
                rows: &rows,
                visitedDirectories: &visitedDirectories
            )
        }
    }

    private func captureCurrentDirectory() {
        guard model.filesState == .loaded else { return }
        directoryCache[model.currentFileDirectory] = model.fileEntries
        expandCurrentPath()
    }

    private func expandCurrentPath() {
        let components = model.currentFileDirectory.split(separator: "/").map(String.init)
        for index in components.indices {
            expandedDirectories.insert(components.prefix(index + 1).joined(separator: "/"))
        }
    }

    private func toggleDirectory(_ file: RemoteFile) {
        guard file.kind == .directory else { return }
        if expandedDirectories.contains(file.path) {
            expandedDirectories.remove(file.path)
        } else {
            expandedDirectories.insert(file.path)
            if directoryCache[file.path] == nil {
                navigateFromTree(to: file.path)
            }
        }
    }

    private func selectTreeEntry(_ file: RemoteFile) {
        if file.kind == .directory {
            expandedDirectories.insert(file.path)
            navigateFromTree(to: file.path)
        } else {
            openPreview(file)
        }
    }

    private func navigateFromTree(to path: String) {
        if model.fileDocument != nil || openingFilePath != nil {
            closePreview()
        }
        navigate(to: path, recordsHistory: true)
    }

    private func isSelectedTreeEntry(_ file: RemoteFile) -> Bool {
        switch file.kind {
        case .directory:
            model.fileDocument == nil && model.currentFileDirectory == file.path
        case .file, .symbolicLink:
            model.fileDocument?.path == file.path || openingFilePath == file.path
        }
    }

    private var breadcrumbs: [(name: String, path: String)] {
        let components = model.currentFileDirectory.split(separator: "/").map(String.init)
        return components.enumerated().map { index, name in
            (name, components.prefix(index + 1).joined(separator: "/"))
        }
    }

    private var currentDirectoryName: String {
        if model.currentFileDirectory.isEmpty {
            return model.selectedProject?.name ?? String(localized: "project")
        }
        return URL(fileURLWithPath: model.currentFileDirectory).lastPathComponent
    }

    private func open(_ file: RemoteFile) {
        switch file.kind {
        case .directory:
            navigate(to: file.path, recordsHistory: true)
        case .file:
            openPreview(file)
        case .symbolicLink:
            if file.byteCount != nil { openPreview(file) }
        }
    }

    private func goBack() {
        guard let destination = history.last else { return }
        navigate(to: destination, recordsHistory: false)
    }

    private func goUp() {
        guard !model.currentFileDirectory.isEmpty else { return }
        let components = model.currentFileDirectory.split(separator: "/").dropLast()
        navigate(to: components.joined(separator: "/"), recordsHistory: true)
    }

    private func navigate(to path: String, recordsHistory: Bool) {
        guard path != model.currentFileDirectory else { return }
        let current = model.currentFileDirectory
        if recordsHistory {
            history.append(current)
        } else if history.last == path {
            history.removeLast()
        }
        Task { await model.navigateFiles(to: path) }
    }

    private func openPreview(_ file: RemoteFile) {
        openingFilePath = file.path
        Task {
            await model.openFile(file)
            if openingFilePath == file.path {
                openingFilePath = nil
            }
        }
    }

    private func closePreview() {
        openingFilePath = nil
        model.closeFilePreview()
    }

    private func fileImage(_ kind: RemoteFileKind) -> String {
        switch kind {
        case .directory: "folder"
        case .file: "doc.text"
        case .symbolicLink: "link"
        }
    }
}

private struct FullScreenTerminalToolbar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button {
            Task { await model.openTerminal() }
        } label: {
            Image(systemName: "plus")
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .disabled(!model.canUseWorkspace || model.selectedProject == nil || model.isLoading)
        .accessibilityLabel("New Terminal")
        .accessibilityIdentifier("terminal-new-button")
        .help("New Terminal")
    }
}

private struct TerminalView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .caption) private var terminalFontSize: CGFloat = 12
    @AppStorage("terminalUseOptionAsMeta") private var useOptionAsMeta = false
    var allowsExpansion = true
    var fullScreenRequest = 0
    @State private var lastGrid: TerminalGrid?
    @State private var resizeTask: Task<Void, Never>?
    @State private var terminalPendingClose: TerminalSession?
    @State private var terminalInputFocused = false
    @State private var terminalFocusRequest = 0
    @State private var isPoppedOut = false

    var body: some View {
        Group {
            if model.selectedProfile?.capabilities.supportsTerminal != true {
                ContentUnavailableView(
                    "Terminal Unavailable",
                    systemImage: "terminal",
                    description: Text("Not supported by this host.")
                )
            } else if model.terminalSessions.isEmpty {
                ContentUnavailableView {
                    Label("No Terminal", systemImage: "terminal")
                } description: {
                    Text("Open a shell in \(model.selectedProject?.name ?? String(localized: "this project")).")
                } actions: {
                    Button("Open Terminal") {
                        Task { await model.openTerminal() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canUseWorkspace || model.selectedProject == nil || model.isLoading)
                    .accessibilityIdentifier("terminal-open")
                }
            } else {
                terminalWorkspace
            }
        }
        .confirmationDialog(
            "Close \(terminalPendingClose?.title ?? String(localized: "terminal"))?",
            isPresented: Binding(
                get: { terminalPendingClose != nil },
                set: { if !$0 { terminalPendingClose = nil } }
            ),
            titleVisibility: .visible,
            presenting: terminalPendingClose
        ) { terminal in
            Button("Close Terminal", role: .destructive) {
                terminalPendingClose = nil
                Task { await model.closeTerminal(terminal) }
            }
            Button("Cancel", role: .cancel) { terminalPendingClose = nil }
        } message: { _ in
            Text("This stops the process and clears its output.")
        }
        .onChange(of: model.selectedTerminalID) { _, _ in
            terminalInputFocused = false
            lastGrid = nil
        }
        .onChange(of: model.terminalSessions.map(\.id)) { _, ids in
            if let selected = model.selectedTerminalID, ids.contains(selected) { return }
            model.selectedTerminalID = ids.first
        }
        .onChange(of: canSendInput) { _, canSendInput in
            if !canSendInput {
                terminalInputFocused = false
            }
        }
        .onChange(of: fullScreenRequest) { _, _ in
            if allowsExpansion { isPoppedOut = true }
        }
        .onChange(of: isPoppedOut) { _, isPoppedOut in
            cancelPendingResize()
            lastGrid = nil
            if isPoppedOut {
                terminalInputFocused = false
            }
        }
        .onDisappear {
            terminalInputFocused = false
            cancelPendingResize()
            lastGrid = nil
        }
        .fullScreenCover(isPresented: $isPoppedOut) {
            FullScreenSurfaceLayout(
                title: String(localized: "Terminal"),
                exitAccessibilityIdentifier: "terminal-popout-close",
                toolbarContent: {
                    FullScreenTerminalToolbar()
                        .environmentObject(model)
                }
            ) {
                TerminalView(allowsExpansion: false)
                    .environmentObject(model)
            }
        }
    }

    private var terminalWorkspace: some View {
        VStack(spacing: 0) {
            if allowsExpansion {
                terminalMenu
            } else {
                terminalTabBar
            }

            Divider()

            RemoteTerminalSurface(
                terminalID: model.selectedTerminal?.id,
                rawOutput: terminalRawOutput,
                feedsOutput: !isPoppedOut,
                isEnabled: canSendInput,
                fontSize: terminalFontSize,
                optionAsMetaKey: $useOptionAsMeta,
                isFocused: $terminalInputFocused,
                grid: $lastGrid,
                focusRequest: terminalFocusRequest,
                reportsResize: !isPoppedOut,
                accessibilityIdentifier: allowsExpansion
                    ? "terminal-surface"
                    : "terminal-popout-surface",
                accessibilityValue: terminalSurfaceAccessibilityValue,
                onInput: model.enqueueTerminalInput,
                onResize: scheduleResize,
                onOpenURL: { openURL($0) }
            )
            .id("\(model.selectedTerminalID ?? "none")-\(allowsExpansion)")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemBackground))
            .overlay {
                Rectangle()
                    .stroke(
                        terminalInputFocused ? Color.accentColor.opacity(0.45) : Color.clear,
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .accessibilityAction(named: "Terminal input") {
                focusTerminalInput()
            }
        }
    }

    private var terminalMenu: some View {
        Menu {
            Picker("Terminal", selection: $model.selectedTerminalID) {
                ForEach(model.terminalSessions) { terminal in
                    Label(
                        terminal.isRunning
                            ? terminal.title
                            : String(localized: "\(terminal.title) — Ended"),
                        systemImage: terminal.isRunning ? "terminal" : "stop.circle"
                    )
                    .tag(Optional(terminal.id))
                }
            }
            terminalActions
        } label: {
            HStack(spacing: 10) {
                Image(systemName: model.selectedTerminal?.isRunning == false ? "stop.circle" : "terminal")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.selectedTerminal?.title ?? String(localized: "Choose Terminal"))
                        .lineLimit(1)
                    if let directory = model.selectedTerminal?.workingDirectory, !directory.isEmpty {
                        Text(directory)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .accessibilityLabel("Terminal")
        .accessibilityValue(selectedTerminalAccessibilityValue)
        .accessibilityHint("Choose, open, or close a terminal")
        .accessibilityIdentifier("terminal-menu")
    }

    private var terminalTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.terminalSessions) { terminal in
                    let isSelected = terminal.id == model.selectedTerminalID
                    HStack(spacing: 0) {
                        Button {
                            model.selectedTerminalID = terminal.id
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: terminal.isRunning ? "terminal" : "stop.circle")
                                Text(terminal.title)
                                    .lineLimit(1)
                            }
                            .padding(.leading, 12)
                            .padding(.trailing, 7)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(
                            isSelected
                                ? String(localized: "Selected")
                                : terminal.isRunning ? String(localized: "Running") : String(localized: "Ended")
                        )
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier("terminal-tab-\(terminal.id)")

                        Button(role: .destructive) {
                            Task { await model.closeTerminal(terminal) }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Close \(terminal.title)")
                        .accessibilityIdentifier("terminal-tab-close-\(terminal.id)")
                        .help("Close Terminal")
                    }
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .background(
                        isSelected ? Color.accentColor.opacity(0.14) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("terminal-tab-bar")
    }

    @ViewBuilder
    private var terminalActions: some View {
        Toggle(isOn: $useOptionAsMeta) {
            Label("Use Option as Meta", systemImage: "option")
        }
        Divider()
        Button("New Terminal", systemImage: "plus") {
            Task { await model.openTerminal() }
        }
        .disabled(!model.canUseWorkspace || model.selectedProject == nil || model.isLoading)
        if let terminal = model.selectedTerminal {
            Button("Close Terminal", systemImage: "xmark", role: .destructive) {
                terminalPendingClose = terminal
            }
        }
    }

    private var terminalOutput: String {
        guard let terminal = model.selectedTerminal else {
            return String(localized: "Choose a terminal.")
        }
        if let output = model.terminalBuffers[terminal.id], !output.isEmpty { return output }
        return terminal.isRunning
            ? String(localized: "Waiting for terminal output…")
            : String(localized: "Terminal ended.")
    }

    private var terminalRawOutput: TerminalEmulatorBuffer {
        guard let terminalID = model.selectedTerminal?.id else { return .empty }
        return model.terminalEmulatorBuffers[terminalID] ?? .empty
    }

    private var terminalAccessibilityValue: String {
        let summary = TerminalAccessibilitySummary(output: terminalOutput)
        return summary.isTruncated
            ? String(localized: "Recent output: \(summary.excerpt)")
            : summary.excerpt
    }

    private var selectedTerminalAccessibilityValue: String {
        guard let terminal = model.selectedTerminal else {
            return String(localized: "None selected")
        }
        let status = terminal.isRunning ? String(localized: "Running") : String(localized: "Ended")
        return "\(terminal.title), \(status)"
    }

    private var terminalSurfaceAccessibilityValue: String {
        var parts = [selectedTerminalAccessibilityValue]
        if let lastGrid {
            parts.append(String(localized: "\(lastGrid.columns) columns by \(lastGrid.rows) rows"))
        }
        if !terminalAccessibilityValue.isEmpty {
            parts.append(terminalAccessibilityValue)
        }
        return parts.joined(separator: ", ")
    }

    private var canSendInput: Bool {
        model.canUseWorkspace
            && model.selectedTerminal?.isRunning == true
            && !model.isDemoMode
    }

    private func focusTerminalInput() {
        guard canSendInput else { return }
        terminalInputFocused = true
        terminalFocusRequest &+= 1
    }

    private func scheduleResize(sessionID: String, rows: Int, columns: Int) {
        guard !isPoppedOut else { return }
        cancelPendingResize()
        resizeTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(120))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await model.resizeTerminal(
                sessionID: sessionID,
                rows: rows,
                columns: columns
            )
        }
    }

    private func cancelPendingResize() {
        resizeTask?.cancel()
        resizeTask = nil
    }
}
