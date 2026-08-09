import Foundation

struct T3ProjectEntriesResult: Codable, Equatable, Sendable {
    var entries: [T3ProjectEntry]
    var truncated: Bool
}

struct T3ProjectEntry: Codable, Equatable, Sendable {
    var path: String
    var kind: String
}

struct T3ProjectReadFileResult: Codable, Equatable, Sendable {
    var relativePath: String
    var contents: String
    var byteLength: Int
    var truncated: Bool
}

struct T3ProjectWriteFileResult: Codable, Equatable, Sendable {
    var relativePath: String
}

struct T3VCSListRefsResult: Codable, Equatable, Sendable {
    var refs: [T3VCSRef]
    var isRepo: Bool
    var hasPrimaryRemote: Bool
    var nextCursor: Int?
    var totalCount: Int
}

struct T3VCSRef: Codable, Equatable, Sendable {
    var name: String
    var isRemote: Bool?
    var remoteName: String?
    var current: Bool
    var isDefault: Bool
    var worktreePath: String?
}

struct T3VCSStatusResult: Codable, Equatable, Sendable {
    var isRepo: Bool
    var refName: String?
}

struct T3VCSCreateWorktreeResult: Codable, Equatable, Sendable {
    var worktree: T3VCSWorktree
}

struct T3VCSWorktree: Codable, Equatable, Sendable {
    var path: String
    var refName: String
}

struct T3ReviewDiffPreviewResult: Codable, Equatable, Sendable {
    var cwd: String
    var generatedAt: String
    var sources: [T3ReviewDiffSource]
}

struct T3ReviewDiffSource: Codable, Equatable, Sendable {
    var id: String
    var kind: String
    var title: String
    var baseRef: String?
    var headRef: String?
    var diff: String
    var diffHash: String
    var truncated: Bool
}

struct T3TerminalSnapshot: Codable, Equatable, Sendable {
    var threadId: String
    var terminalId: String
    var cwd: String
    var worktreePath: String?
    var status: String
    var pid: Int?
    var history: String
    var exitCode: Int?
    var exitSignal: Int?
    var label: String
    var updatedAt: String
    var sequence: Int?

    var isRunning: Bool {
        status == "starting" || status == "running"
    }
}

enum T3TerminalAttachEvent: Equatable, Sendable {
    case snapshot(T3TerminalSnapshot)
    case output(terminalID: String, sequence: Int?, data: String)
    case exited(terminalID: String, sequence: Int?, exitCode: Int?)
    case closed(terminalID: String, sequence: Int?)
    case error(terminalID: String, sequence: Int?, message: String)
    case cleared(terminalID: String, sequence: Int?)
    case restarted(T3TerminalSnapshot)
    case activity(terminalID: String, sequence: Int?, label: String)

    init(json: JSONValue) throws {
        guard case .object(let object) = json,
            let type = object["type"]?.stringValue
        else {
            throw T3RPCError.incompatibleResponse
        }
        if type == "snapshot" || type == "started" || type == "restarted" {
            guard let value = object["snapshot"] else {
                throw T3RPCError.incompatibleResponse
            }
            let snapshot = try value.decode(T3TerminalSnapshot.self)
            self = type == "restarted" ? .restarted(snapshot) : .snapshot(snapshot)
            return
        }
        guard let terminalID = object["terminalId"]?.stringValue else {
            throw T3RPCError.incompatibleResponse
        }
        let sequence = object["sequence"]?.intValue
        switch type {
        case "output":
            guard let data = object["data"]?.stringValue else {
                throw T3RPCError.incompatibleResponse
            }
            self = .output(terminalID: terminalID, sequence: sequence, data: data)
        case "exited":
            self = .exited(
                terminalID: terminalID,
                sequence: sequence,
                exitCode: object["exitCode"]?.intValue
            )
        case "closed":
            self = .closed(terminalID: terminalID, sequence: sequence)
        case "error":
            guard let message = object["message"]?.stringValue else {
                throw T3RPCError.incompatibleResponse
            }
            self = .error(terminalID: terminalID, sequence: sequence, message: message)
        case "cleared":
            self = .cleared(terminalID: terminalID, sequence: sequence)
        case "activity":
            guard let label = object["label"]?.stringValue else {
                throw T3RPCError.incompatibleResponse
            }
            self = .activity(terminalID: terminalID, sequence: sequence, label: label)
        default:
            throw T3RPCError.incompatibleResponse
        }
    }
}
