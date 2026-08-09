import Foundation

struct HostCapabilities: Codable, Hashable, Sendable {
    var supportsTerminal = true
    var supportsFiles = true
    var supportsThreadSettlement: Bool?
    var supportsThreadSnooze: Bool?

    init(
        supportsTerminal: Bool = true,
        supportsFiles: Bool = true,
        supportsThreadSettlement: Bool? = nil,
        supportsThreadSnooze: Bool? = nil
    ) {
        self.supportsTerminal = supportsTerminal
        self.supportsFiles = supportsFiles
        self.supportsThreadSettlement = supportsThreadSettlement
        self.supportsThreadSnooze = supportsThreadSnooze
    }
}

struct HostProfile: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var baseURL: URL
    var projectRoots: [String]
    var capabilities: HostCapabilities
    var isDemo: Bool
    var lastConnectedAt: Date?
    var t3EnvironmentID: String?

    init(
        id: UUID = UUID(),
        name: String,
        baseURL: URL,
        projectRoots: [String] = [],
        capabilities: HostCapabilities = .init(),
        isDemo: Bool = false,
        lastConnectedAt: Date? = nil,
        t3EnvironmentID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.projectRoots = projectRoots
        self.capabilities = capabilities
        self.isDemo = isDemo
        self.lastConnectedAt = lastConnectedAt
        self.t3EnvironmentID = t3EnvironmentID
    }

    /// A useful but credential-safe representation of the configured endpoint.
    /// Keep the scheme, non-default port, and base path so two distinct hosts do
    /// not appear identical in management UI.
    var displayEndpoint: String {
        let safeFallback = baseURL.host ?? String(localized: "Host")
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return safeFallback
        }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.string ?? components.host ?? safeFallback
    }
}

extension URL {
    var slopLinkNormalizedBaseURL: String {
        guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
            return absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.percentEncodedPath =
            components.percentEncodedPath
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .isEmpty
            ? ""
            : "/"
                + components.percentEncodedPath
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return components.string ?? absoluteString
    }

    var isValidSecureCodexHost: Bool {
        guard scheme?.lowercased() == "https",
            let host, !host.isEmpty,
            user == nil, password == nil,
            query == nil, fragment == nil
        else { return false }
        return true
    }
}

struct PairingCredential: Codable, Equatable, Sendable {
    var profileID: UUID
    var accessToken: String
    var expiresAt: Date

    var isExpired: Bool { expiresAt <= Date() }
}

struct CodexProject: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var profileID: UUID
    var name: String
    var rootPath: String
    var taskCount: Int
    var isFavorite: Bool
}

struct ProjectGitContext: Codable, Equatable, Sendable {
    var projectID: String
    var currentBranch: String?
    var branches: [String]
    var supportsWorktrees: Bool
}

enum NewThreadLocation: Equatable, Sendable {
    case projectDirectory
    case currentBranch(String)
    case newWorktree(baseBranch: String)

    var baseBranch: String? {
        switch self {
        case .projectDirectory: nil
        case .currentBranch(let branch), .newWorktree(let branch): branch
        }
    }

    var createWorktree: Bool {
        if case .newWorktree = self { return true }
        return false
    }
}

enum CodexTaskStatus: String, Codable, CaseIterable, Sendable {
    case idle
    case running
    case waitingForApproval
    case awaitingInput
    case planReady
    case failed
    case completed
    case archived

    var title: String {
        switch self {
        case .idle: String(localized: "Idle")
        case .running: String(localized: "Running")
        case .waitingForApproval: String(localized: "Approval")
        case .awaitingInput: String(localized: "Input needed")
        case .planReady: String(localized: "Plan ready")
        case .failed: String(localized: "Failed")
        case .completed: String(localized: "Completed")
        case .archived: String(localized: "Archived")
        }
    }
}

enum SubagentLifecycleStatus: String, Codable, Sendable {
    case pendingInit
    case running
    case interrupted
    case completed
    case errored
    case shutdown
    case notFound

    var isTerminal: Bool {
        switch self {
        case .pendingInit, .running: false
        case .interrupted, .completed, .errored, .shutdown, .notFound: true
        }
    }

    var title: String {
        switch self {
        case .pendingInit: String(localized: "Starting")
        case .running: String(localized: "Running")
        case .interrupted: String(localized: "Interrupted")
        case .completed, .shutdown: String(localized: "Completed")
        case .errored: String(localized: "Failed")
        case .notFound: String(localized: "Unavailable")
        }
    }
}

struct CodexTask: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var projectID: String
    var title: String
    var preview: String
    var status: CodexTaskStatus
    var updatedAt: Date
    var createdAt: Date
    var model: String
    var workingDirectory: String
    var unreadCount: Int
    var isPinned: Bool
    var currentTurnID: String? = nil
    var parentTaskID: String? = nil
    var forkedFromTaskID: String? = nil
    var agentNickname: String? = nil
    var agentRole: String? = nil
    var sourceKind: String? = nil
    var gitBranch: String? = nil
    var isWorktree: Bool = false
    var providerInstanceID: String? = nil
    var providerOptions: [String: CodingHarnessOptionValue] = [:]
    var settledOverride: String? = nil
    var settledAt: Date? = nil
    var snoozedAt: Date? = nil
    var snoozedUntil: Date? = nil
    var latestUserMessageAt: Date? = nil
    var latestTurnRequestedAt: Date? = nil
    var latestTurnStartedAt: Date? = nil
    var latestTurnCompletedAt: Date? = nil
    var sessionUpdatedAt: Date? = nil

    var isSubagent: Bool {
        parentTaskID != nil
    }

    var isRelatedTask: Bool {
        parentTaskID != nil || forkedFromTaskID != nil
    }

}

enum TimelineKind: String, Codable, CaseIterable, Sendable {
    case userMessage
    case assistantMessage
    case reasoning
    case command
    case commandOutput
    case fileChange
    case mcpToolCall
    case dynamicToolCall
    case collaboration
    case webSearch
    case imageView
    case plan
    case approval
    case notice
    case error
}

enum TimelineState: String, Codable, Sendable {
    case pending
    case streaming
    case succeeded
    case failed
    case cancelled
}

struct TimelineItem: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var taskID: String
    var turnID: String? = nil
    var sequence: Int
    var kind: TimelineKind
    var title: String? = nil
    var body: String
    var createdAt: Date
    var state: TimelineState
    var metadata: [String: String]
}

enum ApprovalKind: String, Codable, Sendable {
    case command
    case fileRead
    case fileAccess
    case fileChange
    case networkAccess
    case secretAccess
    case externalAction
}

enum ApprovalRisk: String, Codable, Sendable {
    case low
    case medium
    case high
}

enum ApprovalDecision: String, Codable, Sendable {
    case allowOnce
    case allowForSession
    case deny

    var wireValue: String {
        switch self {
        case .allowOnce: "approve_once"
        case .allowForSession: "approve_session"
        case .deny: "deny"
        }
    }

    init?(wireValue: String) {
        switch wireValue {
        case "approve_once": self = .allowOnce
        case "approve_session": self = .allowForSession
        case "deny": self = .deny
        default: return nil
        }
    }
}

enum SandboxMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case readOnly = "read-only"
    case workspaceWrite = "workspace-write"
    case dangerFullAccess = "danger-full-access"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .readOnly: String(localized: "Read only")
        case .workspaceWrite: String(localized: "Workspace")
        case .dangerFullAccess: String(localized: "Full access")
        }
    }

    var detail: String {
        switch self {
        case .readOnly: String(localized: "Codex can inspect files, but cannot change them.")
        case .workspaceWrite: String(localized: "Codex can change files inside the selected project.")
        case .dangerFullAccess: String(localized: "Codex can access paths and resources outside the project sandbox.")
        }
    }

    var systemImage: String {
        switch self {
        case .readOnly: "lock"
        case .workspaceWrite: "folder.badge.gearshape"
        case .dangerFullAccess: "lock.open"
        }
    }
}

enum CodexApprovalPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case untrusted
    case onRequest = "on-request"
    case never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .untrusted: String(localized: "Untrusted commands")
        case .onRequest: String(localized: "When needed")
        case .never: String(localized: "Full Access")
        }
    }

    var detail: String {
        switch self {
        case .untrusted: String(localized: "Ask before commands outside the trusted set.")
        case .onRequest: String(localized: "Let Codex request approval when it reaches a boundary.")
        case .never: String(localized: "Run commands without requesting approval.")
        }
    }

    var systemImage: String {
        switch self {
        case .untrusted: "checkmark.shield"
        case .onRequest: "hand.raised"
        case .never: "exclamationmark.triangle.fill"
        }
    }
}

enum ComposerPermissionMode: String, CaseIterable, Identifiable, Sendable {
    case supervised
    case autoAcceptEdits
    case automatic
    case askForApproval
    case approveForMe
    case fullAccess
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .supervised: String(localized: "Supervised")
        case .autoAcceptEdits: String(localized: "Auto-accept edits")
        case .automatic: String(localized: "Auto")
        case .askForApproval: String(localized: "Ask for approval")
        case .approveForMe: String(localized: "Approve for me")
        case .fullAccess: String(localized: "Full access")
        case .custom: String(localized: "Custom (config.toml)")
        }
    }

    var detail: String {
        switch self {
        case .supervised:
            String(localized: "Ask before running commands or changing files.")
        case .autoAcceptEdits:
            String(localized: "Allow file edits, but ask before commands that need approval.")
        case .automatic:
            String(localized: "Let the coding agent work automatically within its project sandbox.")
        case .askForApproval:
            String(localized: "Always ask before changing files outside the project or using the internet.")
        case .approveForMe:
            String(localized: "Only ask for actions detected as potentially unsafe.")
        case .fullAccess:
            String(localized: "Full computer access for the next turn (increased risk).")
        case .custom:
            String(localized: "Use the permissions defined in config.toml.")
        }
    }

    var systemImage: String {
        switch self {
        case .supervised: "eye"
        case .autoAcceptEdits: "pencil.and.outline"
        case .automatic: "wand.and.stars"
        case .askForApproval: "hand.raised"
        case .approveForMe: "checkmark.shield"
        case .fullAccess: "exclamationmark.shield"
        case .custom: "gearshape"
        }
    }

    var sandboxMode: SandboxMode? {
        switch self {
        case .supervised: .readOnly
        case .autoAcceptEdits, .automatic, .askForApproval, .approveForMe: .workspaceWrite
        case .fullAccess: .dangerFullAccess
        case .custom: nil
        }
    }

    var approvalPolicy: CodexApprovalPolicy? {
        switch self {
        case .supervised, .autoAcceptEdits, .askForApproval: .onRequest
        case .automatic, .approveForMe: .untrusted
        case .fullAccess: .never
        case .custom: nil
        }
    }
}

enum ComposerReturnBehavior: String, CaseIterable, Identifiable, Sendable {
    case send
    case newline

    var id: String { rawValue }

    var title: String {
        switch self {
        case .send: String(localized: "Send message")
        case .newline: String(localized: "Insert new line")
        }
    }

    var detail: String {
        switch self {
        case .send:
            String(localized: "Return sends. Shift-Return inserts a new line.")
        case .newline:
            String(localized: "Return inserts a new line.")
        }
    }
}

enum ReasoningEffort: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case minimal
    case low
    case medium
    case high
    case xhigh
    case max
    case ultra

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: String(localized: "None")
        case .minimal: String(localized: "Minimal")
        case .low: String(localized: "Light")
        case .medium: String(localized: "Medium")
        case .high: String(localized: "High")
        case .xhigh: String(localized: "Extra High")
        case .max: String(localized: "Max")
        case .ultra: String(localized: "Ultra")
        }
    }

    /// A compact visual summary of the active reasoning level in the composer.
    var systemImage: String {
        switch self {
        case .none: "circle"
        case .minimal: "circle.lefthalf.filled"
        case .low: "bolt"
        case .medium: "speedometer"
        case .high: "brain"
        case .xhigh: "brain.head.profile"
        case .max: "sparkles"
        case .ultra: "star.fill"
        }
    }

    /// The compact desktop picker orders effort from faster to smarter.
    var powerRank: Int {
        switch self {
        case .none: 0
        case .minimal: 1
        case .low: 2
        case .medium: 3
        case .high: 4
        case .xhigh: 5
        case .max: 6
        case .ultra: 7
        }
    }
}

/// Open T3 driver identifier. Driver slugs are deliberately not modeled as a
/// closed enum because a host may expose drivers added by a fork or a newer
/// server release.
struct CodingHarnessDriver: RawRepresentable, Codable, Hashable, Sendable {
    var rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let codex = Self(rawValue: "codex")
    static let claudeAgent = Self(rawValue: "claudeAgent")
    static let cursor = Self(rawValue: "cursor")
    static let grok = Self(rawValue: "grok")
    static let openCode = Self(rawValue: "opencode")

    var presentation: CodingHarnessDriverPresentation {
        switch self {
        case .codex:
            CodingHarnessDriverPresentation(
                displayName: "Codex",
                logoAssetName: "ProviderLogoCodex"
            )
        case .claudeAgent:
            CodingHarnessDriverPresentation(
                displayName: "Claude",
                logoAssetName: "ProviderLogoClaude"
            )
        case .cursor:
            CodingHarnessDriverPresentation(
                displayName: "Cursor",
                logoAssetName: "ProviderLogoCursor"
            )
        case .grok:
            CodingHarnessDriverPresentation(
                displayName: "Grok",
                logoAssetName: "ProviderLogoGrok"
            )
        case .openCode:
            CodingHarnessDriverPresentation(
                displayName: "OpenCode",
                logoAssetName: "ProviderLogoOpenCode"
            )
        default:
            CodingHarnessDriverPresentation(
                displayName: Self.humanize(rawValue),
                logoAssetName: nil
            )
        }
    }

    private static func humanize(_ value: String) -> String {
        let separated =
            value
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(
                of: "([a-z0-9])([A-Z])",
                with: "$1 $2",
                options: .regularExpression
            )
        let words =
            separated
            .split(whereSeparator: \Character.isWhitespace)
            .map { word in
                word.prefix(1).uppercased() + word.dropFirst()
            }
        return words.isEmpty ? value : words.joined(separator: " ")
    }
}

struct CodingHarnessDriverPresentation: Hashable, Sendable {
    var displayName: String
    var logoAssetName: String?
}

/// Open provider-state value with conveniences for the statuses understood by
/// the current T3 contract.
struct CodingHarnessStatus: RawRepresentable, Codable, Hashable, Sendable {
    var rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let ready = Self(rawValue: "ready")
    static let warning = Self(rawValue: "warning")
    static let error = Self(rawValue: "error")
    static let disabled = Self(rawValue: "disabled")
}

struct CodingHarnessAuthStatus: RawRepresentable, Codable, Hashable, Sendable {
    var rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let authenticated = Self(rawValue: "authenticated")
    static let unauthenticated = Self(rawValue: "unauthenticated")
    static let unknown = Self(rawValue: "unknown")
}

struct CodingHarnessAuthentication: Codable, Hashable, Sendable {
    var status: CodingHarnessAuthStatus
    var type: String? = nil
    var label: String? = nil
    var email: String? = nil
}

struct CodingHarnessAvailability: RawRepresentable, Codable, Hashable, Sendable {
    var rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let available = Self(rawValue: "available")
    static let unavailable = Self(rawValue: "unavailable")
}

struct CodingHarnessOptionKind: RawRepresentable, Codable, Hashable, Sendable {
    var rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let select = Self(rawValue: "select")
    static let boolean = Self(rawValue: "boolean")
}

enum CodingHarnessOptionValue: Codable, Hashable, Sendable {
    case string(String)
    case boolean(Bool)

    var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    var booleanValue: Bool? {
        guard case .boolean(let value) = self else { return nil }
        return value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            self = .string(string)
        } else {
            self = .boolean(try container.decode(Bool.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .boolean(let value):
            try container.encode(value)
        }
    }
}

struct CodingHarnessOptionChoice: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var label: String
    var description: String? = nil
    var isDefault: Bool? = nil
}

/// Driver-defined model option. The type remains open so newer drivers can be
/// displayed generically while the known select/boolean shapes retain their
/// complete current-value metadata.
struct CodingHarnessOptionDescriptor: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var label: String
    var description: String? = nil
    var type: CodingHarnessOptionKind
    var options: [CodingHarnessOptionChoice]? = nil
    var currentValue: CodingHarnessOptionValue? = nil
    var promptInjectedValues: [String]? = nil
}

struct CodingHarnessModelCapabilities: Codable, Hashable, Sendable {
    var optionDescriptors: [CodingHarnessOptionDescriptor]? = nil
}

struct CodingHarnessModel: Codable, Identifiable, Hashable, Sendable {
    var slug: String
    var name: String
    var shortName: String? = nil
    var subProvider: String? = nil
    var isCustom: Bool
    var isDefault: Bool? = nil
    var capabilities: CodingHarnessModelCapabilities? = nil

    var id: String { slug }
    var displayName: String { shortName ?? name }
}

struct CodingHarness: Identifiable, Hashable, Sendable {
    var instanceID: String
    var driver: CodingHarnessDriver
    var configuredDisplayName: String?
    var accentColor: String?
    var badgeLabel: String?
    var continuationGroupKey: String?
    var showInteractionModeToggle: Bool
    var requiresNewThreadForModelChange: Bool
    var enabled: Bool
    var installed: Bool
    var version: String?
    var status: CodingHarnessStatus
    var authentication: CodingHarnessAuthentication
    var checkedAt: Date?
    var message: String?
    var availability: CodingHarnessAvailability
    var unavailableReason: String?
    var models: [CodingHarnessModel]
    var configuration: [String: String] = [:]
    var environment: [CodingHarnessEnvironmentVariable] = []
    var isExplicitlyConfigured: Bool = false

    var id: String { instanceID }
    var driverDisplayName: String { driver.presentation.displayName }
    var logoAssetName: String? { driver.presentation.logoAssetName }
    var isDefaultInstance: Bool { instanceID == driver.rawValue }
    var isAvailable: Bool { availability != .unavailable }
    var isReady: Bool { status == .ready }
    var isSelectable: Bool { enabled && isAvailable && isReady }

    var displayName: String {
        if let configuredDisplayName = configuredDisplayName?.trimmingCharacters(
            in: .whitespacesAndNewlines
        ), !configuredDisplayName.isEmpty, configuredDisplayName != driverDisplayName {
            return configuredDisplayName
        }
        if !isDefaultInstance {
            let instanceName = CodingHarnessDriver(rawValue: instanceID).presentation.displayName
            if !instanceName.isEmpty { return instanceName }
        }
        if let configuredName = configuredDisplayName?.trimmingCharacters(
            in: .whitespacesAndNewlines
        ), !configuredName.isEmpty {
            return configuredName
        }
        return driverDisplayName
    }

    var statusSummary: String {
        if !isAvailable {
            return unavailableReason ?? String(localized: "Unavailable")
        }
        if !enabled || status == .disabled {
            return String(localized: "Disabled")
        }
        if authentication.status == .unauthenticated {
            return authentication.label ?? String(localized: "Sign in required")
        }
        switch status {
        case .ready:
            return String(localized: "Ready")
        case .warning:
            return message ?? String(localized: "Needs attention")
        case .error:
            return message ?? String(localized: "Error")
        default:
            return message ?? CodingHarnessDriver(rawValue: status.rawValue).presentation.displayName
        }
    }
}

struct CodingHarnessEnvironmentVariable: Codable, Hashable, Sendable {
    var name: String
    var value: String
    var sensitive: Bool
    var valueRedacted: Bool? = nil
}

/// Editable provider-instance envelope from ServerSettings. `rawConfiguration`
/// intentionally stays as JSON so driver-specific and newer fields survive a
/// read-modify-write cycle without the app understanding their schema.
struct CodingHarnessConfiguration: Identifiable, Equatable, Sendable {
    var instanceID: String
    var driver: CodingHarnessDriver
    var displayName: String? = nil
    var accentColor: String? = nil
    var environment: [CodingHarnessEnvironmentVariable]? = nil
    var enabled: Bool? = nil
    var rawConfiguration: JSONValue? = nil

    var id: String { instanceID }
}

/// Full raw settings are retained alongside the typed instance projection so
/// callers can replace the providerInstances map without dropping unrelated
/// host settings.
struct CodingHarnessSettings: Equatable, Sendable {
    var rawValue: JSONValue
    var providerInstances: [String: CodingHarnessConfiguration]
}

struct CodexModelOption: Codable, Identifiable, Hashable, Sendable {
    var model: String
    var displayName: String
    var description: String
    var isDefault: Bool
    var defaultReasoningEffort: ReasoningEffort
    var supportedReasoningEfforts: [ReasoningEffort]
    var defaultServiceTier: String? = nil
    var serviceTiers: [CodexServiceTierOption]? = nil
    var providerInstanceID: String? = nil
    var providerDriver: CodingHarnessDriver? = nil
    var providerDisplayName: String? = nil
    var providerAccentColor: String? = nil
    var optionDescriptors: [CodingHarnessOptionDescriptor]? = nil

    var id: String {
        providerInstanceID.map { "\($0)|\(model)" } ?? model
    }

    var fastServiceTier: CodexServiceTierOption? {
        serviceTiers?.first(where: \.isFast)
    }
}

struct CodexServiceTierOption: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var description: String

    var isFast: Bool {
        let normalizedID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalizedID == "fast" || normalizedID == "priority" || normalizedName == "fast"
    }
}

struct ThreadTokenUsage: Codable, Equatable, Sendable {
    var threadID: String
    var turnID: String?
    var usedTokens: Int
    var contextWindow: Int?

    var fractionUsed: Double? {
        guard let contextWindow, contextWindow > 0 else { return nil }
        return min(max(Double(usedTokens) / Double(contextWindow), 0), 1)
    }

    var percentUsed: Int? {
        fractionUsed.map { Int(($0 * 100).rounded()) }
    }
}

struct ApprovalRequest: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var taskID: String
    var kind: ApprovalKind
    var title: String
    var detail: String
    var command: String?
    var workingDirectory: String?
    var createdAt: Date
    var expiresAt: Date?
    var risk: ApprovalRisk? = nil
    var allowedDecisions: [ApprovalDecision]? = nil

    var effectiveAllowedDecisions: Set<ApprovalDecision> {
        guard let allowedDecisions else { return [.allowOnce, .deny] }
        return Set(allowedDecisions)
    }
}

enum UserInputAnswer: Codable, Equatable, Sendable {
    case text(String)
    case selections([String])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self = .text(text)
        } else {
            self = .selections(try container.decode([String].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let text):
            try container.encode(text)
        case .selections(let labels):
            try container.encode(labels)
        }
    }
}

struct UserInputOption: Codable, Hashable, Sendable {
    var label: String
    var description: String
}

struct UserInputQuestion: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var header: String
    var question: String
    var options: [UserInputOption]
    var multiSelect: Bool = false
}

struct UserInputRequest: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var taskID: String
    var createdAt: Date
    var questions: [UserInputQuestion]

    /// Free-form and single-select answers are strings. Multi-select answers
    /// preserve the server-provided option order as an array of labels.
    func normalizedAnswers(
        from answers: [String: UserInputAnswer]
    ) -> [String: UserInputAnswer]? {
        guard !questions.isEmpty else { return nil }
        var normalized: [String: UserInputAnswer] = [:]
        normalized.reserveCapacity(questions.count)
        for question in questions {
            guard normalized[question.id] == nil, let answer = answers[question.id] else {
                return nil
            }
            switch answer {
            case .text(let text):
                let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                normalized[question.id] = .text(text)
            case .selections(let labels):
                guard question.multiSelect else { return nil }
                let selected = Set(
                    labels.map {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    }.filter { !$0.isEmpty })
                guard !selected.isEmpty else { return nil }
                var seen = Set<String>()
                let ordered = question.options.compactMap { option -> String? in
                    guard selected.contains(option.label),
                        seen.insert(option.label).inserted
                    else { return nil }
                    return option.label
                }
                guard ordered.count == selected.count else { return nil }
                normalized[question.id] = .selections(ordered)
            }
        }
        return normalized
    }
}

enum DiffLineKind: String, Codable, Sendable {
    case context
    case addition
    case deletion
    case header
}

struct DiffLine: Codable, Identifiable, Hashable, Sendable {
    var id: String { "\(oldLine ?? -1):\(newLine ?? -1):\(text.hashValue)" }
    var oldLine: Int? = nil
    var newLine: Int? = nil
    var kind: DiffLineKind
    var text: String
}

struct FileDiff: Codable, Identifiable, Hashable, Sendable {
    var id: String { path }
    var path: String
    var oldPath: String? = nil
    var additions: Int
    var deletions: Int
    var lines: [DiffLine]
    var isBinary: Bool
}

enum RemoteFileKind: String, Codable, Sendable {
    case file
    case directory
    case symbolicLink
}

struct RemoteFile: Codable, Identifiable, Hashable, Sendable {
    var id: String { path }
    var path: String
    var name: String
    var kind: RemoteFileKind
    var byteCount: Int64? = nil
    var modifiedAt: Date? = nil
    var contentHash: String? = nil
}

struct RemoteFileContent: Codable, Equatable, Sendable {
    var path: String
    var text: String
    var contentHash: String
    var byteCount: Int64
    var isTruncated: Bool
}

struct TerminalSession: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var projectID: String? = nil
    var taskID: String? = nil
    var title: String
    var workingDirectory: String
    var shell: String
    var rows: Int
    var columns: Int
    var isRunning: Bool
}

struct TerminalChunk: Codable, Hashable, Sendable {
    var sessionID: String
    var sequence: Int
    var text: String
}

struct ComposerAttachment: Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var data: Data
    var mimeType: String
}

/// The independently observable lifecycle for a remote-backed app surface.
///
/// Keeping this separate from the app-wide connection phase lets the UI tell
/// the difference between an empty result and a request that is still loading
/// or failed while cached data was cleared.
enum SurfaceLoadState: Equatable, Sendable {
    case idle
    case loading
    case loaded
    case failed(message: String)

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    var errorMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}
