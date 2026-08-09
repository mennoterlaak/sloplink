import SwiftUI

struct EnvironmentsSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var profilePendingRemoval: HostProfile?

    var body: some View {
        List {
            if model.profiles.isEmpty {
                ContentUnavailableView(
                    "No Environments",
                    systemImage: "server.rack",
                    description: Text("Add a T3 Code environment to load its projects and threads.")
                )
            } else {
                Section {
                    ForEach(model.profiles) { profile in
                        NavigationLink {
                            EnvironmentSettingsDetailView(profileID: profile.id)
                        } label: {
                            EnvironmentSettingsRow(profile: profile)
                        }
                        .accessibilityIdentifier(
                            "settings-environment-\(profile.id.uuidString.lowercased())"
                        )
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !profile.isDemo {
                                Button("Remove", systemImage: "trash", role: .destructive) {
                                    profilePendingRemoval = profile
                                }
                            }
                        }
                    }
                } footer: {
                    Text(
                        "Saved environments stay connected independently. The thread-list dropdown only filters what is shown."
                    )
                }
            }
        }
        .navigationTitle("Environments")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    model.activeSheet = .addHost
                } label: {
                    Label("Add Environment", systemImage: "plus")
                }
                .accessibilityIdentifier("settings-environment-add")
            }
        }
        .hostRemovalConfirmation(profile: $profilePendingRemoval)
    }
}

private struct EnvironmentSettingsRow: View {
    @EnvironmentObject private var model: AppModel
    let profile: HostProfile

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                Image(systemName: "server.rack")
                    .foregroundStyle(.secondary)
            }
            .frame(width: 38, height: 38)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(profile.name)
                    .font(.body.weight(.medium))
                Text(profile.displayEndpoint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(profile.name)
        .accessibilityValue("\(profile.displayEndpoint), \(statusLabel)")
    }

    private var phase: T3ConnectionPhase {
        model.environmentConnectionPhase(profileID: profile.id)
    }

    private var statusLabel: String {
        if profile.isDemo { return String(localized: "Demo") }
        return switch phase {
        case .disconnected, .offline: String(localized: "Offline")
        case .connecting: String(localized: "Connecting")
        case .connected: String(localized: "Connected")
        case .reconnecting(let attempt): String(localized: "Retry \(attempt)")
        case .backoff(let attempt, _): String(localized: "Retry \(attempt)")
        case .blocked, .failed: String(localized: "Unavailable")
        }
    }

    private var statusColor: Color {
        if profile.isDemo { return .blue }
        return switch phase {
        case .connected: .green
        case .connecting, .reconnecting, .backoff: .orange
        case .blocked, .failed: .red
        case .disconnected, .offline: .secondary
        }
    }
}

private struct EnvironmentSettingsDetailView: View {
    @EnvironmentObject private var model: AppModel
    let profileID: UUID

    @State private var name = ""
    @State private var address = ""
    @State private var isSaving = false
    @State private var profilePendingRemoval: HostProfile?

    private var profile: HostProfile? {
        model.profiles.first { $0.id == profileID }
    }

    var body: some View {
        Form {
            if let profile {
                Section("Environment") {
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("settings-environment-name")
                    TextField("HTTPS address", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .fontDesign(.monospaced)
                        .accessibilityIdentifier("settings-environment-address")
                    LabeledContent(
                        "Status",
                        value: EnvironmentSettingsDetailView.statusLabel(
                            model.environmentConnectionPhase(profileID: profile.id),
                            isDemo: profile.isDemo
                        )
                    )
                }

                if !profile.isDemo {
                    CodingAgentsConfigurationSection(profileID: profile.id)

                    Section {
                        Button {
                            Task { await model.reconnectEnvironment(profileID: profile.id) }
                        } label: {
                            Label("Reconnect", systemImage: "arrow.clockwise")
                        }
                        .accessibilityIdentifier(
                            "settings-environment-reconnect-\(profile.id.uuidString.lowercased())"
                        )

                        Button {
                            model.pairingTargetProfileID = profile.id
                            model.activeSheet = .pairing
                        } label: {
                            Label("Pair Again", systemImage: "key")
                        }
                    } header: {
                        Text("Connection")
                    } footer: {
                        Text(
                            "Reconnect is explicit. Changing the thread-list filter never reconnects this environment.")
                    }

                    Section {
                        Button("Remove Environment", systemImage: "trash", role: .destructive) {
                            profilePendingRemoval = profile
                        }
                    }
                }
            } else {
                ContentUnavailableView("Environment Removed", systemImage: "server.rack")
            }
        }
        .navigationTitle(profile?.name ?? String(localized: "Environment"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button("Save") { save() }
                        .disabled(!canSave || profile?.isDemo == true)
                        .accessibilityIdentifier("settings-environment-save")
                }
            }
        }
        .onAppear {
            guard let profile else { return }
            name = profile.name
            address = profile.baseURL.absoluteString
        }
        .hostRemovalConfirmation(profile: $profilePendingRemoval)
    }

    private var normalizedURL: URL? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.isValidSecureCodexHost else { return nil }
        return url
    }

    private var canSave: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmedName.isEmpty && trimmedName.count <= 160 && normalizedURL != nil
    }

    private func save() {
        guard let normalizedURL, canSave else { return }
        isSaving = true
        Task {
            _ = await model.updateEnvironment(
                profileID: profileID,
                name: name,
                baseURL: normalizedURL
            )
            isSaving = false
        }
    }

    private static func statusLabel(
        _ phase: T3ConnectionPhase,
        isDemo: Bool
    ) -> String {
        if isDemo { return String(localized: "Demo") }
        return switch phase {
        case .disconnected, .offline: String(localized: "Offline")
        case .connecting: String(localized: "Connecting")
        case .connected: String(localized: "Connected")
        case .reconnecting(let attempt): String(localized: "Retry \(attempt)")
        case .backoff(let attempt, _): String(localized: "Retry \(attempt)")
        case .blocked, .failed: String(localized: "Unavailable")
        }
    }
}
