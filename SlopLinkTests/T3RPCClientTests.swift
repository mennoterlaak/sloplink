import Foundation
import Testing

@testable import SlopLink

struct T3RPCClientTests {
    @Test func mintsBearerTicketAndCompletesUnaryEffectRequest() async throws {
        let socket = T3RPCTestSocket()
        let factory = T3RPCTestFactory(socket: socket)
        let requests = T3RPCHTTPRequests()
        let client = T3RPCClient(
            transport: { request in
                requests.append(request)
                return Self.response(
                    request,
                    json: #"{"ticket":"one-use ticket","expiresAt":"2026-07-31T12:00:00Z"}"#
                )
            },
            webSocketTaskFactory: { factory.make(for: $0) },
            requestTimeout: .seconds(2),
            heartbeatInterval: nil
        )

        try await client.connect(
            baseURL: URL(string: "https://environment.example.test")!,
            bearerToken: "secret-bearer"
        )
        let response = Task {
            try await client.request(
                tag: "server.probe",
                payload: .object([:])
            )
        }
        let requestEnvelope = try await socket.waitForSentEnvelope(tag: "Request")
        let requestID = try #require(requestEnvelope["id"]?.intValue)
        #expect(requestEnvelope["tag"]?.stringValue == "server.probe")
        #expect(requestEnvelope["headers"] == .array([]))

        try socket.deliver(
            .object([
                "_tag": .string("Exit"),
                "requestId": .number(Double(requestID)),
                "exit": .object([
                    "_tag": .string("Success"),
                    "value": .object(["ok": .bool(true)]),
                ]),
            ]))
        #expect(try await response.value == .object(["ok": .bool(true)]))

        let ticketRequest = try #require(requests.snapshot().first)
        #expect(ticketRequest.httpMethod == "POST")
        #expect(ticketRequest.url?.path == "/api/auth/websocket-ticket")
        #expect(
            ticketRequest.value(forHTTPHeaderField: "Authorization")
                == "Bearer secret-bearer"
        )
        let socketRequest = try #require(factory.request())
        #expect(socketRequest.url?.scheme == "wss")
        #expect(socketRequest.url?.path == "/ws")
        #expect(
            URLComponents(url: socketRequest.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "wsTicket" })?.value
                == "one-use ticket"
        )
        #expect(socketRequest.value(forHTTPHeaderField: "Authorization") == nil)
        await client.disconnect()
    }

    @Test func acknowledgesEachStreamChunkAndInterruptsCancellation() async throws {
        let socket = T3RPCTestSocket()
        let factory = T3RPCTestFactory(socket: socket)
        let values = T3RPCValueRecorder()
        let client = T3RPCClient(
            transport: { request in
                Self.response(
                    request,
                    json: #"{"ticket":"stream-ticket","expiresAt":"2026-07-31T12:00:00Z"}"#
                )
            },
            webSocketTaskFactory: { factory.make(for: $0) },
            requestTimeout: .seconds(2),
            heartbeatInterval: nil
        )
        try await client.connect(
            baseURL: URL(string: "https://environment.example.test")!,
            bearerToken: "token"
        )
        let subscriptionID = try await client.subscribe(
            tag: "terminal.attach",
            payload: .object([
                "threadId": .string("thread-1"),
                "terminalId": .string("term-1"),
            ]),
            onValue: { value in values.append(value) },
            onTermination: { _ in }
        )
        _ = try await socket.waitForSentEnvelope(tag: "Request")

        try socket.deliver(
            .object([
                "_tag": .string("Chunk"),
                "requestId": .number(Double(subscriptionID)),
                "values": .array([
                    .object(["type": .string("output"), "data": .string("one")]),
                    .object(["type": .string("output"), "data": .string("two")]),
                ]),
            ]))
        let ack = try await socket.waitForSentEnvelope(tag: "Ack")
        #expect(ack["requestId"]?.intValue == subscriptionID)
        for _ in 0..<100 where values.snapshot().count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(values.snapshot().count == 2)

        await client.cancelSubscription(subscriptionID)
        let interrupt = try await socket.waitForSentEnvelope(tag: "Interrupt")
        #expect(interrupt["requestId"]?.intValue == subscriptionID)
        await client.disconnect()
    }

    @Test func mapsNestedEnvironmentAuthorizationFailure() async throws {
        let socket = T3RPCTestSocket()
        let factory = T3RPCTestFactory(socket: socket)
        let client = T3RPCClient(
            transport: { request in
                Self.response(
                    request,
                    json: #"{"ticket":"auth-ticket","expiresAt":"2026-07-31T12:00:00Z"}"#
                )
            },
            webSocketTaskFactory: { factory.make(for: $0) },
            requestTimeout: .seconds(2),
            heartbeatInterval: nil
        )
        try await client.connect(
            baseURL: URL(string: "https://environment.example.test")!,
            bearerToken: "token"
        )
        let response = Task {
            try await client.request(
                tag: "terminal.open",
                payload: .object([:])
            )
        }
        let request = try await socket.waitForSentEnvelope(tag: "Request")
        let requestID = try #require(request["id"]?.intValue)
        try socket.deliver(
            .object([
                "_tag": .string("Exit"),
                "requestId": .number(Double(requestID)),
                "exit": .object([
                    "_tag": .string("Failure"),
                    "cause": .array([
                        .object([
                            "_tag": .string("Fail"),
                            "error": .object([
                                "_tag": .string("EnvironmentAuthorizationError"),
                                "message": .string("Missing terminal permission"),
                                "requiredScope": .string("terminal:operate"),
                            ]),
                        ])
                    ]),
                ]),
            ]))
        do {
            _ = try await response.value
            Issue.record("Expected the scope failure")
        } catch let error as T3RPCError {
            #expect(error == .authorizationRequired("Missing terminal permission"))
        }
        await client.disconnect()
    }

    @Test func cancellingOneSharedConnectWaiterKeepsTheOtherAttemptAlive() async throws {
        let socket = T3RPCTestSocket()
        let factory = T3RPCTestFactory(socket: socket)
        let ticketGate = T3RPCTicketGate()
        let client = T3RPCClient(
            transport: { request in
                await ticketGate.respond(to: request)
            },
            webSocketTaskFactory: { factory.make(for: $0) },
            requestTimeout: .seconds(2),
            heartbeatInterval: nil
        )
        let endpoint = URL(string: "https://environment.example.test")!

        let cancelledWaiter = Task {
            try await client.connect(baseURL: endpoint, bearerToken: "token")
        }
        await ticketGate.waitUntilRequested()
        let survivingWaiter = Task {
            try await client.connect(baseURL: endpoint, bearerToken: "token")
        }
        cancelledWaiter.cancel()
        await ticketGate.release()

        do {
            try await cancelledWaiter.value
            Issue.record("Expected the first waiter to observe cancellation")
        } catch let error as T3RPCError {
            #expect(error == .cancelled)
        }
        try await survivingWaiter.value
        #expect(await ticketGate.requestCount() == 1)
        #expect(factory.makeCount() == 1)
        await client.disconnect()
    }

    private static func response(
        _ request: URLRequest,
        json: String,
        status: Int = 200
    ) -> (Data, URLResponse) {
        (
            Data(json.utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }
}

private final class T3RPCTestFactory: @unchecked Sendable {
    private let lock = NSLock()
    private let socket: T3RPCTestSocket
    private var capturedRequest: URLRequest?
    private var createdSocketCount = 0

    init(socket: T3RPCTestSocket) {
        self.socket = socket
    }

    func make(for request: URLRequest) -> any T3WebSocketTasking {
        lock.withLock {
            capturedRequest = request
            createdSocketCount += 1
        }
        return socket
    }

    func request() -> URLRequest? {
        lock.withLock { capturedRequest }
    }

    func makeCount() -> Int {
        lock.withLock { createdSocketCount }
    }
}

private actor T3RPCTicketGate {
    private var requestTotal = 0
    private var requestWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var isReleased = false

    func respond(to request: URLRequest) async -> (Data, URLResponse) {
        requestTotal += 1
        let waiters = requestWaiters
        requestWaiters.removeAll()
        waiters.forEach { $0.resume() }
        if !isReleased {
            await withCheckedContinuation { continuation in
                releaseWaiters.append(continuation)
            }
        }
        return (
            Data(#"{"ticket":"shared-ticket","expiresAt":"2026-07-31T12:00:00Z"}"#.utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }

    func waitUntilRequested() async {
        guard requestTotal == 0 else { return }
        await withCheckedContinuation { continuation in
            requestWaiters.append(continuation)
        }
    }

    func release() {
        isReleased = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    func requestCount() -> Int { requestTotal }
}

private final class T3RPCTestSocket: T3WebSocketTasking, @unchecked Sendable {
    private let lock = NSLock()
    private var storedCloseCode: URLSessionWebSocketTask.CloseCode = .invalid
    private var storedMaximumMessageSize = 1_048_576
    private var sent: [URLSessionWebSocketTask.Message] = []
    private var queued: [Result<URLSessionWebSocketTask.Message, any Error>] = []
    private var receivers: [CheckedContinuation<URLSessionWebSocketTask.Message, any Error>] = []

    var closeCode: URLSessionWebSocketTask.CloseCode {
        lock.withLock { storedCloseCode }
    }

    var maximumMessageSize: Int {
        get { lock.withLock { storedMaximumMessageSize } }
        set { lock.withLock { storedMaximumMessageSize = newValue } }
    }

    func resume() {}

    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        lock.withLock { sent.append(message) }
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if !queued.isEmpty {
                let result = queued.removeFirst()
                lock.unlock()
                continuation.resume(with: result)
            } else {
                receivers.append(continuation)
                lock.unlock()
            }
        }
    }

    func cancel(
        with closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let pendingReceivers: [CheckedContinuation<URLSessionWebSocketTask.Message, any Error>]
        lock.lock()
        storedCloseCode = closeCode
        pendingReceivers = receivers
        receivers.removeAll()
        lock.unlock()
        pendingReceivers.forEach { $0.resume(throwing: URLError(.cancelled)) }
    }

    func deliver(_ envelope: JSONValue) throws {
        let data = try JSONEncoder().encode(envelope)
        let message = URLSessionWebSocketTask.Message.string(
            String(decoding: data, as: UTF8.self)
        )
        lock.lock()
        if !receivers.isEmpty {
            let receiver = receivers.removeFirst()
            lock.unlock()
            receiver.resume(returning: message)
        } else {
            queued.append(.success(message))
            lock.unlock()
        }
    }

    func waitForSentEnvelope(
        tag: String,
        timeout: Duration = .seconds(2)
    ) async throws -> [String: JSONValue] {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            for message in sentSnapshot() {
                guard case .string(let text) = message,
                    let value = try? JSONDecoder().decode(
                        JSONValue.self,
                        from: Data(text.utf8)
                    ),
                    case .object(let object) = value,
                    object["_tag"]?.stringValue == tag
                else { continue }
                return object
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw T3RPCError.timedOut
    }

    private func sentSnapshot() -> [URLSessionWebSocketTask.Message] {
        lock.withLock { sent }
    }
}

private final class T3RPCHTTPRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    func append(_ request: URLRequest) {
        lock.withLock { requests.append(request) }
    }

    func snapshot() -> [URLRequest] {
        lock.withLock { requests }
    }
}

private final class T3RPCValueRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [JSONValue] = []

    func append(_ value: JSONValue) {
        lock.withLock { values.append(value) }
    }

    func snapshot() -> [JSONValue] {
        lock.withLock { values }
    }
}
