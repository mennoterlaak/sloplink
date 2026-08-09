import Foundation
import Network

enum T3ConnectionRecoveryAction: Equatable, Sendable {
    case reconnect
    case pair

    static func forError(_ error: any Error) -> Self {
        if let sessionError = error as? T3SessionError,
            sessionError == .notPaired || sessionError == .environmentMismatch
        {
            return .pair
        }
        if let pairingError = error as? T3PairingError {
            switch pairingError {
            case .insecureURL, .invalidCode, .rejected, .malformedResponse:
                return .pair
            case .temporarilyUnavailable:
                return .reconnect
            }
        }
        return .reconnect
    }
}

enum T3ConnectionPhase: Equatable, Sendable {
    case disconnected
    case offline
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case backoff(attempt: Int, retryAt: Date)
    case blocked(message: String, recovery: T3ConnectionRecoveryAction)
    case failed(message: String, recovery: T3ConnectionRecoveryAction = .reconnect)

    var isOnline: Bool {
        if case .connected = self { return true }
        return false
    }

    var recoveryAction: T3ConnectionRecoveryAction {
        switch self {
        case .blocked(_, let recovery), .failed(_, let recovery): recovery
        default: .reconnect
        }
    }

    var failureMessage: String? {
        switch self {
        case .blocked(let message, _), .failed(let message, _): message
        default: nil
        }
    }
}

enum T3SessionError: LocalizedError, Sendable, Equatable {
    case invalidEndpoint
    case notPaired
    case notConnected
    case environmentMismatch
    case cancelled
    case protocolFailure(String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            String(localized: "The T3 Code environment URL is invalid.")
        case .notPaired:
            String(localized: "Pair this iPad with T3 Code before connecting.")
        case .notConnected:
            String(localized: "T3 Code is not connected.")
        case .environmentMismatch:
            String(localized: "This endpoint belongs to a different T3 Code environment.")
        case .cancelled:
            String(localized: "The request was cancelled.")
        case .protocolFailure(let message):
            message
        }
    }
}

protocol T3SessionServicing: Sendable {
    func connect(to profile: HostProfile, credential: PairingCredential) async throws
    func disconnect() async
    func disconnect(ifConnectedTo profileID: UUID) async
    func restartConnection(ifConnectedTo profileID: UUID) async
    func perform(_ command: T3WorkspaceCommand) async throws -> JSONValue
    func eventStream() async -> AsyncStream<SequencedT3WorkspaceEvent>
    func connectionStream() async -> AsyncStream<T3ConnectionPhase>
    func acknowledge(sequence: Int) async
    func adoptSnapshot(sequence: Int) async
    func restoreCheckpoint(sequence: Int?, profileID: UUID) async
    func setNetworkAvailable(_ available: Bool) async
    func setApplicationActive(_ active: Bool) async
    func retryNow() async
}

extension T3SessionServicing {
    func disconnect(ifConnectedTo profileID: UUID) async { await disconnect() }

    func restartConnection(ifConnectedTo profileID: UUID) async {
        await disconnect(ifConnectedTo: profileID)
    }

    func restoreCheckpoint(sequence: Int?, profileID: UUID) async {}
    func setNetworkAvailable(_ available: Bool) async {}
    func setApplicationActive(_ active: Bool) async {}
    func retryNow() async {}
}

protocol NetworkPathObserving: Sendable {
    func updates() -> AsyncStream<Bool>
}

protocol T3WebSocketTasking: AnyObject, Sendable {
    var closeCode: URLSessionWebSocketTask.CloseCode { get }
    var maximumMessageSize: Int { get set }

    func resume()
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func receive() async throws -> URLSessionWebSocketTask.Message
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
}

extension URLSessionWebSocketTask: T3WebSocketTasking {}

final class SystemNetworkPathObserver: NetworkPathObserving, @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: SlopLinkConfiguration.service("network-path"))

    func updates() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            monitor.pathUpdateHandler = { path in
                continuation.yield(path.status == .satisfied)
            }
            continuation.onTermination = { [weak self] _ in self?.monitor.cancel() }
            monitor.start(queue: queue)
        }
    }
}
