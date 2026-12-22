import CoreFoundation
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum ProviderPluginEngineKind: Equatable, Sendable {
    case automatic
    case javaScriptCore
    case quickJS
}

struct ProviderPluginContextOptions: Sendable {
    static let production = Self(optionalRequestTimeoutSeconds: nil)

    let optionalRequestTimeoutSeconds: TimeInterval?
    // Internal test control; public runtime initializers always use the production budget.
    var optionalCollectionBudget: Duration = .milliseconds(200)
    var waitForOptionalDeadline: @Sendable (ContinuousClock.Instant, Duration) async throws -> Void = { start, budget in
        try await Task.sleep(until: start.advanced(by: budget), clock: .continuous)
    }

    var waitForHTTPDeadline: (@Sendable (ContinuousClock.Instant, Duration) async throws -> Void)?

    var sleepBeforeRetry: @Sendable (TimeInterval) async throws -> Void = ProviderHTTPRetryTiming.sleep
    var waitForFetchDeadline: @Sendable (TimeInterval) async throws
        -> Void = { try await Task.sleep(for: .seconds($0)) }

    var storage: ProviderPluginStorage?
    var beforeHTTPAttempt: (@Sendable (URLRequest) async throws -> Void)?
    // Internal test observation; production never installs a completion hook.
    var didCollectHTTPCompletion: (@Sendable (ProviderPluginHTTPResponse.Completion) -> Void)?
    var cookieSource: ProviderCookieSource = .auto
    var cookieInvalidator: ProviderPluginRuntime.CookieInvalidator?
    var cookieSessionResolver: ProviderPluginRuntime.CookieSessionResolver?
    var cookieSessionInvalidator: ProviderPluginRuntime.CookieSessionInvalidator?
    var cookieJar: ProviderPluginCookieJar?
    var cookieSessionValidator: ProviderPluginRuntime.CookieSessionValidator?

    func acceptCookie(domain: String, id: String) throws {
        guard self.cookieJar?.contains(id: id, domain: domain) == true,
              let validate = self.cookieSessionValidator
        else {
            throw ProviderPluginError.secretAccess("validated cookie session is unavailable")
        }
        try validate(domain, id)
    }

    func rejectCookie(domain: String, id: String) {
        self.cookieJar?.reject(id: id)
        if !id.isEmpty, let invalidate = self.cookieSessionInvalidator {
            invalidate(domain, id)
        } else {
            self.cookieInvalidator?(domain)
        }
    }
}

enum ProviderPluginSourceLint {
    static func validateBundled(_ source: String, name: String) throws {
        if source.range(of: #"\bIntl\s*\."#, options: .regularExpression) != nil {
            throw ProviderPluginError.load("bundled plugin '\(name)' references engine-dependent Intl")
        }
    }
}

enum ProviderPluginEngineFactory {
    // swiftlint:disable:next function_parameter_count
    static func make(
        kind: ProviderPluginEngineKind,
        source: String,
        preludeSource: String,
        transport: any ProviderHTTPTransport,
        timeout: TimeInterval,
        responseSizeLimit: Int,
        enforcesUserResponsePolicy: Bool,
        allowsDynamicID: Bool) throws -> any ProviderPluginEngine
    {
        switch kind {
        case .automatic:
            preconditionFailure("automatic plugin engine selection must be resolved by ProviderPluginRuntime")
        case .javaScriptCore:
            #if canImport(JavaScriptCore)
            return try JavaScriptCoreProviderPluginEngine.make(
                source: source,
                preludeSource: preludeSource,
                transport: transport,
                responseSizeLimit: responseSizeLimit,
                enforcesUserResponsePolicy: enforcesUserResponsePolicy,
                allowsDynamicID: allowsDynamicID)
            #else
            throw ProviderPluginError.load("JavaScriptCore is unavailable on this platform")
            #endif
        case .quickJS:
            return try QuickJSProviderPluginEngine.make(
                source: source,
                preludeSource: preludeSource,
                transport: transport,
                timeout: timeout,
                responseSizeLimit: responseSizeLimit,
                enforcesUserResponsePolicy: enforcesUserResponsePolicy,
                allowsDynamicID: allowsDynamicID)
        }
    }
}

protocol ProviderPluginEngine: AnyObject, Sendable {
    var manifest: ProviderPluginManifest { get }

    func fetch(
        _ input: ProviderPluginFetchInput,
        completion: @escaping @Sendable (Result<ProviderPluginResult, Error>) -> Void)

    func globalType(of name: String) throws -> String
    func requestInterrupt()
}

struct ProviderPluginFetchInput: Sendable {
    let settings: [String: String]
    let secrets: [String: String]
    let now: Date
    let timeZone: TimeZone
    let contextOptions: ProviderPluginContextOptions
    let cookieResolver: ProviderPluginRuntime.CookieResolver?
    let instanceCookieResolver: ProviderPluginRuntime.InstanceCookieResolver?

    func cookieAvailability(for provider: ProviderInstanceID) -> String {
        self.contextOptions.cookieSource.pluginAvailability(
            hasResolver: self.contextOptions.cookieSessionResolver != nil
                || (provider.firstPartyProvider != nil && self.cookieResolver != nil)
                || self.instanceCookieResolver != nil)
    }

    func cookieRequest(
        domain: String,
        manifest: ProviderPluginManifest,
        session: Bool,
        cachedOnly: Bool,
        redactionValues: ProviderPluginRedactionValues) throws -> @Sendable () async throws -> String
    {
        let unavailable = ProviderPluginError.secretAccess("browser cookie access is unavailable")
        if session {
            guard let resolver = self.contextOptions.cookieSessionResolver else { throw unavailable }
            return {
                guard let candidate = try await resolver(domain, cachedOnly) else { return "null" }
                guard candidate.origin == "https://\(domain)" else {
                    throw ProviderPluginError.secretAccess("cookie session origin does not match its domain")
                }
                for value in candidate.redactionValues {
                    redactionValues.insert(value)
                }
                return try candidate.json(opaque: manifest.usesCookieJar)
            }
        }
        let resolve: @Sendable () async throws -> String
        if let provider = manifest.id.firstPartyProvider, let resolver = self.cookieResolver {
            resolve = { try await resolver(provider, domain) }
        } else if let resolver = self.instanceCookieResolver {
            resolve = { try await resolver(manifest.id, domain) }
        } else {
            throw unavailable
        }
        return {
            let header = try await resolve()
            redactionValues.insert(header)
            for pair in CookieHeaderNormalizer.pairs(from: header) {
                redactionValues.insert(pair.value)
            }
            return header
        }
    }

    var timeZoneIdentifier: String {
        if self.timeZone.secondsFromGMT() == 0,
           ["GMT", "Etc/GMT", "Etc/UTC", "UTC"].contains(self.timeZone.identifier)
        {
            return "UTC"
        }
        return self.timeZone.identifier
    }
}

protocol ProviderPluginValue {
    var isObject: Bool { get }
    var isArray: Bool { get }
    var isNull: Bool { get }
    var isUndefined: Bool { get }
    var isString: Bool { get }
    var isNumber: Bool { get }
    var isBoolean: Bool { get }
    var isDate: Bool { get }

    func propertyNames() throws -> [String]
    func property(_ name: String) -> (any ProviderPluginValue)?
    func element(at index: Int) -> (any ProviderPluginValue)?
    func stringValue() -> String
    func int32Value() -> Int32
    func doubleValue() -> Double
    func boolValue() -> Bool
    func dateValue() -> Date?
}

extension ProviderPluginValue {
    func optionalProperty(_ name: String) -> (any ProviderPluginValue)? {
        guard let value = self.property(name), !value.isUndefined, !value.isNull else { return nil }
        return value
    }
}

final class JSONProviderPluginValue: ProviderPluginValue {
    private let value: Any

    init(_ value: Any) {
        self.value = value
    }

    var isObject: Bool {
        self.value is [String: Any] || self.value is [Any]
    }

    var isArray: Bool {
        self.value is [Any]
    }

    var isNull: Bool {
        self.value is NSNull
    }

    var isUndefined: Bool {
        false
    }

    var isString: Bool {
        self.value is String
    }

    var isNumber: Bool {
        guard let number = self.value as? NSNumber else { return false }
        return CFGetTypeID(number) != CFBooleanGetTypeID()
    }

    var isBoolean: Bool {
        guard let number = self.value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    var isDate: Bool {
        false
    }

    func propertyNames() throws -> [String] {
        let keys = Array((self.value as? [String: Any] ?? [:]).keys)
        guard keys.count <= 64 else { throw ProviderPluginError.invalidSnapshot("object exceeds 64 keys") }
        return keys
    }

    func property(_ name: String) -> (any ProviderPluginValue)? {
        if let object = self.value as? [String: Any], let value = object[name] {
            return JSONProviderPluginValue(value)
        }
        if name == "length", let array = self.value as? [Any] {
            return JSONProviderPluginValue(NSNumber(value: array.count))
        }
        return nil
    }

    func element(at index: Int) -> (any ProviderPluginValue)? {
        guard let array = self.value as? [Any], array.indices.contains(index) else { return nil }
        return JSONProviderPluginValue(array[index])
    }

    func stringValue() -> String {
        self.value as? String ?? String(describing: self.value)
    }

    func int32Value() -> Int32 {
        (self.value as? NSNumber)?.int32Value ?? 0
    }

    func doubleValue() -> Double {
        (self.value as? NSNumber)?.doubleValue ?? .nan
    }

    func boolValue() -> Bool {
        (self.value as? NSNumber)?.boolValue ?? false
    }

    func dateValue() -> Date? {
        nil
    }
}

#if canImport(JavaScriptCore)
@preconcurrency import JavaScriptCore

final class JavaScriptCorePluginValue: ProviderPluginValue {
    let value: JSValue
    private let keyEnumerator: JSValue

    init(_ value: JSValue, keyEnumerator: JSValue) {
        self.value = value
        self.keyEnumerator = keyEnumerator
    }

    var isObject: Bool {
        self.value.isObject
    }

    var isArray: Bool {
        self.value.isArray
    }

    var isNull: Bool {
        self.value.isNull
    }

    var isUndefined: Bool {
        self.value.isUndefined
    }

    var isString: Bool {
        self.value.isString
    }

    var isNumber: Bool {
        self.value.isNumber
    }

    var isBoolean: Bool {
        self.value.isBoolean
    }

    var isDate: Bool {
        self.value.isDate
    }

    func propertyNames() throws -> [String] {
        guard let keys = self.keyEnumerator.call(withArguments: [self.value]), keys.isArray else {
            throw ProviderPluginError.invalidSnapshot("cannot enumerate result keys")
        }
        let count = keys.forProperty("length").toDouble()
        guard count <= 64 else { throw ProviderPluginError.invalidSnapshot("object exceeds 64 keys") }
        return try (0..<Int(count)).map { index in
            guard let key = keys.atIndex(index), key.isString else {
                throw ProviderPluginError.invalidSnapshot("symbol result keys are not supported")
            }
            return key.toString()
        }
    }

    func property(_ name: String) -> (any ProviderPluginValue)? {
        self.value.forProperty(name).map { JavaScriptCorePluginValue($0, keyEnumerator: self.keyEnumerator) }
    }

    func element(at index: Int) -> (any ProviderPluginValue)? {
        self.value.atIndex(index).map { JavaScriptCorePluginValue($0, keyEnumerator: self.keyEnumerator) }
    }

    func stringValue() -> String {
        self.value.toString()
    }

    func int32Value() -> Int32 {
        self.value.toInt32()
    }

    func doubleValue() -> Double {
        self.value.toDouble()
    }

    func boolValue() -> Bool {
        self.value.toBool()
    }

    func dateValue() -> Date? {
        self.value.toDate()
    }
}
#endif

final class ProviderPluginRedactionValues: @unchecked Sendable {
    let transportErrors = ProviderPluginHTTPResponse.TransportErrors()
    private let lock = NSLock()
    private var values: Set<String>

    init(_ values: some Sequence<String>) {
        self.values = Set(values.filter { !$0.isEmpty })
    }

    func insert(_ value: String) {
        guard !value.isEmpty else { return }
        _ = self.lock.withLock { self.values.insert(value) }
    }

    func failure(for value: any ProviderPluginValue, message: @autoclosure () -> String) -> Error {
        if let error = self.transportErrors.error(for: value) { return error }
        let redacted = self.redact(message())
        if let classified = ProviderPluginClassifiedFailureParser.error(from: redacted) { return classified }
        return ProviderPluginError.script(redacted)
    }

    func redact(_ message: String) -> String {
        self.lock.withLock {
            self.values.reduce(message) { partial, value in
                partial.replacingOccurrences(of: value, with: "<redacted>")
            }
        }
    }
}
