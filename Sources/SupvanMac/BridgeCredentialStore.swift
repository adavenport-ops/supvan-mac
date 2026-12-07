// Scoped credential storage for the local Mac bridge.
// Production credentials go in the macOS Keychain only on explicit owner action;
// tests and non-persistent sessions use an ephemeral in-memory store.

import Foundation
import SupvanLabels
#if canImport(Security)
import Security
#endif

public protocol BridgeCredentialStore: Sendable {
    func loadCredential() throws -> BridgeCredential?
    func saveCredential(_ credential: BridgeCredential) throws
    func deleteCredential() throws
}

/// Ephemeral store for tests, snapshots and smoke runs. Touches no disk or Keychain.
public final class InMemoryBridgeCredentialStore: BridgeCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: BridgeCredential?

    public init(initial: BridgeCredential? = nil) {
        self.stored = initial
    }

    public func loadCredential() throws -> BridgeCredential? {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    public func saveCredential(_ credential: BridgeCredential) throws {
        lock.lock(); defer { lock.unlock() }
        stored = credential
    }

    public func deleteCredential() throws {
        lock.lock(); defer { lock.unlock() }
        stored = nil
    }
}

#if os(macOS) && canImport(Security)
public enum KeychainCredentialError: Error, Equatable, CustomStringConvertible {
    case status(OSStatus)
    case unreadable

    public var description: String {
        switch self {
        case .status(let code): return "Keychain error (\(code))."
        case .unreadable: return "Stored bridge credential could not be decoded."
        }
    }
}

/// macOS Keychain storage for the scoped loopback bridge bearer credential.
public struct KeychainBridgeCredentialStore: BridgeCredentialStore {
    public let service: String
    public let account: String

    public init(service: String = "dev.adavenport.supvan-mac.bridge",
                account: String = "local-bridge-credential") {
        self.service = service
        self.account = account
    }

    public func loadCredential() throws -> BridgeCredential? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainCredentialError.status(status) }
        guard let data = item as? Data, let raw = String(data: data, encoding: .utf8) else {
            throw KeychainCredentialError.unreadable
        }
        return try BridgeCredential(validating: raw)
    }

    public func saveCredential(_ credential: BridgeCredential) throws {
        let data = Data(credential.rawValue.utf8)
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus != errSecItemNotFound {
            throw KeychainCredentialError.status(updateStatus)
        }
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw KeychainCredentialError.status(addStatus) }
    }

    public func deleteCredential() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainCredentialError.status(status)
        }
    }
}
#endif
