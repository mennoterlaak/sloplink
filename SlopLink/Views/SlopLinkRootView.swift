import SwiftUI
import UIKit

struct SlopLinkRootView: View {
    @EnvironmentObject private var model: AppModel
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var sidebarDestination: SidebarDestination?

    var body: some View {
        Group {
            rootContent
        }
        .onChange(of: model.selectedProfileID) { _, _ in
            sidebarDestination = nil
        }
        .sheet(item: $model.activeSheet) { sheet in
            switch sheet {
            case .pairing:
                PairingView(
                    prefillsSelectedHost: true,
                    targetProfileID: model.pairingTargetProfileID
                )
            case .addHost: AddHostView(showsCancel: true)
            case .settings: SettingsView()
            }
        }
        .alert(item: $model.alert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message), dismissButton: .default(Text("OK")))
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let message = model.transientMessage {
                Text(message)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(.regularMaterial)
                    .overlay(alignment: .bottom) {
                        Divider()
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(message)
                    .accessibilityIdentifier("transient-feedback-banner")
                    .allowsHitTesting(false)
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(3))
                        if model.transientMessage == message { model.transientMessage = nil }
                    }
            }
        }
        .onChange(of: model.transientMessage) { _, message in
            guard let message else { return }
            UIAccessibility.post(notification: .announcement, argument: message)
        }
        .onChange(of: model.connectionPhase) { oldPhase, phase in
            guard !phase.isOnline, oldPhase.isOnline else { return }
            UIAccessibility.post(
                notification: .announcement,
                argument: String(localized: "Host disconnected. Reconnect to fetch the latest data.")
            )
        }
        .focusedSceneValue(\.slopLinkShowSettings) {
            model.activeSheet = .settings
        }
    }

    @ViewBuilder
    private var rootContent: some View {
        switch model.rootDestination {
        case .loading:
            NavigationStack {
                ProgressView("Loading hosts…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationTitle("Hosts")
            }
        case .hosts:
            HostsDestinationView()
        case .workspace:
            workspace
        }
    }

    private var workspace: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            ProfileProjectSidebar(selection: $sidebarDestination)
                .navigationSplitViewColumnWidth(min: 240, ideal: 288, max: 400)
                .splitPaneResizeAffordance(edge: .trailing)
        } detail: {
            ThreadWorkspaceView(columnVisibility: $columnVisibility)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar(removing: .sidebarToggle)
    }
}

private struct HostsDestinationView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var model: AppModel
    @State private var profilePendingRemoval: HostProfile?

    private var selection: Binding<UUID?> {
        Binding(
            get: { model.selectedProfileID },
            set: { profileID in
                guard let profileID, profileID != model.selectedProfileID else { return }
                Task { await model.openProfile(profileID) }
            }
        )
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                NavigationStack {
                    hostDetail
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            hostListFooter
                        }
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                hostPicker
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                addHostButton
                            }
                        }
                }
            } else {
                NavigationSplitView {
                    hostList
                        .splitPaneResizeAffordance(edge: .trailing)
                } detail: {
                    hostDetail
                }
                .navigationSplitViewStyle(.balanced)
            }
        }
        .hostRemovalConfirmation(profile: $profilePendingRemoval)
        .accessibilityIdentifier("hosts-screen")
    }

    private var hostList: some View {
        VStack(spacing: 0) {
            List(selection: selection) {
                Section {
                    ForEach(model.profiles) { profile in
                        HostRow(
                            profile: profile,
                            isSelected: profile.id == model.selectedProfileID,
                            status: status(for: profile)
                        )
                        .tag(profile.id)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !profile.isDemo {
                                Button("Remove Host", systemImage: "trash", role: .destructive) {
                                    profilePendingRemoval = profile
                                }
                            }
                        }
                        .contextMenu {
                            if !profile.isDemo {
                                Button("Remove Host", systemImage: "trash", role: .destructive) {
                                    profilePendingRemoval = profile
                                }
                            }
                        }
                        .onTapGesture {
                            guard profile.id == model.selectedProfileID else { return }
                            Task { await model.openProfile(profile.id) }
                        }
                        .accessibilityHint("Opens this host’s workspace")
                        .accessibilityAction {
                            Task { await model.openProfile(profile.id) }
                        }
                        .accessibilityIdentifier("host-\(profile.id.uuidString.lowercased())")
                    }
                } header: {
                    Text("Saved Hosts")
                } footer: {
                    Text("Select a host to open its workspace.")
                }
            }
            .listStyle(.sidebar)
            .environment(\.defaultMinListRowHeight, 44)

            hostListFooter
        }
        .navigationTitle("Hosts")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                addHostButton
            }
        }
    }

    private var hostListFooter: some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                model.activeSheet = .settings
            } label: {
                Label("App Settings", systemImage: "gearshape")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("App Settings")
            .accessibilityIdentifier("hosts-app-settings-button")
        }
        .background(.bar)
    }

    @ViewBuilder
    private var hostDetail: some View {
        if let profile = model.selectedProfile {
            HostRecoveryView(
                profile: profile,
                profilePendingRemoval: $profilePendingRemoval
            )
        } else {
            ContentUnavailableView {
                Label("No Hosts Connected", systemImage: "server.rack")
            } description: {
                Text("Add a T3 Code host you control to open its workspace.")
            } actions: {
                Button {
                    model.activeSheet = .addHost
                } label: {
                    Label("Add Host", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("hosts-empty-add-button")
            }
        }
    }

    @ViewBuilder
    private var hostPicker: some View {
        if model.profiles.count > 1 {
            Menu {
                ForEach(model.profiles) { profile in
                    Button {
                        Task { await model.openProfile(profile.id) }
                    } label: {
                        Label(profile.name, systemImage: "server.rack")
                    }
                }
            } label: {
                Label("Hosts", systemImage: "server.rack")
            }
            .accessibilityValue(model.selectedProfile?.name ?? String(localized: "Choose a Host"))
            .accessibilityIdentifier("hosts-picker")
        } else {
            Label(model.selectedProfile?.name ?? String(localized: "Hosts"), systemImage: "server.rack")
                .lineLimit(1)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("hosts-summary")
        }
    }

    private var addHostButton: some View {
        Button {
            model.activeSheet = .addHost
        } label: {
            Label("Add Host", systemImage: "plus")
        }
        .accessibilityIdentifier("hosts-add-button")
    }

    private func status(for profile: HostProfile) -> String {
        guard profile.id == model.selectedProfileID else { return String(localized: "T3 Code") }
        if model.isPreparingWorkspace { return String(localized: "Preparing") }
        return switch model.connectionPhase {
        case .disconnected, .offline: String(localized: "Offline")
        case .connecting: String(localized: "Connecting")
        case .connected: String(localized: "Connected")
        case .reconnecting(let attempt): String(localized: "Retry \(attempt)")
        case .backoff(let attempt, _): String(localized: "Retry \(attempt)")
        case .blocked, .failed: String(localized: "Unavailable")
        }
    }

}

enum SplitPaneResizeEdge {
    case leading
    case trailing

    fileprivate var alignment: Alignment {
        switch self {
        case .leading: .leading
        case .trailing: .trailing
        }
    }

    func pointerRegion(in bounds: CGRect, hotZone: CGFloat) -> CGRect {
        let width = min(max(0, hotZone), max(0, bounds.width))
        let originX =
            switch self {
            case .leading: bounds.minX
            case .trailing: bounds.maxX - width
            }
        return CGRect(
            x: originX,
            y: bounds.minY,
            width: width,
            height: max(0, bounds.height)
        )
    }
}

private struct SplitPaneResizeAffordanceModifier: ViewModifier {
    let edge: SplitPaneResizeEdge

    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .background {
                SplitPanePointerInteractionBridge(edge: edge) { hovering in
                    setVisible(hovering)
                }
            }
            .overlay(alignment: edge.alignment) {
                SplitPaneResizeIndicator(isVisible: isVisible)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    private func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        withAnimation(.easeOut(duration: 0.12)) {
            isVisible = visible
        }
    }
}

private struct SplitPanePointerInteractionBridge: UIViewRepresentable {
    let edge: SplitPaneResizeEdge
    let onHoverChanged: @MainActor (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(edge: edge, onHoverChanged: onHoverChanged)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        context.coordinator.bridgeView = view
        context.coordinator.scheduleAttachment()
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.edge = edge
        context.coordinator.onHoverChanged = onHoverChanged
        context.coordinator.scheduleAttachment()
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, UIPointerInteractionDelegate {
        var edge: SplitPaneResizeEdge
        var onHoverChanged: @MainActor (Bool) -> Void
        weak var bridgeView: UIView?
        weak var attachedView: UIView?
        private var pointerInteraction: UIPointerInteraction?

        init(
            edge: SplitPaneResizeEdge,
            onHoverChanged: @escaping @MainActor (Bool) -> Void
        ) {
            self.edge = edge
            self.onHoverChanged = onHoverChanged
        }

        func scheduleAttachment() {
            DispatchQueue.main.async { [weak self] in
                self?.attachIfNeeded()
            }
        }

        func detach() {
            if let attachedView, let pointerInteraction {
                attachedView.removeInteraction(pointerInteraction)
            }
            pointerInteraction = nil
            attachedView = nil
            onHoverChanged(false)
        }

        private func attachIfNeeded() {
            guard let targetView = bridgeView?.superview,
                targetView !== attachedView
            else { return }
            detach()
            let interaction = UIPointerInteraction(delegate: self)
            targetView.addInteraction(interaction)
            attachedView = targetView
            pointerInteraction = interaction
        }

        func pointerInteraction(
            _ interaction: UIPointerInteraction,
            regionFor request: UIPointerRegionRequest,
            defaultRegion: UIPointerRegion
        ) -> UIPointerRegion? {
            guard let view = interaction.view else { return nil }
            let region = edge.pointerRegion(in: view.bounds, hotZone: 16)
            guard region.contains(request.location) else { return nil }
            return UIPointerRegion(rect: region, identifier: "split-pane-resize")
        }

        func pointerInteraction(
            _ interaction: UIPointerInteraction,
            styleFor region: UIPointerRegion
        ) -> UIPointerStyle? {
            let style = UIPointerStyle(
                shape: .horizontalBeam(length: 24),
                constrainedAxes: .horizontal
            )
            style.accessories = [.arrow(.left), .arrow(.right)]
            return style
        }

        func pointerInteraction(
            _ interaction: UIPointerInteraction,
            willEnter region: UIPointerRegion,
            animator: any UIPointerInteractionAnimating
        ) {
            onHoverChanged(true)
        }

        func pointerInteraction(
            _ interaction: UIPointerInteraction,
            willExit region: UIPointerRegion,
            animator: any UIPointerInteractionAnimating
        ) {
            onHoverChanged(false)
        }
    }
}

private struct SplitPaneResizeIndicator: View {
    let isVisible: Bool

    var body: some View {
        Rectangle()
            .fill(Color(uiColor: .separator))
            .frame(width: 2)
            .frame(maxHeight: .infinity)
            .opacity(isVisible ? 1 : 0)
            .frame(width: 16)
            .frame(maxHeight: .infinity)
            .animation(.easeOut(duration: 0.12), value: isVisible)
    }
}

private struct HostRow: View {
    let profile: HostProfile
    let isSelected: Bool
    let status: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(profile.name)
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(profile.name)
        .accessibilityValue(status)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct HostDetailRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: LocalizedStringKey
    let value: String
    let accessibilityIdentifier: String

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                    Text(value)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LabeledContent {
                    Text(value)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                        .textSelection(.enabled)
                } label: {
                    Text(title)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

private struct HostRecoveryView: View {
    @EnvironmentObject private var model: AppModel
    let profile: HostProfile
    @Binding var profilePendingRemoval: HostProfile?

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image(systemName: statusSymbol)
                    .font(.title.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .accessibilityHidden(true)

                VStack(spacing: 8) {
                    Text(title)
                        .font(.title.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("host-status-title")
                    Text(message)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("host-status-message")
                }

                actionArea

                if !profile.isDemo, !model.connectionPhase.isOnline {
                    offlineHostActions
                }

                GroupBox("Host Details") {
                    VStack(spacing: 12) {
                        HostDetailRow(
                            title: "Address",
                            value: profile.displayEndpoint,
                            accessibilityIdentifier: "host-address"
                        )
                        Divider()
                        HostDetailRow(
                            title: "Last connected",
                            value: lastConnectedText,
                            accessibilityIdentifier: "host-last-connected"
                        )
                    }
                    .frame(maxWidth: .infinity)
                }

            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 28)
            .padding(.vertical, 44)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(profile.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !profile.isDemo {
                if model.connectionPhase.isOnline {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Pair Again", systemImage: "key") {
                                model.activeSheet = .pairing
                            }
                            Button("Disconnect", systemImage: "bolt.slash") {
                                Task { await model.disconnect() }
                            }
                            Button("Remove Host", systemImage: "trash", role: .destructive) {
                                profilePendingRemoval = profile
                            }
                            .accessibilityIdentifier("hosts-remove-button")
                        } label: {
                            Label("Host Actions", systemImage: "ellipsis.circle")
                        }
                        .help("Host Actions")
                        .accessibilityValue(profile.name)
                        .accessibilityIdentifier("hosts-actions-menu")
                    }
                }
            }
        }
    }

    private var offlineHostActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                offlinePairAgainButton
                removeHostButton
            }
            VStack(spacing: 12) {
                offlinePairAgainButton
                    .frame(maxWidth: .infinity)
                removeHostButton
                    .frame(maxWidth: .infinity)
            }
        }
        .controlSize(.large)
    }

    @ViewBuilder
    private var offlinePairAgainButton: some View {
        if !needsPairing {
            Button("Pair Again", systemImage: "key") {
                model.activeSheet = .pairing
            }
            .buttonStyle(.bordered)
            .help("Pair Again")
            .accessibilityIdentifier("hosts-pair-again-button")
        }
    }

    private var removeHostButton: some View {
        Button("Remove Host", systemImage: "trash", role: .destructive) {
            profilePendingRemoval = profile
        }
        .buttonStyle(.bordered)
        .help("Remove Host")
        .accessibilityIdentifier("hosts-remove-button")
    }

    @ViewBuilder
    private var actionArea: some View {
        switch model.connectionPhase {
        case .connecting, .reconnecting:
            VStack(spacing: 14) {
                ProgressView(progressLabel)
                    .controlSize(.large)
                Button("Disconnect") {
                    Task { await model.disconnect() }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("hosts-disconnect-button")
            }
        case .backoff:
            VStack(spacing: 14) {
                ProgressView(progressLabel)
                    .controlSize(.large)
                HStack {
                    Button("Retry Now") {
                        Task { await model.reconnect() }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("hosts-retry-now-button")
                    Button("Disconnect") {
                        Task { await model.disconnect() }
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("hosts-disconnect-button")
                }
                .controlSize(.large)
            }
        case .connected:
            if model.isPreparingWorkspace {
                VStack(spacing: 14) {
                    ProgressView(progressLabel)
                        .controlSize(.large)
                    Button("Disconnect") {
                        Task { await model.disconnect() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityIdentifier("hosts-disconnect-button")
                }
            } else {
                Button("Open Workspace") {
                    Task { await model.openProfile(profile.id) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("hosts-open-workspace-button")
            }
        case .disconnected, .offline, .blocked, .failed:
            reconnectActions
        }
    }

    private var reconnectActions: some View {
        Group {
            if needsPairing {
                Button("Pair Again") {
                    model.activeSheet = .pairing
                }
                .accessibilityIdentifier("hosts-pair-again-button")
            } else {
                Button(primaryConnectionLabel) {
                    Task { await model.openProfile(profile.id) }
                }
                .accessibilityIdentifier(
                    profile.lastConnectedAt == nil ? "hosts-connect-button" : "hosts-reconnect-button"
                )
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }

    private var title: String {
        if model.isPreparingWorkspace { return String(localized: "Preparing \(profile.name)") }
        return switch model.connectionPhase {
        case .disconnected, .offline:
            profile.lastConnectedAt == nil
                ? profile.name
                : String(localized: "Reconnect to \(profile.name)")
        case .connecting: String(localized: "Connecting to \(profile.name)")
        case .connected: profile.name
        case .reconnecting, .backoff: String(localized: "Reconnecting to \(profile.name)")
        case .blocked, .failed: String(localized: "Host Unavailable")
        }
    }

    private var message: String {
        if model.isPreparingWorkspace {
            return String(
                localized:
                    "The secure connection is ready. SlopLink is loading this host’s projects and tasks before opening the workspace."
            )
        }
        return switch model.connectionPhase {
        case .disconnected, .offline:
            String(localized: "Connect to this host before opening its projects, tasks, and tools.")
        case .connecting:
            String(localized: "Establishing a secure connection. The workspace will open when this host is ready.")
        case .connected:
            String(localized: "This host is connected and ready.")
        case .reconnecting(let attempt):
            String(localized: "The connection was interrupted. Reconnect attempt \(attempt) is in progress.")
        case .backoff(let attempt, let retryAt):
            String(
                localized:
                    "Reconnect attempt \(attempt) is waiting until \(retryAt.formatted(date: .omitted, time: .standard))."
            )
        case .blocked(let message, _):
            message
        case .failed(let message, _):
            message
        }
    }

    private var progressLabel: String {
        if model.isPreparingWorkspace { return String(localized: "Loading workspace…") }
        return switch model.connectionPhase {
        case .reconnecting, .backoff: String(localized: "Reconnecting…")
        case .connected: String(localized: "Loading workspace…")
        default: String(localized: "Connecting…")
        }
    }

    private var needsPairing: Bool {
        model.connectionPhase.recoveryAction == .pair
    }

    private var primaryConnectionLabel: String {
        profile.lastConnectedAt == nil
            ? String(localized: "Connect")
            : String(localized: "Reconnect")
    }

    private var statusSymbol: String {
        switch model.connectionPhase {
        case .blocked, .failed: "exclamationmark.triangle.fill"
        case .connected where !model.isPreparingWorkspace: "checkmark.circle.fill"
        case .connecting, .reconnecting, .backoff, .connected: "arrow.trianglehead.2.clockwise.rotate.90.circle.fill"
        case .disconnected, .offline: "server.rack"
        }
    }

    private var statusColor: Color {
        switch model.connectionPhase {
        case .blocked, .failed: .red
        case .connected where !model.isPreparingWorkspace: .green
        case .connecting, .reconnecting, .backoff, .connected: .orange
        case .disconnected, .offline: .secondary
        }
    }

    private var lastConnectedText: String {
        profile.lastConnectedAt?.formatted(date: .abbreviated, time: .shortened)
            ?? String(localized: "Never")
    }
}

private struct HostRemovalConfirmationModifier: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @Binding var profile: HostProfile?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Remove Environment?",
            isPresented: Binding(
                get: { profile != nil },
                set: { if !$0 { profile = nil } }
            ),
            titleVisibility: .visible,
            presenting: profile
        ) { pendingProfile in
            Button("Remove From This iPad", role: .destructive) {
                profile = nil
                Task { await model.removeProfile(pendingProfile, revokeRemote: false) }
            }
            Button("Cancel", role: .cancel) {
                profile = nil
            }
        } message: { _ in
            Text(
                "This deletes the saved T3 connection and token from this iPad. "
                    + "To invalidate the server session immediately, revoke this client in T3 Code."
            )
        }
    }
}

extension View {
    func splitPaneResizeAffordance(edge: SplitPaneResizeEdge) -> some View {
        modifier(SplitPaneResizeAffordanceModifier(edge: edge))
    }

    func hostRemovalConfirmation(profile: Binding<HostProfile?>) -> some View {
        modifier(HostRemovalConfirmationModifier(profile: profile))
    }
}
