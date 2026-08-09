import CryptoKit
import Foundation
import Security

enum SecureStoreError: LocalizedError, Sendable {
    case keychain(OSStatus)
    case invalidSecureEnclaveKey
    case invalidPairingResponse

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            return SecCopyErrorMessageString(status, nil) as String?
                ?? String(localized: "Keychain error \(status)")
        case .invalidSecureEnclaveKey:
            return String(localized: "The device signing key could not be restored.")
        case .invalidPairingResponse:
            return String(localized: "The host returned an invalid pairing response.")
        }
    }
}

struct KeychainVault: Sendable {
    static let sharedAccessGroup = SlopLinkConfiguration.keychainAccessGroup

    let service: String
    let accessGroup: String?
    let accessibility: VaultAccessibility

    init(
        service: String,
        accessGroup: String? = nil,
        accessibility: VaultAccessibility = .whenPasscodeSet
    ) {
        self.service = service
        self.accessGroup = accessGroup
        self.accessibility = accessibility
    }

    func data(for account: String) throws -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw SecureStoreError.keychain(status) }
        return result as? Data
    }

    func set(_ data: Data, for account: String) throws {
        var query = baseQuery(account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibility.securityValue,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw SecureStoreError.keychain(updateStatus)
        }
        attributes.forEach { query[$0.key] = $0.value }
        let addStatus = SecItemAdd(query as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw SecureStoreError.keychain(addStatus) }
    }

    func remove(_ account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecureStoreError.keychain(status)
        }
    }

    private func baseQuery(account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }
}

enum VaultAccessibility: Sendable {
    case whenPasscodeSet
    case afterFirstUnlock

    var securityValue: CFString {
        switch self {
        case .whenPasscodeSet: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        case .afterFirstUnlock: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
    }
}

protocol ProfileStoring: Sendable {
    func loadProfiles() async throws -> [HostProfile]
    func saveProfiles(_ profiles: [HostProfile]) async throws
    func loadSelectedProfileID() async throws -> UUID?
    func saveSelectedProfileID(_ profileID: UUID?) async throws
    func credential(for profileID: UUID) async throws -> PairingCredential?
    func saveCredential(_ credential: PairingCredential) async throws
    func removeCredential(for profileID: UUID) async throws
    func removeProfile(id: UUID) async throws
}

actor KeychainProfileStore: ProfileStoring {
    private let vault: KeychainVault
    private let profilesAccount = "host-profiles-v1"
    private let selectedProfileAccount = "selected-host-profile-v1"

    init(vault: KeychainVault = .init(service: SlopLinkConfiguration.service())) {
        self.vault = vault
    }

    func loadProfiles() throws -> [HostProfile] {
        guard let data = try vault.data(for: profilesAccount) else { return [] }
        return try CodexJSON.decoder.decode([HostProfile].self, from: data)
    }

    func saveProfiles(_ profiles: [HostProfile]) throws {
        try vault.set(CodexJSON.encoder.encode(profiles), for: profilesAccount)
    }

    func loadSelectedProfileID() throws -> UUID? {
        guard let data = try vault.data(for: selectedProfileAccount) else { return nil }
        return try CodexJSON.decoder.decode(UUID.self, from: data)
    }

    func saveSelectedProfileID(_ profileID: UUID?) throws {
        guard let profileID else {
            try vault.remove(selectedProfileAccount)
            return
        }
        try vault.set(CodexJSON.encoder.encode(profileID), for: selectedProfileAccount)
    }

    func credential(for profileID: UUID) throws -> PairingCredential? {
        guard let data = try vault.data(for: credentialAccount(profileID)) else { return nil }
        return try CodexJSON.decoder.decode(PairingCredential.self, from: data)
    }

    func saveCredential(_ credential: PairingCredential) throws {
        try vault.set(
            CodexJSON.encoder.encode(credential),
            for: credentialAccount(credential.profileID)
        )
    }

    func removeCredential(for profileID: UUID) throws {
        try vault.remove(credentialAccount(profileID))
    }

    func removeProfile(id: UUID) throws {
        var profiles = try loadProfiles()
        profiles.removeAll { $0.id == id }
        try saveProfiles(profiles)
        try removeCredential(for: id)
    }

    private func credentialAccount(_ profileID: UUID) -> String {
        "pairing-\(profileID.uuidString.lowercased())"
    }
}

/// Owns a non-exportable Secure Enclave signing key when hardware supports it.
/// Simulators use a software P-256 key stored as this-device-only Keychain data.
protocol DeviceIdentitySigning: Sendable {
    func publicKey(for profileID: UUID) async throws -> Data
    func sign(_ data: Data, for profileID: UUID) async throws -> Data
}

actor DeviceIdentityStore: DeviceIdentitySigning {
    private let vault: KeychainVault

    init(vault: KeychainVault = .init(service: SlopLinkConfiguration.service("identity"))) {
        self.vault = vault
    }

    func publicKey(for profileID: UUID) async throws -> Data {
        if SecureEnclave.isAvailable {
            return try secureEnclaveKey(for: profileID).publicKey.x963Representation
        }
        return try softwareKey(for: profileID).publicKey.x963Representation
    }

    func sign(_ data: Data, for profileID: UUID) async throws -> Data {
        if SecureEnclave.isAvailable {
            return try secureEnclaveKey(for: profileID).signature(for: data).derRepresentation
        }
        return try softwareKey(for: profileID).signature(for: data).derRepresentation
    }

    func removeIdentity(for profileID: UUID) throws {
        try vault.remove(account(profileID))
    }

    private func secureEnclaveKey(for profileID: UUID) throws -> SecureEnclave.P256.Signing.PrivateKey {
        if let representation = try vault.data(for: account(profileID)) {
            do {
                return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: representation)
            } catch {
                try? vault.remove(account(profileID))
            }
        }

        var accessError: Unmanaged<CFError>?
        guard
            let accessControl = SecAccessControlCreateWithFlags(
                nil,
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                .privateKeyUsage,
                &accessError
            )
        else {
            if let accessError { throw accessError.takeRetainedValue() }
            throw SecureStoreError.invalidSecureEnclaveKey
        }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: accessControl)
        try vault.set(key.dataRepresentation, for: account(profileID))
        return key
    }

    private func softwareKey(for profileID: UUID) throws -> P256.Signing.PrivateKey {
        if let representation = try vault.data(for: account(profileID)) {
            return try P256.Signing.PrivateKey(rawRepresentation: representation)
        }
        let key = P256.Signing.PrivateKey()
        try vault.set(key.rawRepresentation, for: account(profileID))
        return key
    }

    private func account(_ profileID: UUID) -> String {
        "device-signing-key-\(profileID.uuidString.lowercased())"
    }
}

actor InMemoryProfileStore: ProfileStoring {
    private var profiles: [HostProfile]
    private var credentials: [UUID: PairingCredential]
    private var selectedProfileID: UUID?

    init(
        profiles: [HostProfile] = [],
        credentials: [UUID: PairingCredential] = [:],
        selectedProfileID: UUID? = nil
    ) {
        self.profiles = profiles
        self.credentials = credentials
        self.selectedProfileID = selectedProfileID
    }

    func loadProfiles() -> [HostProfile] { profiles }
    func saveProfiles(_ profiles: [HostProfile]) { self.profiles = profiles }
    func loadSelectedProfileID() -> UUID? { selectedProfileID }
    func saveSelectedProfileID(_ profileID: UUID?) { selectedProfileID = profileID }
    func credential(for profileID: UUID) -> PairingCredential? { credentials[profileID] }
    func saveCredential(_ credential: PairingCredential) { credentials[credential.profileID] = credential }
    func removeCredential(for profileID: UUID) { credentials.removeValue(forKey: profileID) }
    func removeProfile(id: UUID) {
        profiles.removeAll { $0.id == id }
        credentials.removeValue(forKey: id)
    }
}
