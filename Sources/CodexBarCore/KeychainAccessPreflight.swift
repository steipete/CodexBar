import Foundation

#if os(macOS)
import Darwin
import LocalAuthentication
import Security
#endif

public struct KeychainPromptContext: Sendable {
    public enum Kind: Sendable {
        case claudeOAuth
        case museToken
        case freebuffToken
        case codexCookie
        case claudeCookie
        case cursorCookie
        case opencodeCookie
        case factoryCookie
        case zaiToken
        case syntheticToken
        case copilotToken
        case kimiToken
        case minimaxCookie
        case minimaxToken
        case augmentCookie
        case ampCookie
    }

    public let kind: Kind
    public let service: String
    public let account: String?

    public init(kind: Kind, service: String, account: String?) {
        self.kind = kind
        self.service = service
        self.account = account
    }
}

public enum KeychainPromptHandler {
    final class HandlerStore: @unchecked Sendable {
        let handler: ((KeychainPromptContext) -> Void)?

        init(handler: ((KeychainPromptContext) -> Void)?) {
            self.handler = handler
        }
    }

    @TaskLocal private static var taskHandlerStore: HandlerStore?
    public nonisolated(unsafe) static var handler: ((KeychainPromptContext) -> Void)?

    private static var currentHandler: ((KeychainPromptContext) -> Void)? {
        if let taskHandlerStore { return taskHandlerStore.handler }
        return self.handler
    }

    static var isInstalled: Bool {
        self.currentHandler != nil
    }

    public static func notify(_ context: KeychainPromptContext) {
        _ = self.notifyIfHandled(context)
    }

    @discardableResult
    static func notifyIfHandled(_ context: KeychainPromptContext) -> Bool {
        guard let handler = self.currentHandler else { return false }
        handler(context)
        return true
    }

    #if DEBUG
    static func withHandlerForTesting<T>(
        _ handler: ((KeychainPromptContext) -> Void)?,
        operation: () throws -> T) rethrows -> T
    {
        try self.$taskHandlerStore.withValue(HandlerStore(handler: handler), operation: operation)
    }

    static func withHandlerForTesting<T>(
        _ handler: ((KeychainPromptContext) -> Void)?,
        operation: () async throws -> T) async rethrows -> T
    {
        try await self.$taskHandlerStore.withValue(HandlerStore(handler: handler), operation: operation)
    }
    #endif
}

public enum KeychainAccessPreflight {
    public enum Outcome: Sendable, Equatable {
        case allowed
        /// The item is readable, but its access controls do not trust the current executable.
        case interactionRequired
        /// The check could not complete without UI (for example a locked keychain), or its
        /// access controls could not be inspected; unlike `interactionRequired`, nothing proved a stable rejection.
        case temporarilyUnavailable
        case notFound
        case failure(Int)

        public var requiresInteraction: Bool {
            switch self {
            case .interactionRequired, .temporarilyUnavailable:
                true
            case .allowed, .failure, .notFound:
                false
            }
        }
    }

    private struct GenericPasswordKey: Hashable {
        let service: String
        let account: String?
        let requirePartition: Bool
    }

    private final class GenericPasswordCheckMemo: @unchecked Sendable {
        private let lock = NSLock()
        private var outcomes: [GenericPasswordKey: Outcome] = [:]

        func invalidate(service: String) {
            self.lock.withLock {
                self.outcomes = self.outcomes.filter { $0.key.service != service }
            }
        }

        func outcome(
            for key: GenericPasswordKey,
            check: () -> Outcome) -> Outcome
        {
            self.lock.lock()
            defer { self.lock.unlock() }
            if let outcome = self.outcomes[key] {
                return outcome
            }
            let outcome = check()
            self.outcomes[key] = outcome
            return outcome
        }
    }

    private static let log = CodexBarLog.logger(LogCategories.keychainPreflight)
    @TaskLocal private static var genericPasswordCheckMemo: GenericPasswordCheckMemo?

    #if DEBUG
    final class CheckGenericPasswordOverrideStore: @unchecked Sendable {
        let check: (String, String?, Bool) -> Outcome
        let retryDelay: () -> Void

        init(check: @escaping (String, String?, Bool) -> Outcome, retryDelay: @escaping () -> Void) {
            self.check = check
            self.retryDelay = retryDelay
        }
    }

    @TaskLocal private static var taskCheckGenericPasswordOverrideStore: CheckGenericPasswordOverrideStore?

    static var hasCheckGenericPasswordOverrideForTesting: Bool {
        self.taskCheckGenericPasswordOverrideStore != nil
    }

    static func withCheckGenericPasswordOverrideForTesting<T>(
        _ override: ((String, String?) -> Outcome)?,
        retryDelay: @escaping () -> Void = {},
        operation: () throws -> T) rethrows -> T
    {
        try self.$taskCheckGenericPasswordOverrideStore.withValue(
            override.map { check in
                CheckGenericPasswordOverrideStore(
                    check: { service, account, _ in check(service, account) }, retryDelay: retryDelay)
            }) {
                try operation()
            }
    }

    static func withCheckGenericPasswordOverrideForTesting<T>(
        _ override: ((String, String?) -> Outcome)?,
        retryDelay: @escaping () -> Void = {},
        isolation _: isolated (any Actor)? = #isolation,
        operation: () async throws -> T) async rethrows -> T
    {
        try await self.$taskCheckGenericPasswordOverrideStore.withValue(
            override.map { check in
                CheckGenericPasswordOverrideStore(
                    check: { service, account, _ in check(service, account) }, retryDelay: retryDelay)
            }) {
                try await operation()
            }
    }

    static func withPartitionCheckOverrideForTesting<T>(
        _ check: @escaping (String, String?, Bool) -> Outcome,
        operation: () async throws -> T) async rethrows -> T
    {
        try await self.$taskCheckGenericPasswordOverrideStore.withValue(
            CheckGenericPasswordOverrideStore(check: check, retryDelay: {}), operation: operation)
    }
    #endif

    /// Reuses identical no-UI generic-password preflights within one synchronous operation.
    /// The scope is deliberately short-lived because Keychain items and their ACLs can change.
    public static func withMemoizedGenericPasswordChecks<T>(
        _ operation: () throws -> T) rethrows -> T
    {
        try self.$genericPasswordCheckMemo.withValue(GenericPasswordCheckMemo()) {
            try operation()
        }
    }

    /// Foreign CLI-owned items may also require the caller's signing-team partition.
    public static func checkGenericPassword(
        service: String,
        account: String?,
        requirePartition: Bool = false) -> Outcome
    {
        let key = GenericPasswordKey(service: service, account: account, requirePartition: requirePartition)
        if let memo = self.genericPasswordCheckMemo {
            return memo.outcome(for: key) {
                self.checkGenericPasswordUncached(key)
            }
        }
        return self.checkGenericPasswordUncached(key)
    }

    static func invalidateGenericPasswordChecks(service: String) {
        self.genericPasswordCheckMemo?.invalidate(service: service)
    }

    /// Retry only inconclusive no-UI checks; the operation memo above stores their final outcome.
    private static let temporarilyUnavailableRetryCount = 3
    private static let temporarilyUnavailableRetryDelayMicroseconds: UInt32 = 30000

    private static func checkGenericPasswordUncached(_ key: GenericPasswordKey) -> Outcome {
        #if os(macOS)
        var outcome = self.performGenericPasswordPreflightAttempt(key)
        var attempt = 1
        while case .temporarilyUnavailable = outcome, attempt < self.temporarilyUnavailableRetryCount {
            self.waitBeforePreflightRetry()
            outcome = self.performGenericPasswordPreflightAttempt(key)
            attempt += 1
        }
        return outcome
        #else
        return .notFound
        #endif
    }

    #if os(macOS)
    private static func waitBeforePreflightRetry() {
        #if DEBUG
        if let override = self.taskCheckGenericPasswordOverrideStore {
            override.retryDelay()
            return
        }
        #endif
        usleep(self.temporarilyUnavailableRetryDelayMicroseconds)
    }

    private static func performGenericPasswordPreflightAttempt(_ key: GenericPasswordKey) -> Outcome {
        let service = key.service
        #if DEBUG
        if let override = self.taskCheckGenericPasswordOverrideStore {
            return override.check(service, key.account, key.requirePartition)
        }
        #endif
        guard !KeychainAccessGate.isDisabled else { return .notFound }
        let inspection = KeychainACLInspectionSubprocess.inspect(
            service: service,
            account: key.account,
            requirePartition: key.requirePartition)
            ?? self.inspectGenericPassword(
                service: service,
                account: key.account,
                requirePartition: key.requirePartition)
        return self.outcome(for: inspection, service: service)
    }

    enum Inspection: Codable, Equatable {
        case allowed
        case rejected
        case aclUninspectable
        case notFound
        case interactionNotAllowed
        case failure(Int32)
    }

    #if DEBUG
    @TaskLocal static var inspectionOverrideForTesting: (@Sendable (String, String?, Bool) -> Inspection)?
    #endif

    static func inspectGenericPassword(service: String, account: String?, requirePartition: Bool) -> Inspection {
        #if DEBUG
        if let override = self.inspectionOverrideForTesting { return override(service, account, requirePartition) }
        #endif
        let query = self.makeGenericPasswordPreflightQuery(service: service, account: account)

        var result: AnyObject?
        let status = KeychainSecurity.copyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let item = self.keychainItem(fromPreflightResult: result) else { return .aclUninspectable }
            switch self.evaluateDecryptACL(item: item, requirePartition: requirePartition) {
            case .allowed:
                return .allowed
            case .rejected:
                return .rejected
            case .indeterminate:
                return .aclUninspectable
            }
        case errSecItemNotFound:
            return .notFound
        case errSecInteractionNotAllowed:
            return .interactionNotAllowed
        default:
            return .failure(status)
        }
    }

    static func outcome(for inspection: Inspection, service: String) -> Outcome {
        switch inspection {
        case .allowed:
            self.log.debug("Keychain preflight allowed", metadata: ["service": service])
            return .allowed
        case .rejected:
            self.log.info(
                "Keychain preflight requires interaction for the current process",
                metadata: ["service": service])
            return .interactionRequired
        case .aclUninspectable:
            self.log.info(
                "Keychain preflight could not inspect the item's decrypt ACL",
                metadata: ["service": service])
            return .temporarilyUnavailable
        case .notFound:
            self.log.debug(
                "Keychain preflight not found",
                metadata: ["service": service])
            return .notFound
        case .interactionNotAllowed:
            self.log.info(
                "Keychain preflight requires interaction",
                metadata: ["service": service])
            return .temporarilyUnavailable
        case let .failure(status):
            self.log.warning(
                "Keychain preflight failed",
                metadata: ["service": service, "status": "\(status)"])
            return .failure(Int(status))
        }
    }
    #endif

    #if os(macOS)
    static func makeGenericPasswordPreflightQuery(service: String, account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecMatchLimit as String: kSecMatchLimitOne,
            // Preflight should never trigger UI. Avoid requesting the secret payload (`kSecReturnData`) because
            // some macOS configurations have been observed to show the legacy keychain prompt even with UI-fail.
            // The item reference lets us inspect its decrypt ACL before deciding whether a data query is safe.
            kSecReturnAttributes as String: true,
            kSecReturnRef as String: true,
        ]
        KeychainNoUIQuery.apply(to: &query)
        if let account {
            query[kSecAttrAccount as String] = account
        }
        return query
    }

    static func evaluateDecryptACL(
        trustedApplicationValidationStatuses: [OSStatus?]?,
        promptSelector: SecKeychainPromptSelector) -> DecryptACLEvaluation
    {
        // Any non-zero selector can require authentication based on the caller's signature state.
        // A background preflight cannot prove that condition safe, so fail closed.
        guard promptSelector.rawValue == 0 else { return .rejected }
        // A nil application list means the ACL does not restrict callers. For an explicit list, at least one
        // stored code-signing requirement must validate against the invoking executable. A path match alone is
        // insufficient: legacy ACLs can retain an old build's signature at the same path and still show UI.
        guard let trustedApplicationValidationStatuses else { return .allowed }
        if trustedApplicationValidationStatuses.contains(errSecSuccess) {
            return .allowed
        }
        // The legacy validator reports a completed signature mismatch as CSSMERR_CSP_VERIFY_FAILED.
        // Missing symbols and other errors cannot establish that the ACL rejects this executable.
        return trustedApplicationValidationStatuses.allSatisfy { $0 == OSStatus(CSSMERR_CSP_VERIFY_FAILED) }
            ? .rejected : .indeterminate
    }

    private static func keychainItem(fromPreflightResult result: AnyObject?) -> SecKeychainItem? {
        guard let attributes = result as? [String: Any],
              let value = attributes[kSecValueRef as String]
        else { return nil }
        return unsafeDowncast(value as AnyObject, to: SecKeychainItem.self)
    }

    /// `.rejected` means validation ran to completion and no trusted application matched this
    /// executable — a stable outcome. `.indeterminate` means inspection itself failed and the
    /// result may differ on retry.
    enum DecryptACLEvaluation: Equatable {
        case allowed
        case rejected
        case indeterminate
    }

    private static func evaluateDecryptACL(item: SecKeychainItem, requirePartition: Bool) -> DecryptACLEvaluation {
        guard let copyItemAccess = self.securityFunction(
            named: "SecKeychainItemCopyAccess",
            as: SecKeychainItemCopyAccessFunction.self),
            let copyMatchingACLs = self.securityFunction(
                named: "SecAccessCopyMatchingACLList",
                as: SecAccessCopyMatchingACLListFunction.self),
            let copyACLContents = self.securityFunction(
                named: "SecACLCopyContents",
                as: SecACLCopyContentsFunction.self)
        else { return .indeterminate }

        var access: SecAccess?
        let accessStatus = copyItemAccess(item, &access)
        KeychainLockWitness.note(accessStatus)
        guard accessStatus == errSecSuccess,
              let access,
              let rawACLs = copyMatchingACLs(access, kSecACLAuthorizationDecrypt)?.takeRetainedValue(),
              let acls = rawACLs as? [SecACL],
              !acls.isEmpty,
              let currentPath = KeychainCacheStore.invokingApplicationPathsForCacheAccess().first
        else { return .indeterminate }

        var inspectionIncomplete = false
        for acl in acls {
            var applications: CFArray?
            var description: CFString?
            var selector = SecKeychainPromptSelector()
            guard copyACLContents(acl, &applications, &description, &selector) == errSecSuccess else {
                inspectionIncomplete = true
                continue
            }
            let validationResults = (applications as? [SecTrustedApplication])?.map {
                self.trustedApplication($0, validatesExecutableAt: currentPath)
            }
            if applications != nil, validationResults == nil {
                inspectionIncomplete = true
                continue
            }
            switch self.evaluateDecryptACL(
                trustedApplicationValidationStatuses: validationResults,
                promptSelector: selector)
            {
            case .allowed:
                return requirePartition ? self.evaluatePartitionList(access: access) : .allowed
            case .indeterminate:
                inspectionIncomplete = true
            case .rejected:
                break
            }
        }
        return inspectionIncomplete ? .indeterminate : .rejected
    }

    /// Partition ACLs are separate from decrypt grants. Muse rewrites this list on token refresh.
    static func evaluatePartitionList(
        access: SecAccess,
        callerTeam: String? = KeychainAccessPreflight.currentCallerTeam()) -> DecryptACLEvaluation
    {
        guard let copyACLs = self.securityFunction(
            named: "SecAccessCopyACLList",
            as: SecAccessCopyACLListFunction.self),
            let authorizations = self.securityFunction(
                named: "SecACLCopyAuthorizations", as: SecACLCopyAuthorizationsFunction.self),
            let contents = self.securityFunction(named: "SecACLCopyContents", as: SecACLCopyContentsFunction.self)
        else { return .indeterminate }
        var rawACLs: Unmanaged<CFArray>?
        guard copyACLs(access, &rawACLs) == errSecSuccess,
              let acls = rawACLs?.takeRetainedValue() as? [SecACL]
        else { return .indeterminate }
        var descriptions: [String] = []
        for acl in acls {
            guard let ids = authorizations(acl)?.takeRetainedValue() as? [String] else { return .indeterminate }
            guard ids.contains(kSecACLAuthorizationPartitionID as String) else { continue }
            var applications: CFArray?
            var description: CFString?
            var selector = SecKeychainPromptSelector()
            guard contents(acl, &applications, &description, &selector) == errSecSuccess,
                  let description
            else { return .indeterminate }
            descriptions.append(description as String)
        }
        return self.evaluatePartitionList(descriptions: descriptions, callerTeam: callerTeam)
    }

    static func evaluatePartitionList(descriptions: [String], callerTeam: String?) -> DecryptACLEvaluation {
        guard !descriptions.isEmpty else { return .allowed }
        var partitions: [String] = []
        for description in descriptions {
            guard let ids = self.partitionIDs(fromACLDescription: description) else { return .indeterminate }
            partitions += ids
        }
        guard let callerTeam, !callerTeam.isEmpty else { return .indeterminate }
        return partitions.contains("teamid:\(callerTeam)") ? .allowed : .rejected
    }

    static func partitionIDs(fromACLDescription description: String) -> [String]? {
        let hex = Array(description.utf8)
        guard !hex.isEmpty, hex.count.isMultiple(of: 2) else { return nil }
        var bytes = Data(capacity: hex.count / 2)
        for index in stride(from: 0, to: hex.count, by: 2) {
            guard let pair = String(bytes: hex[index..<index + 2], encoding: .ascii),
                  let byte = UInt8(pair, radix: 16)
            else { return nil }
            bytes.append(byte)
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any]
        else { return nil }
        return plist["Partitions"] as? [String]
    }

    private static func currentCallerTeam() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
              == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private static let validationMemo = ValidationMemo()

    static func trustedApplication(
        _ application: SecTrustedApplication,
        validatesExecutableAt path: String) -> OSStatus?
    {
        guard let validate = self.securityFunction(
            named: "SecTrustedApplicationValidateWithPath",
            as: SecTrustedApplicationValidateWithPathFunction.self)
        else { return nil }
        // Security's immutable handle must stay alive even if its validation outlasts the caller's wait.
        nonisolated(unsafe) let retainedApplication = application
        return self.validationMemo.validate(
            trustedApplication: self.trustedApplicationRepresentation(application), path: path)
        {
            self.validateApplication(
                at: path,
                selfCheck: {
                    guard let copy = self.securityFunction(
                        named: "SecTrustedApplicationCopyRequirement",
                        as: SecTrustedApplicationCopyRequirementFunction.self)
                    else { return nil }
                    var requirement: Unmanaged<SecRequirement>?
                    // Old ACLs may have no requirement; unavailable SPI and copy errors also use static validation.
                    guard copy(retainedApplication, &requirement) == errSecSuccess,
                          let requirement = requirement?.takeRetainedValue()
                    else { return nil }
                    var code: SecCode?
                    let status = SecCodeCopySelf([], &code)
                    guard status == errSecSuccess else { return status }
                    guard let code else { return errSecInternalComponent }
                    // Dynamic default validation checks identity and kernel validity, not sealed bundle resources.
                    return SecCodeCheckValidity(code, [], requirement)
                },
                staticCheck: { path.withCString { validate(retainedApplication, $0) } })
        }
    }

    static func validateApplication(
        at path: String,
        executableURL: URL? = KeychainCacheStore.runningExecutableURLForCacheAccess,
        selfCheck: () -> OSStatus?,
        staticCheck: () -> OSStatus?) -> OSStatus?
    {
        let candidate = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        if let executable = executableURL?.standardizedFileURL.resolvingSymlinksInPath(),
           candidate == executable ||
           (candidate == KeychainCacheStore.appBundleURL(containing: executable) &&
               Bundle(url: candidate)?.executableURL?.resolvingSymlinksInPath() == executable),
           let status = selfCheck()
        {
            // Keep completed requirement mismatches in the legacy rejection vocabulary used by the memo.
            return status == errSecCSReqFailed ? OSStatus(CSSMERR_CSP_VERIFY_FAILED) : status
        }
        return staticCheck()
    }

    private static func trustedApplicationRepresentation(_ application: SecTrustedApplication) -> Data? {
        // CopyData only contains the path; the full representation also distinguishes signing requirements.
        guard let copy = self.securityFunction(
            named: "SecTrustedApplicationCopyExternalRepresentation",
            as: SecTrustedApplicationCopyExternalRepresentationFunction.self)
        else { return nil }
        var data: Unmanaged<CFData>?
        guard copy(application, &data) == errSecSuccess else { return nil }
        return data?.takeRetainedValue() as Data?
    }

    private typealias SecKeychainItemCopyAccessFunction = @convention(c) (
        SecKeychainItem,
        UnsafeMutablePointer<SecAccess?>) -> OSStatus
    private typealias SecAccessCopyMatchingACLListFunction = @convention(c) (
        SecAccess,
        CFTypeRef) -> Unmanaged<CFArray>?
    private typealias SecAccessCopyACLListFunction = @convention(c) (
        SecAccess,
        UnsafeMutablePointer<Unmanaged<CFArray>?>) -> OSStatus
    private typealias SecACLCopyAuthorizationsFunction = @convention(c) (SecACL) -> Unmanaged<CFArray>?
    private typealias SecACLCopyContentsFunction = @convention(c) (
        SecACL,
        UnsafeMutablePointer<CFArray?>,
        UnsafeMutablePointer<CFString?>,
        UnsafeMutablePointer<SecKeychainPromptSelector>) -> OSStatus
    private typealias SecTrustedApplicationValidateWithPathFunction = @convention(c) (
        SecTrustedApplication,
        UnsafePointer<CChar>) -> OSStatus
    private typealias SecTrustedApplicationCopyRequirementFunction = @convention(c) (
        SecTrustedApplication,
        UnsafeMutablePointer<Unmanaged<SecRequirement>?>) -> OSStatus
    private typealias SecTrustedApplicationCopyExternalRepresentationFunction = @convention(c) (
        SecTrustedApplication,
        UnsafeMutablePointer<Unmanaged<CFData>?>) -> OSStatus

    private nonisolated(unsafe) static let securityFrameworkHandle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/Frameworks/Security.framework/Security",
        RTLD_NOW)

    private static func securityFunction<T>(named name: String, as _: T.Type) -> T? {
        guard let securityFrameworkHandle,
              let symbol = dlsym(securityFrameworkHandle, name)
        else { return nil }
        return unsafeBitCast(symbol, to: T.self)
    }
    #endif
}
