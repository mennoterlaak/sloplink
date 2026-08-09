import Foundation
import Testing

@testable import SlopLink

@Suite(.serialized)
struct T3PairingServiceTests {
    @Test func pairingInputAcceptsCodesAndSecureLinks() throws {
        #expect(formattedT3PairingToken(" 23-45 6789abcd ") == "23456789ABCD")
        #expect(formattedT3PairingToken("10io") == "")

        let direct = try #require(
            t3PairingLink(
                from: "https://environment.example.test/pair#token=abcdefghjklm"
            )
        )
        #expect(direct.baseURL == URL(string: "https://environment.example.test"))
        #expect(direct.token == "ABCDEFGHJKLM")

        let hosted = try #require(
            t3PairingLink(
                from: "https://app.t3.codes/pair?host=desktop.example.test%3A44342#token=23456789ABCD"
            )
        )
        #expect(hosted.baseURL == URL(string: "https://desktop.example.test:44342"))
        #expect(hosted.token == "23456789ABCD")

        #expect(
            t3PairingLink(
                from: "https://app.t3.codes/pair?host=http%3A%2F%2Fremote.example.test#token=23456789ABCD"
            ) == nil
        )
        #expect(t3PairingLink(from: String(repeating: "x", count: 4_097)) == nil)
    }

    @Test func pairingExchangesTokenAndPersistsBearerCredential() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [T3PairingURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let store = InMemoryProfileStore()
        let requests = T3PairingRequestLog()
        let environmentID = "env-studio"
        let now = Date(timeIntervalSince1970: 2_000_000_000)

        T3PairingURLProtocol.handler = { request in
            switch await requests.append(request) {
            case 1:
                #expect(request.httpMethod == "GET")
                #expect(
                    request.url?.absoluteString
                        == "https://environment.example.test/.well-known/t3/environment"
                )
                return try Self.response(
                    for: request,
                    body: [
                        "environmentId": environmentID,
                        "label": "Studio",
                        "capabilities": [
                            "threadSettlement": true,
                            "threadSnooze": true,
                        ],
                    ]
                )
            case 2:
                #expect(request.httpMethod == "POST")
                #expect(
                    request.url?.absoluteString
                        == "https://environment.example.test/oauth/token"
                )
                #expect(
                    request.value(forHTTPHeaderField: "Content-Type")
                        == "application/x-www-form-urlencoded"
                )
                let form = try Self.formValues(in: request)
                #expect(form["subject_token"] == "23456789ABCD")
                #expect(form["scope"] == T3PairingService.requestedScopes.joined(separator: " "))
                #expect(form["client_label"] == "SlopLink iPad")
                return try Self.response(
                    for: request,
                    body: [
                        "access_token": "t3-bearer-token",
                        "issued_token_type": "urn:ietf:params:oauth:token-type:access_token",
                        "token_type": "Bearer",
                        "expires_in": 2_592_000,
                        "scope": T3PairingService.requestedScopes.joined(separator: " "),
                    ]
                )
            default:
                throw URLError(.badServerResponse)
            }
        }
        defer { T3PairingURLProtocol.handler = nil }

        let profile = HostProfile(
            name: "",
            baseURL: URL(string: "https://environment.example.test/pair")!
        )
        let service = T3PairingService(
            profileStore: store,
            session: session,
            now: { now }
        )

        let paired = try await service.claimAndComplete(
            profile: profile,
            confirmationCode: "23456789abcd"
        )

        #expect(paired.name == "Studio")
        #expect(paired.baseURL == URL(string: "https://environment.example.test"))
        #expect(paired.t3EnvironmentID == environmentID)
        #expect(paired.capabilities.supportsTerminal)
        #expect(paired.capabilities.supportsFiles)
        #expect(paired.capabilities.supportsThreadSettlement == true)
        #expect(paired.capabilities.supportsThreadSnooze == true)

        let credential = try #require(await store.credential(for: profile.id))
        #expect(credential.accessToken == "t3-bearer-token")
        #expect(credential.expiresAt == now.addingTimeInterval(2_592_000))
        #expect(await requests.count == 2)
    }

    @Test func pairingPreservesAnExplicitEnvironmentName() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [T3PairingURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let requests = T3PairingRequestLog()

        T3PairingURLProtocol.handler = { request in
            if await requests.append(request) == 1 {
                return try Self.response(
                    for: request,
                    body: ["environmentId": "env-lab", "label": "Lab"]
                )
            }
            return try Self.response(
                for: request,
                body: [
                    "access_token": "t3-bearer-token",
                    "issued_token_type": "urn:ietf:params:oauth:token-type:access_token",
                    "token_type": "Bearer",
                    "expires_in": 2_592_000,
                    "scope": T3PairingService.requestedScopes.joined(separator: " "),
                ]
            )
        }
        defer { T3PairingURLProtocol.handler = nil }

        let service = T3PairingService(
            profileStore: InMemoryProfileStore(),
            session: session
        )
        let paired = try await service.claimAndComplete(
            profile: HostProfile(
                name: "  Studio iMac  ",
                baseURL: URL(string: "https://environment.example.test")!
            ),
            confirmationCode: "23456789ABCD"
        )

        #expect(paired.name == "Studio iMac")
    }

    @Test func pairingRejectsInvalidTokensBeforeNetworking() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [T3PairingURLProtocol.self]
        let session = URLSession(configuration: configuration)
        T3PairingURLProtocol.handler = { request in
            Issue.record("Invalid token unexpectedly reached \(request.url?.path ?? "")")
            throw URLError(.badURL)
        }
        defer { T3PairingURLProtocol.handler = nil }

        let service = T3PairingService(
            profileStore: InMemoryProfileStore(),
            session: session
        )

        do {
            _ = try await service.claimAndComplete(
                profile: HostProfile(
                    name: "T3",
                    baseURL: URL(string: "https://environment.example.test")!
                ),
                confirmationCode: "1234567890IO"
            )
            Issue.record("Expected the invalid token to be rejected")
        } catch T3PairingError.invalidCode {
            // Expected: 0, 1, I, and O are absent from T3's token alphabet.
        } catch {
            Issue.record("Expected T3PairingError.invalidCode, received \(error)")
        }
    }

    private static func formValues(in request: URLRequest) throws -> [String: String] {
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        let items = try #require(URLComponents(string: "https://form.invalid/?\(body)")?.queryItems)
        return Dictionary(
            uniqueKeysWithValues: items.compactMap { item in
                item.value.map { (item.name, $0) }
            }
        )
    }

    private static func response(
        for request: URLRequest,
        body: [String: Any]
    ) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let response = try #require(
            HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )
        )
        return (response, try JSONSerialization.data(withJSONObject: body))
    }
}

private actor T3PairingRequestLog {
    private var requests: [URLRequest] = []

    var count: Int { requests.count }

    func append(_ request: URLRequest) -> Int {
        requests.append(request)
        return requests.count
    }
}

private final class T3PairingURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) async throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        let client = client
        let request = request
        Task {
            do {
                var materializedRequest = request
                if materializedRequest.httpBody == nil,
                    let stream = materializedRequest.httpBodyStream
                {
                    materializedRequest.httpBody = try Self.read(stream)
                }
                let (response, data) = try await handler(materializedRequest)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) throws -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
