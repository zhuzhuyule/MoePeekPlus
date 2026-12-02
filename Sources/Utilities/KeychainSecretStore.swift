import Foundation
import os
import Security

/// Pluggable backend for secret storage so unit tests run with `InMemorySecretBackend`
/// (zero macOS Keychain dialogs) while production uses `SystemKeychainBackend`.
protocol SecretStorageBackend: Sendable {
    func load(service: String, account: String) -> String?
    @discardableResult func save(service: String, account: String, value: String) -> Bool
    @discardableResult func delete(service: String, account: String) -> Bool
}

/// Production macOS Keychain backend (`kSecClassGenericPassword`, isolated by `AppIdentity.keychainService`).
/// Explicitly pins items to local-device-only accessibility (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`)
/// and disables iCloud Keychain synchronization (`kSecAttrSynchronizable: kCFBooleanFalse`).
struct SystemKeychainBackend: SecretStorageBackend {
    static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
        ]
    }

    static func loadQuery(service: String, account: String) -> [String: Any] {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return query
    }

    static func updateAttributes(data: Data) -> [String: Any] {
        [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
    }

    static func addQuery(service: String, account: String, data: Data) -> [String: Any] {
        var query = baseQuery(service: service, account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return query
    }

    static func deleteQuery(service: String, account: String) -> [String: Any] {
        baseQuery(service: service, account: account)
    }

    func load(service: String, account: String) -> String? {
        let query = Self.loadQuery(service: service, account: account)
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func save(service: String, account: String, value: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let query = Self.baseQuery(service: service, account: account)
        let attributesToUpdate = Self.updateAttributes(data: data)
        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        let addQuery = Self.addQuery(service: service, account: account, data: data)
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    func delete(service: String, account: String) -> Bool {
        let query = Self.deleteQuery(service: service, account: account)
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// Thread-safe in-memory backend used automatically during XCTest and unit testing.
final class InMemorySecretBackend: SecretStorageBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    private func compositeKey(service: String, account: String) -> String {
        "\(service)::\(account)"
    }

    func load(service: String, account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[compositeKey(service: service, account: account)]
    }

    @discardableResult
    func save(service: String, account: String, value: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storage[compositeKey(service: service, account: account)] = value
        return true
    }

    @discardableResult
    func delete(service: String, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: compositeKey(service: service, account: account))
        return true
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
    }
}

/// Unified Keychain secret store (MED-01) covering all provider API keys & gateway tokens,
/// with lossless one-way migration from legacy plaintext `UserDefaults` keys.
final class KeychainSecretStore: @unchecked Sendable {
    static let ocrGatewayTokenAccount = "ocr_gateway_token"
    static let openAITTSAPIKeyAccount = "tts_openai_apiKey"
    static let translationRouteAPIKeyAccount = "model_route_translation_custom_apiKey"
    static let visionRouteAPIKeyAccount = "model_route_vision_custom_apiKey"

    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    static let shared: KeychainSecretStore = {
        let backend: any SecretStorageBackend = isRunningTests
            ? InMemorySecretBackend()
            : SystemKeychainBackend()
        return KeychainSecretStore(
            service: AppIdentity.keychainService,
            backend: backend,
            defaults: .standard,
            treatEmptyLegacyAsDelete: isRunningTests
        )
    }()

    let service: String
    private let backend: any SecretStorageBackend
    private let defaults: UserDefaults
    private let defaultsSuiteName: String?
    private let treatEmptyLegacyAsDelete: Bool
    /// Serializes backend I/O + cache mutations so concurrent misses/writes can never poison `memoryCache`.
    private let ioLock = NSLock()
    /// Thread-safe read-through cache avoiding repeated synchronous `SecItemCopyMatching` IPCs on `@MainActor`.
    private let memoryCache = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    init(
        service: String = AppIdentity.keychainService,
        backend: any SecretStorageBackend,
        defaults: UserDefaults = .standard,
        defaultsSuiteName: String? = nil,
        treatEmptyLegacyAsDelete: Bool = false
    ) {
        self.service = service
        self.backend = backend
        self.defaults = defaults
        self.defaultsSuiteName = defaultsSuiteName
        self.treatEmptyLegacyAsDelete = treatEmptyLegacyAsDelete
    }

    func invalidateCache() {
        ioLock.lock()
        defer { ioLock.unlock() }
        memoryCache.withLock { $0.removeAll() }
    }

    private func persistentLegacyValue(forKey key: String) -> String? {
        if let domainName = defaultsSuiteName ?? Bundle.main.bundleIdentifier,
           let domain = defaults.persistentDomain(forName: domainName)
        {
            return domain[key] as? String
        }
        if let raw = defaults.object(forKey: key) as? String, !raw.isEmpty {
            return raw
        }
        return nil
    }

    /// Fast pre-check before reading `UserDefaults.persistentDomain(forName:)` (which copies the entire plist).
    /// Returns `true` only when a legacy plaintext key may exist in persistent storage.
    private func mayHavePersistentLegacyValue(forKey key: String) -> Bool {
        guard let raw = defaults.object(forKey: key) as? String else {
            return false
        }
        if !raw.isEmpty {
            return true
        }
        // Volatile `Defaults.Key` registrations default to "". Only probe persistent domain for empty strings
        // when `treatEmptyLegacyAsDelete` is active (unit test isolation).
        return treatEmptyLegacyAsDelete
    }

    /// Reads a secret by account name. If a legacy plaintext `UserDefaults` key is present
    /// in persistent storage, migrates non-empty values into Keychain and removes the plaintext entry
    /// ONLY when `backend.save(...)` succeeds (or when the legacy value is blank).
    func secret(forKey account: String, legacyDefaultsKey: String? = nil) -> String {
        let needsLegacyCheck = legacyDefaultsKey.map { mayHavePersistentLegacyValue(forKey: $0) } ?? false
        if !needsLegacyCheck, let cached = memoryCache.withLock({ $0[account] }) {
            return cached
        }

        ioLock.lock()
        defer { ioLock.unlock() }

        if let legacyKey = legacyDefaultsKey,
           mayHavePersistentLegacyValue(forKey: legacyKey),
           let legacyValue = persistentLegacyValue(forKey: legacyKey)
        {
            let trimmed = legacyValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if backend.save(service: service, account: account, value: legacyValue) {
                    defaults.removeObject(forKey: legacyKey)
                    memoryCache.withLock { $0[account] = legacyValue }
                } else {
                    _ = memoryCache.withLock { $0.removeValue(forKey: account) }
                }
                return legacyValue
            }
            defaults.removeObject(forKey: legacyKey)
            if treatEmptyLegacyAsDelete {
                let deleted = backend.delete(service: service, account: account)
                memoryCache.withLock {
                    if deleted {
                        $0[account] = ""
                    } else {
                        $0.removeValue(forKey: account)
                    }
                }
                return ""
            }
        }
        if let cached = memoryCache.withLock({ $0[account] }) {
            return cached
        }
        let loaded = backend.load(service: service, account: account) ?? ""
        memoryCache.withLock { $0[account] = loaded }
        return loaded
    }

    /// Persists a secret in Keychain and clears any legacy plaintext `UserDefaults` key
    /// once the backend write succeeds (or when explicitly clearing with an empty value).
    func setSecret(_ value: String, forKey account: String, legacyDefaultsKey: String? = nil) {
        ioLock.lock()
        defer { ioLock.unlock() }

        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let deleted = backend.delete(service: service, account: account)
            if let legacyKey = legacyDefaultsKey {
                defaults.removeObject(forKey: legacyKey)
            }
            memoryCache.withLock {
                if deleted {
                    $0[account] = ""
                } else {
                    $0.removeValue(forKey: account)
                }
            }
        } else {
            let saved = backend.save(service: service, account: account, value: value)
            if saved {
                if let legacyKey = legacyDefaultsKey {
                    defaults.removeObject(forKey: legacyKey)
                }
                memoryCache.withLock { $0[account] = value }
            } else {
                _ = memoryCache.withLock { $0.removeValue(forKey: account) }
            }
        }
    }

    func deleteSecret(forKey account: String, legacyDefaultsKey: String? = nil) {
        ioLock.lock()
        defer { ioLock.unlock() }

        if let legacyKey = legacyDefaultsKey {
            defaults.removeObject(forKey: legacyKey)
        }
        let deleted = backend.delete(service: service, account: account)
        memoryCache.withLock {
            if deleted {
                $0[account] = ""
            } else {
                $0.removeValue(forKey: account)
            }
        }
    }

    /// Losslessly migrates a single plaintext `UserDefaults` secret into Keychain and removes it
    /// from `UserDefaults` ONLY if the Keychain write succeeds (or the legacy value is blank).
    /// Returns `true` if a non-empty secret was migrated.
    @discardableResult
    func migrateLegacySecret(account: String, legacyDefaultsKey: String) -> Bool {
        ioLock.lock()
        defer { ioLock.unlock() }

        guard let legacyValue = persistentLegacyValue(forKey: legacyDefaultsKey) else {
            return false
        }
        guard !legacyValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            defaults.removeObject(forKey: legacyDefaultsKey)
            return false
        }
        let saved = backend.save(service: service, account: account, value: legacyValue)
        if saved {
            defaults.removeObject(forKey: legacyDefaultsKey)
            memoryCache.withLock { $0[account] = legacyValue }
        } else {
            _ = memoryCache.withLock { $0.removeValue(forKey: account) }
        }
        return saved
    }

    /// Migrates all known built-in & custom provider plaintext secrets from `UserDefaults` into Keychain.
    func migrateAllKnownLegacySecrets(customProviderIDs: [String] = []) {
        var keys = [
            "provider_openai_apiKey",
            "provider_deepseek_apiKey",
            "provider_zhipu_apiKey",
            "provider_openrouter_apiKey",
            "provider_requesty_apiKey",
            "provider_anthropic_apiKey",
            "provider_deepl_apiKey",
            "provider_deeplx_authToken",
            "provider_baidu_secretKey",
            "provider_caiyun_token",
            "provider_niutrans_apiKey",
            Self.ocrGatewayTokenAccount,
        ]
        for customID in customProviderIDs {
            keys.append("provider_\(customID)_apiKey")
        }
        for key in keys {
            _ = migrateLegacySecret(account: key, legacyDefaultsKey: key)
        }
    }
}
