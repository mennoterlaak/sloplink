import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("marketingEffectsEnabled") private var marketingEffectsEnabled = true
    @AppStorage("composerReturnBehavior") private var composerReturnBehavior: ComposerReturnBehavior = .newline
    @AppStorage("threadListV2Enabled") private var threadListV2Enabled = true

    var body: some View {
        NavigationStack {
            Form {
                Section("Configuration") {
                    NavigationLink {
                        EnvironmentsSettingsView()
                    } label: {
                        HStack {
                            Label("Environments", systemImage: "server.rack")
                            Spacer()
                            Text("\(model.profiles.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("settings-environments")

                }
                Section("Composer") {
                    Picker("Return Key", selection: $composerReturnBehavior) {
                        ForEach(ComposerReturnBehavior.allCases) { behavior in
                            Text(verbatim: behavior.title).tag(behavior)
                        }
                    }
                    .accessibilityIdentifier("settings-composer-return-behavior")

                    Toggle("Marketing Effects", isOn: $marketingEffectsEnabled)
                        .accessibilityHint(
                            "Shows Codex model colors and the enhanced intelligence slider"
                        )
                        .accessibilityIdentifier("settings-marketing-effects")
                }
                Section("Beta") {
                    Toggle("Thread List v2", isOn: $threadListV2Enabled)
                        .accessibilityHint(
                            "Shows active work as stable cards and settled threads as compact rows"
                        )
                        .accessibilityIdentifier("settings-thread-list-v2")

                    Text(
                        "One flat thread list in creation order. Active work stays prominent and settled threads collapse into a compact history."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                Section("About") {
                    LabeledContent("App", value: "SlopLink")
                    LabeledContent("Platform", value: "iPadOS 27")
                    Text("T3 Code sessions only. This app does not store an OpenAI API key or clone repositories.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("App Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }
}

struct CodingAgentsConfigurationSection: View {
    @EnvironmentObject private var model: AppModel
    let profileID: UUID

    @State private var harnesses: [CodingHarness] = []
    @State private var loadState: SurfaceLoadState = .idle

    var body: some View {
        Section {
            if loadState.isLoading, harnesses.isEmpty {
                HStack {
                    Spacer()
                    ProgressView("Loading agents…")
                    Spacer()
                }
                .frame(minHeight: 44)
            } else if let message = loadState.errorMessage,
                harnesses.isEmpty
            {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Agents Unavailable", systemImage: "exclamationmark.triangle")
                        .font(.body.weight(.medium))
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button {
                    Task { await refresh() }
                } label: {
                    Label("Try Again", systemImage: "arrow.clockwise")
                }
                .disabled(loadState.isLoading)
            } else if harnesses.isEmpty {
                Label("No coding agents configured", systemImage: "cpu")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(harnesses) { harness in
                    NavigationLink {
                        CodingAgentDetailView(
                            profileID: profileID,
                            harness: harness,
                            onUpdated: { harnesses = $0 }
                        )
                    } label: {
                        CodingAgentSettingsRow(harness: harness)
                    }
                    .accessibilityIdentifier("coding-agent-\(harness.instanceID)")
                }
            }
        } header: {
            HStack {
                Text("Configuration")
                    .accessibilityIdentifier(
                        "settings-environment-configuration-\(profileID.uuidString.lowercased())"
                    )
                Spacer()
                Button {
                    Task { await refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .accessibilityLabel("Refresh Agent Status")
                }
                .buttonStyle(.plain)
                .disabled(loadState.isLoading)
                .accessibilityIdentifier("coding-agents-refresh")
            }
        } footer: {
            Text(
                "Agent settings are stored by this T3 environment. Existing threads stay bound to the agent that created them."
            )
        }
        .task(id: profileID) { await load() }
    }

    private func load() async {
        guard !loadState.isLoading else { return }
        loadState = .loading
        do {
            harnesses = try await model.codingHarnesses(for: profileID)
            loadState = .loaded
        } catch {
            loadState = .failed(message: error.localizedDescription)
        }
    }

    private func refresh() async {
        guard !loadState.isLoading else { return }
        loadState = .loading
        do {
            harnesses = try await model.refreshCodingHarnesses(for: profileID)
            loadState = .loaded
        } catch {
            loadState = .failed(message: error.localizedDescription)
        }
    }
}

private struct CodingAgentSettingsRow: View {
    let harness: CodingHarness

    var body: some View {
        HStack(spacing: 12) {
            HarnessLogoView(
                driver: harness.driver.rawValue,
                accessibilityName: harness.displayName,
                size: 26
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(verbatim: harness.displayName)
                        .font(.body.weight(.medium))
                    if let badgeLabel = harness.badgeLabel {
                        Text(verbatim: badgeLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.orange.opacity(0.12), in: Capsule())
                    }
                }
                Text(verbatim: harness.statusSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(harness.statusSummary)
    }

    private var statusColor: Color {
        if !harness.enabled { return .secondary }
        if harness.isReady { return .green }
        if harness.status == .error || !harness.isAvailable { return .red }
        return .orange
    }
}

private struct CodingAgentDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let profileID: UUID
    let harness: CodingHarness
    let onUpdated: ([CodingHarness]) -> Void
    @State private var enabled: Bool
    @State private var displayName: String
    @State private var accentColor: String
    @State private var configuration: [String: String]
    @State private var environment: [CodingHarnessEnvironmentVariable]
    @State private var isSaving = false
    @State private var saveErrorMessage: String?

    init(
        profileID: UUID,
        harness: CodingHarness,
        onUpdated: @escaping ([CodingHarness]) -> Void
    ) {
        self.profileID = profileID
        self.harness = harness
        self.onUpdated = onUpdated
        _enabled = State(initialValue: harness.enabled)
        _displayName = State(initialValue: harness.configuredDisplayName ?? "")
        _accentColor = State(initialValue: harness.accentColor ?? "")
        _configuration = State(initialValue: harness.configuration)
        _environment = State(initialValue: harness.environment)
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    HarnessLogoView(
                        driver: harness.driver.rawValue,
                        accessibilityName: harness.displayName,
                        size: 34
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: harness.displayName)
                            .font(.headline)
                        Text(verbatim: harness.instanceID)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                LabeledContent("Status", value: harness.statusSummary)
                if let version = harness.version {
                    LabeledContent("Version", value: version)
                }
                Toggle("Enabled", isOn: $enabled)
                    .accessibilityIdentifier("coding-agent-enabled")
            }

            Section("Identity") {
                TextField("Display name", text: $displayName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                TextField("Accent color", text: $accentColor, prompt: Text("#RRGGBB"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .fontDesign(.monospaced)
                if !accentColorIsValid {
                    Text("Use a six-digit hexadecimal color such as #FF8A00.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if !configurationFields.isEmpty {
                Section {
                    ForEach(configurationFields, id: \.key) { field in
                        if field.isSecret {
                            SecureField(field.title, text: configurationBinding(field.key))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            TextField(
                                field.title,
                                text: configurationBinding(field.key),
                                prompt: Text(field.placeholder)
                            )
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        }
                        if !field.detail.isEmpty {
                            Text(verbatim: field.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Agent Configuration")
                } footer: {
                    Text(
                        "Commands and paths are resolved on \(profileName), not on this iPad. Leave optional paths blank to use the T3 host account’s defaults."
                    )
                }
            } else if harness.driver.presentation.logoAssetName == nil {
                Section {
                    Text(
                        "This host uses a driver this app does not know yet. Its configuration is preserved and remains read-only here."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }

            Section {
                ForEach(environment.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            TextField("Variable name", text: environmentNameBinding(index))
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .fontDesign(.monospaced)
                                .disabled(environment[index].valueRedacted == true)
                                .accessibilityHint(
                                    environment[index].valueRedacted == true
                                        ? "Replace the stored secret value before renaming this variable."
                                        : ""
                                )
                            Button(role: .destructive) {
                                environment.remove(at: index)
                            } label: {
                                Label("Remove Variable", systemImage: "trash")
                                    .labelStyle(.iconOnly)
                            }
                        }
                        if environment[index].sensitive {
                            SecureField(
                                environment[index].valueRedacted == true
                                    ? "Stored value (unchanged)"
                                    : "Value",
                                text: environmentValueBinding(index)
                            )
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        } else {
                            TextField("Value", text: environmentValueBinding(index))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        Toggle("Sensitive", isOn: environmentSensitiveBinding(index))
                            .font(.subheadline)
                    }
                    .padding(.vertical, 4)
                }

                Button {
                    environment.append(
                        CodingHarnessEnvironmentVariable(
                            name: "",
                            value: "",
                            sensitive: false
                        ))
                } label: {
                    Label("Add Environment Variable", systemImage: "plus")
                }
            } header: {
                Text("Environment Variables")
            } footer: {
                Text("Sensitive values returned redacted by T3 remain unchanged until you enter a replacement.")
            }
        }
        .navigationTitle(harness.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button("Save") {
                        save()
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("coding-agent-save")
                }
            }
        }
        .alert(
            "Could not update coding agent",
            isPresented: Binding(
                get: { saveErrorMessage != nil },
                set: { if !$0 { saveErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveErrorMessage ?? "")
        }
    }

    private var canSave: Bool {
        !isSaving && accentColorIsValid
            && environment.allSatisfy { variable in
                let name = variable.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return !name.isEmpty
                    && name.range(
                        of: #"^[A-Za-z_][A-Za-z0-9_]*$"#,
                        options: .regularExpression
                    ) != nil
            }
    }

    private var accentColorIsValid: Bool {
        let trimmedAccent = accentColor.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedAccent.isEmpty
            || trimmedAccent.range(
                of: #"^#[0-9A-Fa-f]{6}$"#,
                options: .regularExpression
            ) != nil
    }

    private var profileName: String {
        model.profiles.first { $0.id == profileID }?.name
            ?? String(localized: "this environment")
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        Task {
            do {
                let updated = try await model.updateCodingHarness(
                    harness,
                    profileID: profileID,
                    displayName: displayName,
                    accentColor: accentColor,
                    enabled: enabled,
                    environment: environment,
                    configuration: configuration.filter {
                        Set(configurationFields.map(\.key)).contains($0.key)
                    }
                )
                onUpdated(updated)
                isSaving = false
                dismiss()
            } catch {
                isSaving = false
                saveErrorMessage = error.localizedDescription
            }
        }
    }

    private func configurationBinding(_ key: String) -> Binding<String> {
        Binding(
            get: { configuration[key] ?? "" },
            set: { configuration[key] = $0 }
        )
    }

    private func environmentNameBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { environment.indices.contains(index) ? environment[index].name : "" },
            set: {
                guard environment.indices.contains(index),
                    environment[index].valueRedacted != true
                else { return }
                environment[index].name = $0
            }
        )
    }

    private func environmentValueBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { environment.indices.contains(index) ? environment[index].value : "" },
            set: {
                guard environment.indices.contains(index) else { return }
                environment[index].value = $0
                environment[index].valueRedacted = nil
            }
        )
    }

    private func environmentSensitiveBinding(_ index: Int) -> Binding<Bool> {
        Binding(
            get: { environment.indices.contains(index) && environment[index].sensitive },
            set: { if environment.indices.contains(index) { environment[index].sensitive = $0 } }
        )
    }

    private var configurationFields: [CodingAgentConfigurationField] {
        switch harness.driver {
        case .codex:
            [
                .init(
                    "binaryPath", "Executable command", "codex or /usr/local/bin/codex",
                    "Command on the host’s PATH, or an absolute path on the host."),
                .init(
                    "homePath", "CODEX_HOME directory", "~/.codex",
                    "Optional shared Codex configuration directory. Leave blank to use the T3 service account’s default."
                ),
                .init(
                    "shadowHomePath", "Authentication home", "~/.codex-t3/auth",
                    "Optional account-specific home for separate auth.json credentials while sharing state from CODEX_HOME."
                ),
                .init(
                    "launchArgs", "Launch arguments", "",
                    "Additional arguments passed to codex app-server on the T3 host."),
            ]
        case .claudeAgent:
            [
                .init(
                    "binaryPath", "Executable command", "claude or /usr/local/bin/claude",
                    "Command on the host’s PATH, or an absolute path on the host."),
                .init(
                    "homePath", "CLAUDE_CONFIG_DIR directory", "~/.claude",
                    "Optional Claude configuration directory. Leave blank to use the T3 service account’s default."),
                .init(
                    "launchArgs", "Launch arguments", "e.g. --chrome",
                    "Additional arguments passed when the T3 host starts a session."),
            ]
        case .cursor:
            [
                .init(
                    "binaryPath", "Executable command", "cursor-agent or /usr/local/bin/cursor-agent",
                    "Command on the host’s PATH, or an absolute path on the host."),
                .init(
                    "apiEndpoint", "API endpoint", "https://…",
                    "Optional endpoint used by Cursor sessions started on the T3 host."),
            ]
        case .grok:
            [
                .init(
                    "binaryPath", "Executable command", "grok or /usr/local/bin/grok",
                    "Command on the host’s PATH, or an absolute path on the host.")
            ]
        case .openCode:
            [
                .init(
                    "binaryPath", "Executable command", "opencode or /usr/local/bin/opencode",
                    "Command on the host’s PATH, or an absolute path on the host."),
                .init(
                    "serverUrl", "Server URL", "http://127.0.0.1:4096",
                    "Address reachable from the T3 host. Leave blank to let T3 start OpenCode."),
                .init(
                    "serverPassword", "Server password", "Optional",
                    "Credential used by the T3 host. T3 stores this value in plain text.", isSecret: true),
            ]
        default:
            []
        }
    }
}

private struct CodingAgentConfigurationField {
    let key: String
    let title: String
    let placeholder: String
    let detail: String
    let isSecret: Bool

    init(
        _ key: String,
        _ title: String,
        _ placeholder: String,
        _ detail: String,
        isSecret: Bool = false
    ) {
        self.key = key
        self.title = title
        self.placeholder = placeholder
        self.detail = detail
        self.isSecret = isSecret
    }
}
