import Foundation

struct ScopedEnvironmentProject: Identifiable, Equatable, Sendable {
    var profileID: UUID
    var environmentName: String
    var project: CodexProject
    var tasks: [CodexTask]
    var codingHarnesses: [CodingHarness] = []
    var capabilities: HostCapabilities

    var id: String {
        Self.identifier(profileID: profileID, projectID: project.id)
    }

    static func identifier(profileID: UUID, projectID: String) -> String {
        "\(profileID.uuidString.lowercased())::\(projectID)"
    }
}

struct ScopedEnvironmentThread: Identifiable, Equatable, Sendable {
    var profileID: UUID
    var environmentName: String
    var project: CodexProject
    var task: CodexTask
    var codingHarnesses: [CodingHarness] = []
    var capabilities: HostCapabilities

    var id: String {
        Self.identifier(profileID: profileID, threadID: task.id)
    }

    static func identifier(profileID: UUID, threadID: String) -> String {
        "\(profileID.uuidString.lowercased())::\(threadID)"
    }
}

struct PendingEnvironmentThreadSelection: Equatable, Sendable {
    var profileID: UUID
    var projectID: String
    var threadID: String?
}
