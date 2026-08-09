import SwiftUI

enum SidebarDestination: Hashable {
    case task(profileID: UUID, id: String)
}

struct ProfileProjectSidebar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var model: AppModel
    @Binding var selection: SidebarDestination?
    @AppStorage("threadListV2Enabled") private var threadListV2Enabled = true
    @State private var environmentFilterID = ""
    @SceneStorage("sidebarProjectFilterID") private var projectFilterID = ""
    @State private var expandedProjectIDs: Set<String> = []
    @State private var settledVisibleCount = SidebarThreadListV2Layout.initialSettledCount
    @State private var sidebarNow = Date()

    private var sidebarSelection: Binding<SidebarDestination?> {
        Binding(
            get: {
                if let profileID = model.selectedProfileID,
                    let taskID = model.selectedTaskID
                {
                    return .task(profileID: profileID, id: taskID)
                }
                return nil
            },
            set: { destination in
                guard let destination else { return }
                selection = destination
                switch destination {
                case .task(let profileID, let id):
                    guard
                        let thread = model.scopedEnvironmentThreads().first(where: {
                            $0.profileID == profileID && $0.task.id == id
                        })
                    else { return }
                    Task {
                        await model.openThread(
                            profileID: profileID,
                            projectID: thread.project.id,
                            threadID: id
                        )
                    }
                }
            }
        )
    }

    var body: some View {
        Group {
            if threadListV2Enabled {
                threadListV2
            } else {
                projectThreadList
            }
        }
        .navigationTitle("Threads")
        .toolbar(removing: .sidebarToggle)
        .toolbar {
            ToolbarItem(placement: .topBarPinnedTrailing) {
                ControlGroup {
                    sidebarFilterMenu

                    Button {
                        model.activeSheet = .settings
                    } label: {
                        Label("App Settings", systemImage: "gearshape")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityLabel("Open settings")
                    .accessibilityIdentifier("sidebar-settings-button")
                    .help("App Settings")
                }
                .controlGroupStyle(.navigation)
            }
        }
        .onAppear {
            expandSelectedProjectIfNeeded()
        }
        .onChange(of: model.selectedProjectID) { _, _ in
            expandSelectedProjectIfNeeded()
        }
        .onChange(of: availableProjects.map(\.id)) { _, projectIDs in
            expandedProjectIDs.formIntersection(projectIDs)
            if !projectFilterID.isEmpty, !projectIDs.contains(projectFilterID) {
                projectFilterID = ""
            }
            expandSelectedProjectIfNeeded()
        }
        .onChange(of: model.selectedProfileID) { _, _ in
            settledVisibleCount = SidebarThreadListV2Layout.initialSettledCount
        }
        .onChange(of: model.profiles.map(\.id)) { _, profileIDs in
            if let selectedEnvironmentFilterID,
                !profileIDs.contains(selectedEnvironmentFilterID)
            {
                environmentFilterID = ""
            }
        }
        .onChange(of: environmentFilterID) { _, _ in
            projectFilterID = ""
            settledVisibleCount = SidebarThreadListV2Layout.initialSettledCount
        }
        .onChange(of: projectFilterID) { _, _ in
            settledVisibleCount = SidebarThreadListV2Layout.initialSettledCount
        }
        .task(id: model.projects.map(\.id)) {
            for project in model.projects {
                guard !Task.isCancelled else { return }
                await model.loadSidebarTasksIfNeeded(projectID: project.id)
            }
        }
        .task {
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    return
                }
                sidebarNow = .now
            }
        }
    }

    private var projectThreadList: some View {
        List(selection: sidebarSelection) {
            Section {
                if visibleProjects.isEmpty {
                    Label("No projects", systemImage: "folder.badge.questionmark")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(visibleProjects) { project in
                        SidebarProjectDisclosure(
                            project: project,
                            isExpanded: projectExpansionBinding(for: project.id),
                            selection: $selection
                        )
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .listSectionSpacing(.compact)
        .environment(\.defaultMinListRowHeight, 44)
        .searchable(text: $model.searchText, prompt: "Search")
    }

    private var threadListV2: some View {
        List {
            if v2Layout.items.isEmpty {
                Section {
                    if isLoadingVisibleProjects {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Loading threads…")
                        }
                        .foregroundStyle(.secondary)
                    } else {
                        let emptyState = SidebarThreadListV2EmptyState(
                            searchText: model.searchText,
                            snoozedCount: v2Layout.snoozedCount
                        )
                        ContentUnavailableView {
                            Label(emptyState.title, systemImage: emptyState.systemImage)
                        } description: {
                            if let detail = emptyState.detail {
                                Text(detail)
                            }
                        }
                        .accessibilityIdentifier("sidebar-v2-empty-state")
                    }
                }
            } else {
                ForEach(activeV2Items) { item in
                    v2TaskRow(item)
                }

                if !settledV2Items.isEmpty {
                    Section {
                        ForEach(settledV2Items) { item in
                            v2TaskRow(item)
                        }
                        if v2Layout.hiddenSettledCount > 0 {
                            Button {
                                settledVisibleCount += SidebarThreadListV2Layout.settledPageCount
                            } label: {
                                Text("Show more (\(v2Layout.hiddenSettledCount) settled hidden)")
                                    .font(.caption.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 36)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("sidebar-settled-show-more")
                        }
                    } header: {
                        HStack(spacing: 10) {
                            Text("Settled")
                            Rectangle()
                                .fill(Color(uiColor: .separator))
                                .frame(height: 0.5)
                        }
                        .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .listSectionSpacing(.compact)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .environment(\.defaultMinListRowHeight, 44)
        .searchable(text: $model.searchText, prompt: "Search")
    }

    private var selectedEnvironmentFilterID: UUID? {
        UUID(uuidString: environmentFilterID)
    }

    private var availableProjects: [ScopedEnvironmentProject] {
        model.scopedEnvironmentProjects(environmentID: selectedEnvironmentFilterID)
    }

    private var visibleProjects: [ScopedEnvironmentProject] {
        guard !projectFilterID.isEmpty else { return availableProjects }
        return availableProjects.filter { $0.id == projectFilterID }
    }

    private var filteredV2Threads: [ScopedEnvironmentThread] {
        let visibleProjectIDs = Set(visibleProjects.map(\.id))
        return model.scopedEnvironmentThreads(environmentID: selectedEnvironmentFilterID).filter { thread in
            guard
                visibleProjectIDs.contains(
                    ScopedEnvironmentProject.identifier(
                        profileID: thread.profileID,
                        projectID: thread.task.projectID
                    )
                ), !thread.task.isSubagent,
                thread.task.status != .archived
            else { return false }
            guard !model.searchText.isEmpty else { return true }
            return thread.task.title.localizedCaseInsensitiveContains(model.searchText)
                || thread.task.preview.localizedCaseInsensitiveContains(model.searchText)
        }
    }

    private var v2Layout: SidebarThreadListV2Layout {
        SidebarThreadListV2Layout(
            threads: filteredV2Threads,
            now: sidebarNow,
            settledLimit: settledVisibleCount
        )
    }

    private var activeV2Items: [SidebarThreadListV2Item] {
        v2Layout.items.filter { $0.variant == .active }
    }

    private var settledV2Items: [SidebarThreadListV2Item] {
        v2Layout.items.filter { $0.variant == .settled }
    }

    private var isLoadingVisibleProjects: Bool {
        visibleProjects.contains { project in
            model.environmentConnectionPhase(profileID: project.profileID) == .connecting
                && project.tasks.isEmpty
        }
    }

    private var sidebarFilterMenu: some View {
        Menu {
            Menu("Environment", systemImage: "server.rack") {
                Button {
                    environmentFilterID = ""
                } label: {
                    Label(
                        "All environments",
                        systemImage: selectedEnvironmentFilterID == nil
                            ? "checkmark"
                            : "server.rack"
                    )
                }
                .accessibilityIdentifier("sidebar-environment-all")

                ForEach(model.profiles) { profile in
                    Button {
                        environmentFilterID = profile.id.uuidString
                    } label: {
                        Label(
                            profile.name,
                            systemImage: profile.id == selectedEnvironmentFilterID
                                ? "checkmark"
                                : "server.rack"
                        )
                    }
                    .accessibilityIdentifier(
                        "sidebar-environment-\(profile.id.uuidString.lowercased())"
                    )
                }
            }

            if !availableProjects.isEmpty {
                Menu("Project", systemImage: "folder") {
                    Button {
                        projectFilterID = ""
                    } label: {
                        Label(
                            "All projects",
                            systemImage: projectFilterID.isEmpty ? "checkmark" : "folder"
                        )
                    }
                    ForEach(availableProjects) { project in
                        Button {
                            projectFilterID = project.id
                        } label: {
                            Label(
                                project.project.name,
                                systemImage: projectFilterID == project.id
                                    ? "checkmark"
                                    : "folder"
                            )
                        }
                        .accessibilityIdentifier("sidebar-project-\(project.id)")
                    }
                }
            }
        } label: {
            Label(
                "Thread list options",
                systemImage: projectFilterID.isEmpty && selectedEnvironmentFilterID == nil
                    ? "line.3.horizontal.decrease.circle"
                    : "line.3.horizontal.decrease.circle.fill"
            )
            .labelStyle(.iconOnly)
        }
        .accessibilityIdentifier("sidebar-filter-menu")
        .accessibilityLabel("Filter threads")
        .help("Filter threads")
    }

    private func selectTask(_ thread: ScopedEnvironmentThread) {
        selection = .task(profileID: thread.profileID, id: thread.task.id)
        guard
            thread.profileID != model.selectedProfileID
                || thread.task.id != model.selectedTaskID
        else { return }
        Task {
            await model.openThread(
                profileID: thread.profileID,
                projectID: thread.project.id,
                threadID: thread.task.id
            )
        }
    }

    @ViewBuilder
    private func v2TaskRow(_ item: SidebarThreadListV2Item) -> some View {
        if let profileID = item.profileID,
            let thread = filteredV2Threads.first(where: {
                $0.profileID == profileID
                    && $0.task.id == item.task.id
                    && $0.project.id == item.task.projectID
            })
        {
            v2TaskButton(item, thread: thread)
        }
    }

    private func v2TaskButton(
        _ item: SidebarThreadListV2Item,
        thread: ScopedEnvironmentThread
    ) -> some View {
        let task = thread.task
        let isSelected =
            thread.profileID == model.selectedProfileID
            && task.id == model.selectedTaskID
        let rowActions = SidebarThreadListV2RowActions(
            task: task,
            variant: item.variant,
            supportsSettlement: thread.capabilities.supportsThreadSettlement == true,
            now: sidebarNow
        )
        return Button {
            selectTask(thread)
        } label: {
            ThreadListV2TaskRow(
                task: task,
                projectName: thread.project.name,
                environmentName: model.profiles.count > 1 ? thread.environmentName : nil,
                providerDriver: model.providerDriver(
                    for: task,
                    using: thread.codingHarnesses
                ),
                providerName: model.providerDisplayName(
                    for: task,
                    using: thread.codingHarnesses
                ),
                variant: item.variant,
                isSelected: isSelected
            )
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
        .listRowBackground(Color.clear)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if let primaryAction = rowActions.primaryAction {
                switch primaryAction {
                case .settle:
                    Button {
                        Task { await model.setSettled(true, thread: thread) }
                    } label: {
                        Label("Settle", systemImage: "checkmark")
                    }
                    .tint(.green)
                case .unsettle:
                    Button {
                        Task { await model.setSettled(false, thread: thread) }
                    } label: {
                        Label("Un-settle", systemImage: "arrow.uturn.backward")
                    }
                    .tint(.blue)
                case .archive:
                    Button {
                        Task { await model.setArchived(true, thread: thread) }
                    } label: {
                        Label("Archive", systemImage: "archivebox")
                    }
                    .tint(.orange)
                }
            }
        }
        .contextMenu {
            if rowActions.primaryAction == .settle {
                Button {
                    Task { await model.setSettled(true, thread: thread) }
                } label: {
                    Label("Settle", systemImage: "checkmark")
                }
            }
            if rowActions.primaryAction == .unsettle {
                Button {
                    Task { await model.setSettled(false, thread: thread) }
                } label: {
                    Label("Un-settle", systemImage: "arrow.uturn.backward")
                }
            }
            if rowActions.canArchive {
                Button {
                    Task { await model.setArchived(true, thread: thread) }
                } label: {
                    Label("Archive", systemImage: "archivebox")
                }
            }
        }
        .accessibilityIdentifier(
            "task-\(thread.profileID.uuidString.lowercased())-\(task.id)"
        )
    }

    private func projectExpansionBinding(for projectID: String) -> Binding<Bool> {
        Binding(
            get: { expandedProjectIDs.contains(projectID) },
            set: { isExpanded in
                withAnimation(projectDisclosureAnimation) {
                    if isExpanded {
                        expandedProjectIDs.insert(projectID)
                    } else {
                        expandedProjectIDs.remove(projectID)
                    }
                }
                if isExpanded {
                    if let project = availableProjects.first(where: { $0.id == projectID }),
                        project.profileID == model.selectedProfileID
                    {
                        Task {
                            await model.loadSidebarTasksIfNeeded(projectID: project.project.id)
                        }
                    }
                }
            }
        )
    }

    private func expandSelectedProjectIfNeeded() {
        guard let profileID = model.selectedProfileID,
            let projectID = model.selectedProjectID
        else { return }
        let scopedProjectID = ScopedEnvironmentProject.identifier(
            profileID: profileID,
            projectID: projectID
        )
        if !expandedProjectIDs.contains(scopedProjectID) {
            withAnimation(projectDisclosureAnimation) {
                _ = expandedProjectIDs.insert(scopedProjectID)
            }
        }
        Task { await model.loadSidebarTasksIfNeeded(projectID: projectID) }
    }

    private var projectDisclosureAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.2)
    }
}

private struct SidebarProjectDisclosure: View {
    @EnvironmentObject private var model: AppModel
    let project: ScopedEnvironmentProject
    @Binding var isExpanded: Bool
    @Binding var selection: SidebarDestination?

    private var tasks: [CodexTask] {
        let visible = project.tasks.filter {
            !$0.isSubagent && $0.status != .archived
        }
        guard !model.searchText.isEmpty else { return visible }
        return visible.filter {
            $0.title.localizedCaseInsensitiveContains(model.searchText)
                || $0.preview.localizedCaseInsensitiveContains(model.searchText)
        }
    }

    private var isSelectedProject: Bool {
        project.profileID == model.selectedProfileID
            && project.project.id == model.selectedProjectID
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            projectContents
        } label: {
            HStack(spacing: 9) {
                Image(systemName: isSelectedProject ? "folder.fill" : "folder")
                    .foregroundStyle(isSelectedProject ? Color.accentColor : Color.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(project.project.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if model.profiles.count > 1 {
                        Text(project.environmentName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 4)
                if model.environmentConnectionPhase(profileID: project.profileID) == .connecting {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .highPriorityGesture(
                TapGesture().onEnded {
                    activateProject()
                }
            )
            .accessibilityLabel(project.project.name)
            .accessibilityValue(project.environmentName)
            .accessibilityHint(
                isExpanded
                    ? "Selects this project"
                    : "Selects this project and shows its tasks"
            )
            .accessibilityAddTraits(isSelectedProject ? .isSelected : [])
            .accessibilityIdentifier("project-\(project.id)")
        }
        .accessibilityAction(named: Text("Select Project")) {
            activateProject()
        }
    }

    private func activateProject() {
        if !isExpanded {
            isExpanded = true
        } else if !isSelectedProject {
            Task {
                await model.beginNewThread(
                    profileID: project.profileID,
                    projectID: project.project.id
                )
            }
        }
    }

    @ViewBuilder
    private var projectContents: some View {
        let phase = model.environmentConnectionPhase(profileID: project.profileID)
        if phase == .connecting && tasks.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                Text("Loading tasks…")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        } else if let message = phase.failureMessage, tasks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("Tasks Unavailable", systemImage: "exclamationmark.triangle")
                    .font(.callout.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                Button("Try Again") {
                    Task { await model.reconnectEnvironment(profileID: project.profileID) }
                }
                .buttonStyle(.borderless)
            }
        } else if tasks.isEmpty {
            Label(
                model.searchText.isEmpty
                    ? String(localized: "No tasks yet")
                    : String(localized: "No matching tasks"),
                systemImage: model.searchText.isEmpty ? "bubble.left.and.text.bubble.right" : "magnifyingglass"
            )
            .font(.callout)
            .foregroundStyle(.secondary)
        } else {
            ForEach(tasks) { task in
                taskRow(task)
            }
        }
    }

    private func taskRow(_ task: CodexTask) -> some View {
        let thread = ScopedEnvironmentThread(
            profileID: project.profileID,
            environmentName: project.environmentName,
            project: project.project,
            task: task,
            capabilities: project.capabilities
        )
        return TaskRow(
            task: task,
            providerDriver: model.providerDriver(
                for: task,
                using: project.codingHarnesses
            ),
            providerName: model.providerDisplayName(
                for: task,
                using: project.codingHarnesses
            ),
            isSelected: project.profileID == model.selectedProfileID
                && task.id == model.selectedTaskID
        )
        .tag(SidebarDestination.task(profileID: project.profileID, id: task.id))
        .contentShape(Rectangle())
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button {
                Task { await model.setArchived(true, thread: thread) }
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .tint(.orange)
        }
        .contextMenu {
            Button {
                Task { await model.setArchived(true, thread: thread) }
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
        }
        .accessibilityAction(named: Text("Archive")) {
            Task { await model.setArchived(true, thread: thread) }
        }
        .accessibilityIdentifier(
            "task-\(project.profileID.uuidString.lowercased())-\(task.id)"
        )
    }
}
