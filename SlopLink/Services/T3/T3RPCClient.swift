import Foundation

enum T3RPCError: LocalizedError, Equatable, Sendable {
    case invalidEndpoint
    case authorizationRequired(String?)
    case ticketRejected(Int)
    case incompatibleResponse
    case disconnected
    case timedOut
    case cancelled
    case remote(String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            String(localized: "The T3 WebSocket endpoint is invalid.")
        case .authorizationRequired(let message):
            message
                ?? String(
                    localized: "Pair this iPad again to grant the standard T3 client permissions."
                )
        case .ticketRejected(let statusCode):
            String(localized: "T3 rejected the WebSocket ticket request (HTTP \(statusCode)).")
        case .incompatibleResponse:
            String(localized: "T3 returned an incompatible RPC response.")
        case .disconnected:
            String(localized: "The T3 RPC connection closed.")
        case .timedOut:
            String(localized: "The T3 RPC request timed out.")
        case .cancelled:
            String(localized: "The T3 RPC request was cancelled.")
        case .remote(let message):
            message
        }
    }
}

protocol T3RPCServicing: Sendable {
    func connect(baseURL: URL, bearerToken: String) async throws
    func disconnect() async
    func request(tag: String, payload: JSONValue) async throws -> JSONValue
    func subscribe(
        tag: String,
        payload: JSONValue,
        onValue: @escaping @Sendable (JSONValue) async -> Void,
        onTermination: @escaping @Sendable (T3RPCError?) async -> Void
    ) async throws -> Int
    func cancelSubscription(_ requestID: Int) async
}

private struct T3WebSocketTicket: Decodable, Sendable {
    var ticket: String
    var expiresAt: String
}

private enum T3PendingRPCCall {
    case unary(CheckedContinuation<JSONValue, any Error>)
    case stream(
        onValue: @Sendable (JSONValue) async -> Void,
        onTermination: @Sendable (T3RPCError?) async -> Void
    )
}

private struct T3RPCConnectionTarget: Equatable, Sendable {
    var baseURL: URL
    var bearerToken: String
}

private struct T3RPCConnectionAttempt {
    var id: UUID
    var target: T3RPCConnectionTarget
    var task: Task<String, any Error>
}

/// Minimal Effect RPC client for the authenticated T3 environment socket.
///
/// T3 sends one JSON envelope per WebSocket frame. This is deliberately kept
/// separate from the HTTP transport: only the T3 WebSocket adapter needs
/// to know about Effect's Request/Chunk/Ack/Exit vocabulary.
actor T3RPCClient: T3RPCServicing {
    static let maximumMessageBytes = 4 * 1_024 * 1_024

    private let transport: T3HTTPTransport
    private let webSocketTaskFactory: @Sendable (URLRequest) -> any T3WebSocketTasking
    private let requestTimeout: Duration
    private let heartbeatInterval: Duration?
    private let decoder = JSONDecoder()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private var socket: (any T3WebSocketTasking)?
    private var socketID: UUID?
    private var connectedBaseURL: URL?
    private var connectedBearerToken: String?
    private var connectionAttempt: T3RPCConnectionAttempt?
    private var receiveTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var awaitingPong = false
    private var nextRequestID = 0
    private var pending: [Int: T3PendingRPCCall] = [:]
    private var timeoutTasks: [Int: Task<Void, Never>] = [:]
    private var streamDeliveryTails: [Int: Task<Void, Never>] = [:]

    init(
        session: URLSession = .shared,
        requestTimeout: Duration = .seconds(30),
        heartbeatInterval: Duration? = .seconds(5)
    ) {
        transport = { request in try await session.data(for: request) }
        webSocketTaskFactory = { request in session.webSocketTask(with: request) }
        self.requestTimeout = requestTimeout
        self.heartbeatInterval = heartbeatInterval
    }

    init(
        transport: @escaping T3HTTPTransport,
        webSocketTaskFactory: @escaping @Sendable (URLRequest) -> any T3WebSocketTasking = {
            URLSession.shared.webSocketTask(with: $0)
        },
        requestTimeout: Duration = .seconds(30),
        heartbeatInterval: Duration? = .seconds(5)
    ) {
        self.transport = transport
        self.webSocketTaskFactory = webSocketTaskFactory
        self.requestTimeout = requestTimeout
        self.heartbeatInterval = heartbeatInterval
    }

    func connect(baseURL: URL, bearerToken: String) async throws {
        let target = T3RPCConnectionTarget(
            baseURL: baseURL,
            bearerToken: bearerToken
        )
        if socket != nil,
            connectedBaseURL == baseURL,
            connectedBearerToken == bearerToken
        {
            return
        }
        guard baseURL.scheme?.lowercased() == "https",
            baseURL.host?.isEmpty == false,
            !bearerToken.isEmpty
        else {
            throw T3RPCError.invalidEndpoint
        }

        let attempt: T3RPCConnectionAttempt
        if let inFlight = connectionAttempt, inFlight.target == target {
            attempt = inFlight
        } else {
            await closeCurrentConnection(error: .disconnected, closeCode: .goingAway)
            let attemptID = UUID()
            let ticketTask = Task { [weak self] in
                guard let self else { throw T3RPCError.cancelled }
                return try await self.issueTicket(
                    baseURL: baseURL,
                    bearerToken: bearerToken
                )
            }
            attempt = T3RPCConnectionAttempt(
                id: attemptID,
                target: target,
                task: ticketTask
            )
            connectionAttempt = attempt
        }

        let ticket: String
        do {
            ticket = try await attempt.task.value
            try Task.checkCancellation()
        } catch is CancellationError where Task.isCancelled {
            // This caller may be only one of several waiters sharing the
            // ticket task. Its cancellation must not invalidate the attempt
            // for the remaining waiters.
            throw T3RPCError.cancelled
        } catch {
            if connectionAttempt?.id == attempt.id {
                connectionAttempt = nil
            }
            throw error
        }
        if socket != nil,
            connectedBaseURL == baseURL,
            connectedBearerToken == bearerToken
        {
            return
        }
        guard connectionAttempt?.id == attempt.id,
            connectionAttempt?.target == target
        else {
            throw T3RPCError.cancelled
        }
        let socketURL = try webSocketURL(baseURL: baseURL, ticket: ticket)
        var request = URLRequest(url: socketURL)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")

        let openedSocket = webSocketTaskFactory(request)
        openedSocket.maximumMessageSize = Self.maximumMessageBytes
        let openedSocketID = UUID()
        socket = openedSocket
        socketID = openedSocketID
        connectedBaseURL = baseURL
        connectedBearerToken = bearerToken
        connectionAttempt = nil
        awaitingPong = false
        openedSocket.resume()

        receiveTask = Task { [weak self] in
            await self?.receiveLoop(socket: openedSocket, socketID: openedSocketID)
        }
        if let heartbeatInterval {
            heartbeatTask = Task { [weak self] in
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: heartbeatInterval)
                    } catch {
                        return
                    }
                    await self?.sendHeartbeat(socketID: openedSocketID)
                }
            }
        }
    }

    func disconnect() async {
        await closeCurrentConnection(error: .disconnected, closeCode: .goingAway)
    }

    func request(tag: String, payload: JSONValue) async throws -> JSONValue {
        guard socket != nil else { throw T3RPCError.disconnected }
        try Task.checkCancellation()
        let requestID = allocateRequestID()
        let timeout = requestTimeout
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[requestID] = .unary(continuation)
                timeoutTasks[requestID] = Task { [weak self] in
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    await self?.timeOut(requestID: requestID)
                }
                Task { [weak self] in
                    await self?.sendRequest(requestID: requestID, tag: tag, payload: payload)
                }
            }
        } onCancel: {
            Task { [weak self] in
                await self?.cancelRequest(requestID: requestID)
            }
        }
    }

    func subscribe(
        tag: String,
        payload: JSONValue,
        onValue: @escaping @Sendable (JSONValue) async -> Void,
        onTermination: @escaping @Sendable (T3RPCError?) async -> Void
    ) async throws -> Int {
        guard socket != nil else { throw T3RPCError.disconnected }
        try Task.checkCancellation()
        let requestID = allocateRequestID()
        pending[requestID] = .stream(
            onValue: onValue,
            onTermination: onTermination
        )
        do {
            try await send(requestEnvelope(id: requestID, tag: tag, payload: payload))
            return requestID
        } catch {
            pending.removeValue(forKey: requestID)
            throw error
        }
    }

    func cancelSubscription(_ requestID: Int) async {
        guard case .stream(_, let onTermination) = pending.removeValue(forKey: requestID) else {
            return
        }
        try? await send(
            .object([
                "_tag": .string("Interrupt"),
                "requestId": .number(Double(requestID)),
            ]))
        streamDeliveryTails.removeValue(forKey: requestID)?.cancel()
        await onTermination(nil)
    }

    private func issueTicket(baseURL: URL, bearerToken: String) async throws -> String {
        var url = baseURL
        url.appendPathComponent("api")
        url.appendPathComponent("auth")
        url.appendPathComponent("websocket-ticket")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")

        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else {
            throw T3RPCError.incompatibleResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw T3RPCError.authorizationRequired(nil)
            }
            throw T3RPCError.ticketRejected(http.statusCode)
        }
        guard data.count <= 64 * 1_024,
            let decoded = try? decoder.decode(T3WebSocketTicket.self, from: data)
        else {
            throw T3RPCError.incompatibleResponse
        }
        let ticket = decoded.ticket.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ticket.isEmpty, ticket.utf8.count <= 4_096, !decoded.expiresAt.isEmpty else {
            throw T3RPCError.incompatibleResponse
        }
        return ticket
    }

    private func webSocketURL(baseURL: URL, ticket: String) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw T3RPCError.invalidEndpoint
        }
        components.scheme = "wss"
        components.path = "/ws"
        components.queryItems = [URLQueryItem(name: "wsTicket", value: ticket)]
        components.fragment = nil
        guard let url = components.url else { throw T3RPCError.invalidEndpoint }
        return url
    }

    private func allocateRequestID() -> Int {
        let allocated = nextRequestID
        nextRequestID = nextRequestID == Int.max ? 0 : nextRequestID + 1
        return allocated
    }

    private func requestEnvelope(id: Int, tag: String, payload: JSONValue) -> JSONValue {
        .object([
            "_tag": .string("Request"),
            "id": .number(Double(id)),
            "tag": .string(tag),
            "payload": payload,
            "headers": .array([]),
        ])
    }

    private func sendRequest(requestID: Int, tag: String, payload: JSONValue) async {
        guard case .unary = pending[requestID] else { return }
        do {
            try await send(requestEnvelope(id: requestID, tag: tag, payload: payload))
        } catch let error as T3RPCError {
            await finish(requestID: requestID, result: .failure(error))
        } catch {
            await finish(requestID: requestID, result: .failure(.disconnected))
        }
    }

    private func receiveLoop(
        socket openedSocket: any T3WebSocketTasking,
        socketID openedSocketID: UUID
    ) async {
        while !Task.isCancelled {
            do {
                let message = try await openedSocket.receive()
                guard socketID == openedSocketID else { return }
                try await handle(message, socketID: openedSocketID)
            } catch is CancellationError {
                return
            } catch {
                guard socketID == openedSocketID else { return }
                await closeCurrentConnection(error: .disconnected, closeCode: .abnormalClosure)
                return
            }
        }
    }

    private func handle(
        _ message: URLSessionWebSocketTask.Message,
        socketID openedSocketID: UUID
    ) async throws {
        let data: Data
        switch message {
        case .string(let text):
            guard text.utf8.count <= Self.maximumMessageBytes else {
                throw T3RPCError.incompatibleResponse
            }
            data = Data(text.utf8)
        case .data(let binary):
            guard binary.count <= Self.maximumMessageBytes else {
                throw T3RPCError.incompatibleResponse
            }
            data = binary
        @unknown default:
            throw T3RPCError.incompatibleResponse
        }

        let decoded = try decoder.decode(JSONValue.self, from: data)
        guard case .object(let envelope) = decoded,
            let tag = envelope["_tag"]?.stringValue
        else {
            throw T3RPCError.incompatibleResponse
        }
        switch tag {
        case "Ping":
            try await send(.object(["_tag": .string("Pong")]), socketID: openedSocketID)
        case "Pong":
            awaitingPong = false
        case "Ack":
            break
        case "Chunk":
            guard let requestID = rpcRequestID(envelope["requestId"]),
                case .array(let values)? = envelope["values"]
            else {
                throw T3RPCError.incompatibleResponse
            }
            guard case .stream(let onValue, _) = pending[requestID] else { return }
            let previousDelivery = streamDeliveryTails[requestID]
            streamDeliveryTails[requestID] = Task {
                if let previousDelivery { await previousDelivery.value }
                guard !Task.isCancelled else { return }
                for value in values {
                    guard !Task.isCancelled else { return }
                    await onValue(value)
                }
            }
            try await send(
                .object([
                    "_tag": .string("Ack"),
                    "requestId": .number(Double(requestID)),
                ]), socketID: openedSocketID)
        case "Exit":
            guard let requestID = rpcRequestID(envelope["requestId"]),
                case .object(let exit)? = envelope["exit"],
                let exitTag = exit["_tag"]?.stringValue
            else {
                throw T3RPCError.incompatibleResponse
            }
            if exitTag == "Success" {
                await finish(
                    requestID: requestID,
                    result: .success(exit["value"] ?? .null)
                )
            } else if exitTag == "Failure" {
                await finish(
                    requestID: requestID,
                    result: .failure(Self.failure(from: exit["cause"]))
                )
            } else {
                await finish(requestID: requestID, result: .failure(.incompatibleResponse))
            }
        case "Defect":
            let error = T3RPCError.remote(
                Self.message(in: envelope["defect"])
                    ?? String(localized: "T3 closed the RPC connection after an internal error.")
            )
            await closeCurrentConnection(error: error, closeCode: .internalServerError)
        default:
            // Effect may add connection-level control messages. Unknown
            // envelopes do not invalidate otherwise well-formed RPC traffic.
            break
        }
    }

    private func sendHeartbeat(socketID openedSocketID: UUID) async {
        guard socketID == openedSocketID else { return }
        guard !awaitingPong else {
            await closeCurrentConnection(error: .timedOut, closeCode: .goingAway)
            return
        }
        do {
            awaitingPong = true
            try await send(.object(["_tag": .string("Ping")]), socketID: openedSocketID)
        } catch {
            await closeCurrentConnection(error: .disconnected, closeCode: .abnormalClosure)
        }
    }

    private func send(_ envelope: JSONValue, socketID expectedSocketID: UUID? = nil) async throws {
        guard let socket,
            let activeSocketID = socketID,
            expectedSocketID == nil || expectedSocketID == activeSocketID
        else {
            throw T3RPCError.disconnected
        }
        let data = try encoder.encode(envelope)
        guard data.count <= Self.maximumMessageBytes else {
            throw T3RPCError.incompatibleResponse
        }
        do {
            try await socket.send(.string(String(decoding: data, as: UTF8.self)))
        } catch {
            await closeCurrentConnection(error: .disconnected, closeCode: .abnormalClosure)
            throw T3RPCError.disconnected
        }
    }

    private func finish(
        requestID: Int,
        result: Result<JSONValue, T3RPCError>
    ) async {
        timeoutTasks.removeValue(forKey: requestID)?.cancel()
        guard let call = pending.removeValue(forKey: requestID) else { return }
        switch call {
        case .unary(let continuation):
            switch result {
            case .success(let value): continuation.resume(returning: value)
            case .failure(let error): continuation.resume(throwing: error)
            }
        case .stream(_, let onTermination):
            let deliveryTail = streamDeliveryTails.removeValue(forKey: requestID)
            switch result {
            case .success:
                Task {
                    if let deliveryTail { await deliveryTail.value }
                    await onTermination(nil)
                }
            case .failure(let error):
                Task {
                    if let deliveryTail { await deliveryTail.value }
                    await onTermination(error)
                }
            }
        }
    }

    private func timeOut(requestID: Int) async {
        guard pending[requestID] != nil else { return }
        try? await send(
            .object([
                "_tag": .string("Interrupt"),
                "requestId": .number(Double(requestID)),
            ]))
        await finish(requestID: requestID, result: .failure(.timedOut))
    }

    private func cancelRequest(requestID: Int) async {
        guard pending[requestID] != nil else { return }
        try? await send(
            .object([
                "_tag": .string("Interrupt"),
                "requestId": .number(Double(requestID)),
            ]))
        await finish(requestID: requestID, result: .failure(.cancelled))
    }

    private func closeCurrentConnection(
        error: T3RPCError,
        closeCode: URLSessionWebSocketTask.CloseCode
    ) async {
        let closingSocket = socket
        socket = nil
        socketID = nil
        connectedBaseURL = nil
        connectedBearerToken = nil
        connectionAttempt?.task.cancel()
        connectionAttempt = nil
        awaitingPong = false
        receiveTask?.cancel()
        receiveTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        closingSocket?.cancel(with: closeCode, reason: nil)

        let calls = pending
        pending.removeAll()
        timeoutTasks.values.forEach { $0.cancel() }
        timeoutTasks.removeAll()
        streamDeliveryTails.values.forEach { $0.cancel() }
        streamDeliveryTails.removeAll()
        for call in calls.values {
            switch call {
            case .unary(let continuation):
                continuation.resume(throwing: error)
            case .stream(_, let onTermination):
                await onTermination(error)
            }
        }
    }

    private func rpcRequestID(_ value: JSONValue?) -> Int? {
        switch value {
        case .number(let number): Int(exactly: number)
        case .string(let string): Int(string)
        default: nil
        }
    }

    private static func failure(from cause: JSONValue?) -> T3RPCError {
        if containsAuthorizationFailure(cause) {
            return .authorizationRequired(message(in: cause))
        }
        return .remote(
            message(in: cause)
                ?? String(localized: "T3 rejected the RPC request.")
        )
    }

    private static func containsAuthorizationFailure(_ value: JSONValue?) -> Bool {
        switch value {
        case .object(let object):
            if object["_tag"]?.stringValue == "EnvironmentAuthorizationError" {
                return true
            }
            return object.values.contains { containsAuthorizationFailure($0) }
        case .array(let values):
            return values.contains { containsAuthorizationFailure($0) }
        default:
            return false
        }
    }

    private static func message(in value: JSONValue?) -> String? {
        switch value {
        case .string(let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .object(let object):
            if let direct = object["message"]?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !direct.isEmpty
            {
                return direct
            }
            for key in ["error", "defect", "cause"] {
                if let nested = message(in: object[key]) { return nested }
            }
            return nil
        case .array(let values):
            return values.lazy.compactMap { message(in: $0) }.first
        default:
            return nil
        }
    }
}
