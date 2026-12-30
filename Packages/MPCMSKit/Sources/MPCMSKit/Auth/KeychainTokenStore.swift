import Foundation
import os
import Security

public protocol TokenStore: Sendable {
    func saveToken(_ token: String, forAccountID accountID: UUID) throws
    func loadToken(forAccountID accountID: UUID) throws -> String?
    func deleteToken(forAccountID accountID: UUID) throws
}

public enum TokenStoreError: LocalizedError, Sendable, Equatable {
    case keychainError(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .keychainError(let status):
            "Keychain operation failed (OSStatus \(status))."
        }
    }
}

public struct KeychainTokenStore: TokenStore {
    public static let defaultService = "io.luther.mpcms-studio.tokens"

    /// Optional shared Keychain access group read from Info.plist (`MPCMSKeychainAccessGroup`)
    /// when Keychain Sharing is configured with an Apple Developer Team.
    public static var sharedAccessGroup: String? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "MPCMSKeychainAccessGroup") as? String else {
            return nil
        }
        return validatedAccessGroup(raw)
    }

    public static func validatedAccessGroup(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("$("),
              !trimmed.hasPrefix(".")
        else {
            return nil
        }
        let parts = trimmed.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            return nil
        }
        return trimmed
    }

    private let service: String
    private let accessGroup: String?

    public init(service: String = KeychainTokenStore.defaultService, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func saveToken(_ token: String, forAccountID accountID: UUID) throws {
        let data = Data(token.utf8)
        let status = writeToken(
            data: data,
            accountID: accountID,
            useDataProtection: true,
            useAccessGroup: accessGroup != nil
        )
        if status == errSecMissingEntitlement {
            // Unsigned local dev builds lack application-identifier / keychain-access-groups entitlements.
            let fallback = writeToken(
                data: data,
                accountID: accountID,
                useDataProtection: false,
                useAccessGroup: false
            )
            guard fallback == errSecSuccess else {
                throw TokenStoreError.keychainError(fallback)
            }
            return
        }
        guard status == errSecSuccess else {
            throw TokenStoreError.keychainError(status)
        }
    }

    public func loadToken(forAccountID accountID: UUID) throws -> String? {
        let (status, data) = readToken(
            accountID: accountID,
            useDataProtection: true,
            useAccessGroup: accessGroup != nil
        )
        if status == errSecSuccess, let data {
            return String(data: data, encoding: .utf8)
        }
        if status == errSecMissingEntitlement || status == errSecItemNotFound {
            let (fallbackStatus, fallbackData) = readToken(
                accountID: accountID,
                useDataProtection: false,
                useAccessGroup: false
            )
            if fallbackStatus == errSecItemNotFound { return nil }
            guard fallbackStatus == errSecSuccess, let fallbackData else {
                if status == errSecItemNotFound { return nil }
                throw TokenStoreError.keychainError(fallbackStatus)
            }
            return String(data: fallbackData, encoding: .utf8)
        }
        throw TokenStoreError.keychainError(status)
    }

    public func deleteToken(forAccountID accountID: UUID) throws {
        let status = removeToken(
            accountID: accountID,
            useDataProtection: true,
            useAccessGroup: accessGroup != nil
        )
        // Best-effort remove from legacy/fallback keychain as well.
        let fallback = removeToken(
            accountID: accountID,
            useDataProtection: false,
            useAccessGroup: false
        )
        let primaryOK = status == errSecSuccess || status == errSecItemNotFound || status == errSecMissingEntitlement
        let fallbackOK = fallback == errSecSuccess || fallback == errSecItemNotFound
        guard primaryOK && fallbackOK else {
            throw TokenStoreError.keychainError(primaryOK ? fallback : status)
        }
    }

    private func baseQuery(
        accountID: UUID,
        useDataProtection: Bool,
        useAccessGroup: Bool
    ) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountID.uuidString,
        ]
        if useDataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        if useAccessGroup, let accessGroup, !accessGroup.isEmpty {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    /// Atomically updates an existing Keychain item, falling back to `SecItemAdd` when absent.
    private func writeToken(
        data: Data,
        accountID: UUID,
        useDataProtection: Bool,
        useAccessGroup: Bool
    ) -> OSStatus {
        let query = baseQuery(
            accountID: accountID,
            useDataProtection: useDataProtection,
            useAccessGroup: useAccessGroup
        )
        var updateAttributes: [String: Any] = [
            kSecValueData as String: data,
        ]
        if useDataProtection {
            updateAttributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess || updateStatus == errSecMissingEntitlement {
            return updateStatus
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            if useDataProtection {
                addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
            return SecItemAdd(addQuery as CFDictionary, nil)
        }
        return updateStatus
    }

    private func readToken(
        accountID: UUID,
        useDataProtection: Bool,
        useAccessGroup: Bool
    ) -> (OSStatus, Data?) {
        var query = baseQuery(
            accountID: accountID,
            useDataProtection: useDataProtection,
            useAccessGroup: useAccessGroup
        )
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, item as? Data)
    }

    private func removeToken(
        accountID: UUID,
        useDataProtection: Bool,
        useAccessGroup: Bool
    ) -> OSStatus {
        let query = baseQuery(
            accountID: accountID,
            useDataProtection: useDataProtection,
            useAccessGroup: useAccessGroup
        )
        return SecItemDelete(query as CFDictionary)
    }
}

public final class InMemoryTokenStore: TokenStore {
    private let storage = OSAllocatedUnfairLock(initialState: [UUID: String]())

    public init(initial: [UUID: String] = [:]) {
        self.storage.withLock { $0 = initial }
    }

    public func saveToken(_ token: String, forAccountID accountID: UUID) throws {
        storage.withLock { $0[accountID] = token }
    }

    public func loadToken(forAccountID accountID: UUID) throws -> String? {
        storage.withLock { $0[accountID] }
    }

    public func deleteToken(forAccountID accountID: UUID) throws {
        _ = storage.withLock { $0.removeValue(forKey: accountID) }
    }
}
