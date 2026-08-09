import Foundation

enum SlopLinkConfiguration {
    static let defaultStorageNamespace = "app.sloplink"

    static let storageNamespace =
        resolvedInfoValue(for: "SlopLinkStorageNamespace")
        ?? defaultStorageNamespace

    static let keychainAccessGroup = resolvedInfoValue(for: "SlopLinkKeychainAccessGroup")

    static func service(_ component: String? = nil) -> String {
        guard let component, !component.isEmpty else { return storageNamespace }
        return "\(storageNamespace).\(component)"
    }

    static func storageKey(_ component: String) -> String {
        "\(storageNamespace).\(component)"
    }

    private static func resolvedInfoValue(for key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("$(") else { return nil }
        return trimmed
    }
}
