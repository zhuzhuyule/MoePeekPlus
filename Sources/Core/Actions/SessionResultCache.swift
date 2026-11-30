import CryptoKit
import Foundation

/// In-memory, single-session result cache for 0ms switching across popup action slots.
/// Cleared unconditionally when the popup dismisses or source content changes.
struct SessionResultCache: Sendable {
    struct Key: Hashable, Sendable {
        let contentHash: String
        let action: PopupActionSlot
        let modeOrLangPair: String
        let modelID: String
    }

    private var storage: [Key: String] = [:]

    var count: Int { storage.count }
    var isEmpty: Bool { storage.isEmpty }

    static func contentHash(for text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func value(for key: Key) -> String? {
        storage[key]
    }

    /// Stores only non-empty completed results. Never caches empty strings, errors, or streaming partials.
    mutating func store(_ value: String, for key: Key) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        storage[key] = value
    }

    mutating func removeAll() {
        storage.removeAll()
    }
}
