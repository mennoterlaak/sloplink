import SwiftUI

func pairingHostPrefill(
    environment: [String: String],
    isSimulator: Bool
) -> String? {
    if let testHost = environment["SLOPLINK_UI_TEST_PAIR_HOST"]?.trimmingCharacters(
        in: .whitespacesAndNewlines
    ), !testHost.isEmpty {
        return testHost
    }
    guard isSimulator else { return nil }
    let configuredHost = environment["SLOPLINK_SIMULATOR_PAIR_HOST"]?.trimmingCharacters(
        in: .whitespacesAndNewlines
    )
    return configuredHost.flatMap(\.nilIfEmpty)
}

struct PairingView: View {
    @EnvironmentObject private var model: AppModel
    var prefillsSelectedHost = true
    var targetProfileID: UUID?

    var body: some View {
        NavigationStack {
            PairingForm(
                showsCancel: true,
                prefillsSelectedHost: prefillsSelectedHost,
                targetProfileID: targetProfileID,
                showsHostSetupHelp: false
            )
        }
        .presentationDetents([.large])
        .onDisappear {
            model.pairingTargetProfileID = nil
        }
    }
}

struct AddHostView: View {
    var showsCancel = false

    var body: some View {
        NavigationStack {
            PairingForm(
                showsCancel: showsCancel,
                prefillsSelectedHost: false,
                targetProfileID: nil,
                showsHostSetupHelp: true
            )
        }
        .presentationDetents([.large])
    }
}

private struct PairingForm: View {
    private enum PairingField: Hashable {
        case name
        case host
        case code
    }

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let showsCancel: Bool
    let prefillsSelectedHost: Bool
    let targetProfileID: UUID?
    let showsHostSetupHelp: Bool

    @State private var host = ""
    @State private var code = ""
    @State private var environmentName = ""
    @FocusState private var focusedField: PairingField?

    var body: some View {
        Form {
            if showsHostSetupHelp {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Connect a Host You Control", systemImage: "server.rack")
                            .font(.headline)
                        Text(
                            "Start your T3 Code environment on your own computer or cloud VM, then enter its HTTPS address and short-lived pairing code."
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("add-host-introduction")
                }
            }

            if showsHostSetupHelp {
                Section("Environment") {
                    VStack(alignment: .leading, spacing: 6) {
                        pairingFieldLabel("Name")
                        TextField("Studio", text: $environmentName)
                            .textContentType(.nickname)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .padding(.vertical, 11)
                            .focused($focusedField, equals: .name)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .host }
                            .accessibilityLabel("Environment name")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("pairing-environment-name-hit-target")

                    if let environmentNameValidationMessage {
                        validationLabel(environmentNameValidationMessage)
                    }

                    Text("Optional. When left blank, SlopLink uses the name advertised by T3 Code.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Host") {
                VStack(alignment: .leading, spacing: 6) {
                    pairingFieldLabel("Address")
                    TextField("https://t3.example.com", text: $host)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.vertical, 11)
                        .focused($focusedField, equals: .host)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .code }
                        .accessibilityLabel("Host address")
                        .accessibilityHint(hostValidationMessage ?? "")
                        .onChange(of: host) { _, value in
                            guard let link = t3PairingLink(from: value) else { return }
                            host = link.baseURL.absoluteString
                            code = formattedT3PairingToken(link.token)
                        }
                }
                .contentShape(Rectangle())
                .onTapGesture { focusedField = .host }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("pairing-host-hit-target")

                if let hostValidationMessage {
                    validationLabel(hostValidationMessage)
                }
            }

            Section("Pairing Code") {
                VStack(alignment: .leading, spacing: 6) {
                    pairingFieldLabel("Pairing code")
                    TextField("12 characters", text: $code)
                        .keyboardType(.asciiCapable)
                        .textContentType(.oneTimeCode)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.title2.monospaced())
                        .padding(.vertical, 11)
                        .focused($focusedField, equals: .code)
                        .accessibilityLabel("Pairing code")
                        .accessibilityHint(codeValidationMessage ?? "")
                        .onChange(of: code) { _, value in
                            if let link = t3PairingLink(from: value) {
                                host = link.baseURL.absoluteString
                                code = formattedT3PairingToken(link.token)
                            } else {
                                code = formattedT3PairingToken(value)
                            }
                        }
                }
                .contentShape(Rectangle())
                .onTapGesture { focusedField = .code }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("pairing-code-hit-target")

                if let codeValidationMessage {
                    validationLabel(codeValidationMessage)
                }

                Text(
                    "Enter the 12-character code shown by T3 Code, or paste the full pairing link. It expires after five minutes."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)

            }

            if showsHostSetupHelp {
                Section("Connect to T3 Code") {
                    Label(
                        "Run T3 Code at a private HTTPS address you control.",
                        systemImage: "1.circle"
                    )
                    Label(
                        "Generate a client pairing code in T3 Code.",
                        systemImage: "2.circle"
                    )
                    Label(
                        "Enter the address and code here to connect directly.",
                        systemImage: "3.circle"
                    )
                }
            }

            Section {
                Label("Tokens stay in this-device-only Keychain storage.", systemImage: "lock.shield")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .disabled(model.isLoading)
        .navigationTitle(
            prefillsSelectedHost
                ? String(localized: "Pair Again")
                : String(localized: "Add Host")
        )
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsCancel {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Pair", action: pair)
                    .disabled(!isValid || model.isLoading)
            }
        }
        .overlay {
            if model.isLoading {
                ProgressView("Pairing securely…")
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .onAppear(perform: populateInitialValues)
    }

    private var hostURL: URL? {
        guard let url = URL(string: host.trimmingCharacters(in: .whitespacesAndNewlines)),
            url.isValidSecureCodexHost
        else { return nil }
        return t3EnvironmentBaseURL(from: url)
    }

    private var hostValidationMessage: String? {
        guard !host.isEmpty, hostURL == nil else { return nil }
        return String(localized: "Enter a private HTTPS address without a query or fragment.")
    }

    private var codeValidationMessage: String? {
        guard !code.isEmpty, !isValidT3Code else { return nil }
        return String(localized: "Enter all 12 characters shown by T3 Code.")
    }

    private var environmentNameValidationMessage: String? {
        let trimmedName = environmentName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedName.count > 160 else { return nil }
        return String(localized: "Use 160 characters or fewer.")
    }

    private var isValid: Bool {
        hostURL != nil
            && isValidT3Code
            && environmentNameValidationMessage == nil
    }

    private var isValidT3Code: Bool {
        code.range(
            of: "^[23456789ABCDEFGHJKLMNPQRSTUVWXYZ]{12}$",
            options: .regularExpression
        ) != nil
    }

    private func validationLabel(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.caption)
            .foregroundStyle(.red)
            .accessibilityLabel("Error: \(message)")
    }

    private func pairingFieldLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    private func populateInitialValues() {
        if prefillsSelectedHost, let profile = pairingTargetProfile, !profile.isDemo {
            host = profile.baseURL.absoluteString
        }
        #if DEBUG
            let environment = ProcessInfo.processInfo.environment
            #if targetEnvironment(simulator)
                let isSimulator = true
            #else
                let isSimulator = false
            #endif
            if environment["SLOPLINK_UI_TEST_PAIR_HOST"] != nil
                || !prefillsSelectedHost
                || host.isEmpty,
                let prefilledHost = pairingHostPrefill(
                    environment: environment,
                    isSimulator: isSimulator
                )
            {
                host = prefilledHost
            }
            if let testCode = environment["SLOPLINK_UI_TEST_PAIR_CODE"] {
                code = testCode
            }
            if let testName = environment["SLOPLINK_UI_TEST_PAIR_NAME"] {
                environmentName = testName
            }
        #endif
    }

    private func pair() {
        guard let hostURL else { return }
        Task {
            let existingProfile = pairingProfileToReplace(
                prefillsSelectedHost: prefillsSelectedHost,
                selectedProfile: pairingTargetProfile,
                profiles: model.profiles,
                baseURL: hostURL
            )
            let requestedName = environmentName.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            let profile = pairingCandidateProfile(
                replacing: existingProfile,
                name: pairingProfileName(
                    prefillsSelectedHost: prefillsSelectedHost,
                    selectedProfile: existingProfile,
                    fallbackName: requestedName
                ),
                baseURL: hostURL
            )
            _ = await model.completePairing(profile: profile, code: code)
        }
    }

    private var pairingTargetProfile: HostProfile? {
        if let targetProfileID {
            return model.profiles.first { $0.id == targetProfileID }
        }
        return model.selectedProfile
    }
}

func pairingProfileToReplace(
    prefillsSelectedHost: Bool,
    selectedProfile: HostProfile?,
    profiles: [HostProfile],
    baseURL: URL
) -> HostProfile? {
    if prefillsSelectedHost { return selectedProfile }
    let normalizedBaseURL = baseURL.slopLinkNormalizedBaseURL
    return profiles.first {
        !$0.isDemo && $0.baseURL.slopLinkNormalizedBaseURL == normalizedBaseURL
    }
}

func pairingProfileName(
    prefillsSelectedHost: Bool,
    selectedProfile: HostProfile?,
    fallbackName: String
) -> String {
    guard prefillsSelectedHost else { return fallbackName }
    return selectedProfile?.name ?? fallbackName
}

func pairingCandidateProfile(
    replacing selectedProfile: HostProfile?,
    name: String,
    baseURL: URL
) -> HostProfile {
    guard var profile = selectedProfile, !profile.isDemo else {
        return HostProfile(name: name, baseURL: baseURL)
    }
    profile.name = name
    profile.baseURL = baseURL
    return profile
}

extension String {
    fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
