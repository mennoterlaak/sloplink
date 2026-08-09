import Foundation

struct T3PairingLink: Equatable, Sendable {
    var baseURL: URL
    var token: String
}

private let t3PairingTokenAlphabet = Set("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")

protocol T3PairingServicing: Sendable {
    func claimAndComplete(
        profile: HostProfile,
        confirmationCode: String
    ) async throws -> HostProfile

    func revoke(profile: HostProfile, credential: PairingCredential) async throws
}

enum T3PairingError: LocalizedError, Sendable {
    case invalidCode
    case insecureURL
    case rejected(String)
    case temporarilyUnavailable(String)
    case malformedResponse

    var errorDescription: String? {
        switch self {
        case .invalidCode:
            String(localized: "Enter the 12-character pairing code shown by T3 Code.")
        case .insecureURL:
            String(localized: "Pairing requires a private HTTPS T3 Code environment.")
        case .rejected(let message), .temporarilyUnavailable(let message):
            message
        case .malformedResponse:
            String(localized: "T3 Code returned an unreadable pairing response.")
        }
    }
}

/// Extracts the environment origin and token from the direct and hosted link
/// formats produced by T3 Code. Pairing links are deliberately bounded before
/// URL parsing because this helper also runs directly on pasted field content.
func t3PairingLink(from input: String) -> T3PairingLink? {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= 4_096,
        let components = URLComponents(string: trimmed),
        components.scheme?.lowercased() == "https",
        components.host?.isEmpty == false,
        let token = t3PairingToken(in: components)
    else {
        return nil
    }

    let hostedEnvironment = components.queryItems?
        .first(where: { $0.name == "host" })?
        .value
        .flatMap(t3HostedEnvironmentURL(from:))
    let sourceURL = hostedEnvironment ?? components.url
    guard let sourceURL, let baseURL = t3EnvironmentBaseURL(from: sourceURL) else {
        return nil
    }
    return T3PairingLink(
        baseURL: baseURL,
        token: token.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    )
}

private func t3HostedEnvironmentURL(from input: String) -> URL? {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= 4_096 else { return nil }

    let withoutLeadingSlashes = String(trimmed.drop(while: { $0 == "/" }))
    guard !withoutLeadingSlashes.isEmpty else { return nil }
    let carriesScheme =
        withoutLeadingSlashes.range(
            of: #"^[A-Za-z][A-Za-z0-9+.-]*://"#,
            options: .regularExpression
        ) != nil
    return URL(
        string: carriesScheme
            ? withoutLeadingSlashes
            : "https://\(withoutLeadingSlashes)"
    )
}

/// Keeps manual entry forgiving without weakening the service boundary: the
/// service still validates the resulting credential against T3's exact token
/// alphabet and length before sending it.
func formattedT3PairingToken(_ input: String) -> String {
    String(
        input
            .uppercased()
            .filter { t3PairingTokenAlphabet.contains($0) }
            .prefix(12)
    )
}

func t3EnvironmentBaseURL(from input: URL) -> URL? {
    guard var components = URLComponents(url: input, resolvingAgainstBaseURL: false),
        components.scheme?.lowercased() == "https",
        components.host?.isEmpty == false,
        components.user == nil,
        components.password == nil
    else {
        return nil
    }
    components.path = ""
    components.query = nil
    components.fragment = nil
    return components.url
}

private func t3PairingToken(in components: URLComponents) -> String? {
    if let fragment = components.percentEncodedFragment,
        let fragmentComponents = URLComponents(string: "https://pairing.invalid/?\(fragment)"),
        let token = fragmentComponents.queryItems?
            .first(where: { $0.name == "token" })?
            .value,
        !token.isEmpty
    {
        return token
    }
    return components.queryItems?
        .first(where: { $0.name == "token" })?
        .value
        .flatMap { $0.isEmpty ? nil : $0 }
}

private struct T3EnvironmentDescriptor: Decodable, Sendable {
    var environmentID: String
    var label: String
    var capabilities: Capabilities?

    struct Capabilities: Decodable, Sendable {
        var threadSettlement: Bool?
        var threadSnooze: Bool?
    }

    private enum CodingKeys: String, CodingKey {
        case environmentID = "environmentId"
        case label
        case capabilities
    }
}

private struct T3AccessTokenResponse: Decodable, Sendable {
    var accessToken: String
    var issuedTokenType: String
    var tokenType: String
    var expiresIn: TimeInterval
    var scope: String

    private enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case issuedTokenType = "issued_token_type"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
        case scope
    }
}

private struct T3PairingFailure: Decodable, Sendable {
    var code: String?
    var reason: String?
    var traceID: String?

    private enum CodingKeys: String, CodingKey {
        case code
        case reason
        case traceID = "traceId"
    }
}

actor T3PairingService: T3PairingServicing {
    nonisolated static let requestedScopes = [
        "orchestration:read",
        "orchestration:operate",
        "terminal:operate",
        "review:write",
        "relay:read",
    ]

    private static let tokenExchangeGrant =
        "urn:ietf:params:oauth:grant-type:token-exchange"
    private static let environmentBootstrapToken =
        "urn:t3:params:oauth:token-type:environment-bootstrap"
    private static let accessTokenType =
        "urn:ietf:params:oauth:token-type:access_token"

    private let profileStore: any ProfileStoring
    private let session: URLSession
    private let now: @Sendable () -> Date

    init(
        profileStore: any ProfileStoring,
        session: URLSession = .shared,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.profileStore = profileStore
        self.session = session
        self.now = now
    }

    func claimAndComplete(
        profile: HostProfile,
        confirmationCode: String
    ) async throws -> HostProfile {
        let pastedLink = t3PairingLink(from: confirmationCode)
        let token =
            pastedLink?.token
            ?? confirmationCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard
            token.range(
                of: "^[23456789ABCDEFGHJKLMNPQRSTUVWXYZ]{12}$",
                options: .regularExpression
            ) != nil
        else {
            throw T3PairingError.invalidCode
        }
        guard let baseURL = pastedLink?.baseURL ?? t3EnvironmentBaseURL(from: profile.baseURL) else {
            throw T3PairingError.insecureURL
        }

        let descriptor: T3EnvironmentDescriptor = try await get(
            endpoint: endpoint(baseURL: baseURL, path: "/.well-known/t3/environment"),
            fallbackMessage: "The T3 Code environment could not be read."
        )
        let environmentID = descriptor.environmentID.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let environmentLabel = descriptor.label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !environmentID.isEmpty, environmentID.count <= 256,
            !environmentLabel.isEmpty, environmentLabel.count <= 160
        else {
            throw T3PairingError.malformedResponse
        }

        let exchanged: T3AccessTokenResponse = try await exchange(
            token: token,
            baseURL: baseURL
        )
        let grantedScopes = Set(exchanged.scope.split(whereSeparator: \.isWhitespace).map(String.init))
        guard !exchanged.accessToken.isEmpty,
            exchanged.issuedTokenType == Self.accessTokenType,
            exchanged.tokenType.caseInsensitiveCompare("Bearer") == .orderedSame,
            exchanged.expiresIn.isFinite,
            exchanged.expiresIn > 0,
            exchanged.expiresIn <= 366 * 24 * 60 * 60,
            Set(Self.requestedScopes).isSubset(of: grantedScopes)
        else {
            throw T3PairingError.malformedResponse
        }

        let credential = PairingCredential(
            profileID: profile.id,
            accessToken: exchanged.accessToken,
            expiresAt: now().addingTimeInterval(exchanged.expiresIn)
        )
        try await profileStore.saveCredential(credential)

        var pairedProfile = profile
        let requestedName = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        pairedProfile.name = requestedName.isEmpty ? environmentLabel : requestedName
        pairedProfile.baseURL = baseURL
        pairedProfile.t3EnvironmentID = environmentID
        pairedProfile.capabilities = HostCapabilities(
            supportsTerminal: true,
            supportsFiles: true,
            supportsThreadSettlement: descriptor.capabilities?.threadSettlement,
            supportsThreadSnooze: descriptor.capabilities?.threadSnooze
        )
        return pairedProfile
    }

    /// Ordinary T3 clients intentionally do not receive `access:write`, and a
    /// session cannot revoke itself. Local unlinking must therefore continue
    /// even though the server-side bearer expires naturally (currently after
    /// 30 days) or is revoked from T3 Code's authorized-clients UI.
    func revoke(profile: HostProfile, credential: PairingCredential) async throws {
        _ = profile
        _ = credential
    }

    private func exchange(token: String, baseURL: URL) async throws -> T3AccessTokenResponse {
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "grant_type", value: Self.tokenExchangeGrant),
            URLQueryItem(name: "subject_token", value: token),
            URLQueryItem(name: "subject_token_type", value: Self.environmentBootstrapToken),
            URLQueryItem(name: "requested_token_type", value: Self.accessTokenType),
            URLQueryItem(name: "scope", value: Self.requestedScopes.joined(separator: " ")),
            URLQueryItem(name: "client_label", value: "SlopLink iPad"),
            URLQueryItem(name: "client_device_type", value: "tablet"),
            URLQueryItem(name: "client_os", value: "iPadOS"),
        ]
        guard let form = components.percentEncodedQuery else {
            throw T3PairingError.malformedResponse
        }

        var request = URLRequest(url: endpoint(baseURL: baseURL, path: "/oauth/token"))
        request.httpMethod = "POST"
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpBody = Data(form.utf8)
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        return try decode(
            T3AccessTokenResponse.self,
            data: data,
            response: response,
            fallbackMessage: "T3 Code did not accept this pairing code."
        )
    }

    private func get<Response: Decodable & Sendable>(
        endpoint: URL,
        fallbackMessage: String
    ) async throws -> Response {
        var request = URLRequest(url: endpoint)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        return try decode(
            Response.self,
            data: data,
            response: response,
            fallbackMessage: fallbackMessage
        )
    }

    private func decode<Response: Decodable & Sendable>(
        _ type: Response.Type,
        data: Data,
        response: URLResponse,
        fallbackMessage: String
    ) throws -> Response {
        guard let http = response as? HTTPURLResponse else {
            throw T3PairingError.malformedResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let failure = try? JSONDecoder().decode(T3PairingFailure.self, from: data)
            let message: String
            if failure?.reason == "invalid_credential" {
                message = "T3 Code did not accept this pairing code."
            } else if let reason = failure?.reason, !reason.isEmpty {
                message = "\(fallbackMessage) (\(reason.replacingOccurrences(of: "_", with: " ")))"
            } else {
                message = fallbackMessage
            }
            if http.statusCode == 429 || http.statusCode >= 500 {
                throw T3PairingError.temporarilyUnavailable(message)
            }
            throw T3PairingError.rejected(message)
        }
        guard let decoded = try? JSONDecoder().decode(type, from: data) else {
            throw T3PairingError.malformedResponse
        }
        return decoded
    }

    private func endpoint(baseURL: URL, path: String) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url!
    }
}
