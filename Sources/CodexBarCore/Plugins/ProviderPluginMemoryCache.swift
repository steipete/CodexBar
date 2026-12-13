import Foundation

struct ProviderPluginRuntimeCache<Value> {
    private var entries: [String: (value: Value, expires: Date)] = [:]
    private var nextExpiry = Date.distantFuture

    mutating func get(_ key: String, now: Date) -> Value? {
        guard let entry = self.entries[key], entry.expires > now else {
            self.entries[key] = nil
            return nil
        }
        return entry.value
    }

    mutating func set(_ value: Value, for key: String, ttl: Double, now: Date, limit: Int = .max) {
        if now >= self.nextExpiry {
            self.entries = self.entries.filter { $0.value.expires > now }
            self.nextExpiry = self.entries.values.lazy.map(\.expires).min() ?? .distantFuture
        }
        guard self.entries.count < limit || self.entries[key] != nil else { return }
        let expires = now.addingTimeInterval(min(ttl, 86400))
        self.nextExpiry = min(self.nextExpiry, expires)
        self.entries[key] = (value, expires)
    }
}

/// JSON-only ephemeral state; validated cookie providers may reuse it across strategy instances.
final class ProviderPluginMemoryCache: @unchecked Sendable {
    static let shared = ProviderPluginMemoryCache()
    private let lock = NSLock()
    private var cache = ProviderPluginRuntimeCache<String>()

    func get(namespace: String, key: String) -> String? {
        self.lock.withLock {
            self.cache.get(namespace + ":" + key, now: Date())
        }
    }

    func set(namespace: String, key: String, json: String, ttl: Double) {
        guard key.utf8.count <= 128, json.utf8.count <= 16384, ttl.isFinite, ttl > 0 else { return }
        self.lock.withLock {
            self.cache.set(json, for: namespace + ":" + key, ttl: ttl, now: Date(), limit: 128)
        }
    }
}
