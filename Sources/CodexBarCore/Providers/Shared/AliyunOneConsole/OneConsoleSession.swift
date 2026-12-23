import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum OneConsole {
    static let safariLikeUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.3 Safari/605.1.15"

    static func userInfoToken(
        baseURL: URL,
        cookieHeader: String?,
        timeout: TimeInterval = 60,
        transport: any ProviderHTTPTransport) async throws -> String?
    {
        var request = URLRequest(url: baseURL.appendingPathComponent("tool/user/info.json"), timeoutInterval: timeout)
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(self.safariLikeUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let referer = baseURL.absoluteString
        request.setValue(referer.hasSuffix("/") ? referer : referer + "/", forHTTPHeaderField: "Referer")
        guard let data = try await self.optionalResponse(for: request, transport: transport),
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return OneConsoleJSON.findFirstValue(
            forExactKeys: ["secToken", "sec_token"],
            in: OneConsoleJSON.expandEmbeddedJSON(object),
            transform: OneConsoleJSON.string)
    }

    static func parseBool(_ raw: Any?) -> Bool? {
        if let value = raw as? Bool {
            return value
        }
        if let number = raw as? NSNumber {
            return number.boolValue
        }
        guard let string = OneConsoleJSON.string(raw)?.lowercased() else { return nil }
        switch string {
        case "true", "1", "yes", "active", "valid":
            return true
        case "false", "0", "no", "inactive", "invalid", "expired":
            return false
        default:
            return nil
        }
    }

    static func cookie(_ name: String, from header: String) -> String? {
        CookieHeaderNormalizer.pairs(from: header).first { $0.name == name && !$0.value.isEmpty }?.value
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    static func checkCancellation(_ error: Error) throws {
        if self.isCancellation(error) { throw error }
        try Task.checkCancellation()
    }

    static func optionalResponse(
        for request: URLRequest,
        transport: any ProviderHTTPTransport) async throws -> Data?
    {
        try Task.checkCancellation()
        do {
            let response = try await transport.response(for: request)
            return response.statusCode == 200 ? response.data : nil
        } catch {
            try self.checkCancellation(error)
            return nil
        }
    }

    static func requiresLogin(_ payload: [String: Any]) -> Bool {
        // A successful outer envelope can contain a failed gateway response.
        let keys: Set = [
            "errorCode",
            "Code",
            "code",
            "status",
            "statusCode",
            "errorMsg",
            "Message",
            "message",
            "msg",
            "statusMessage",
            "status_msg",
        ]
        let markers = [
            "login",
            "log in",
            "tokenerror",
            "sessionexpired",
            "request has expired",
            "refresh page",
            "请求已经过期",
        ]
        return OneConsoleJSON.firstMatch(in: payload) { frame in
            for (key, value) in frame where keys.contains(key) {
                if let text = (value as? String)?.lowercased(), markers.contains(where: text.contains) {
                    return true
                }
            }
            return nil
        } ?? false
    }

    static func isLoginHTML(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8)?.lowercased() else { return false }
        guard text.contains("<html") || text.contains("<!doctype html") else { return false }
        return ["sign in", "signin", "login", "log in"].contains(where: text.contains)
    }
}

struct OneConsoleSession<Headers: Sendable>: Sendable {
    enum Source: Sendable {
        case uncached
        case cached
        case imported(header: String, label: String)
    }

    let headers: Headers
    let source: Source

    /// Only a rejected cache entry merits a new browser lookup. A refresh transaction
    /// accepts exactly one write, from the region whose quota request succeeded.
    static func validated<Value>(
        provider: UsageProvider,
        scope: CookieHeaderCache.Scope? = nil,
        resolve: (Bool) async throws -> Self,
        fetch: (Headers) async throws -> Value) async throws -> Value
    {
        try Task.checkCancellation()
        var session = try await resolve(true)
        if case .cached = session.source {
            do {
                let result = try await fetch(session.headers)
                try Task.checkCancellation()
                return result
            } catch let error as any ProviderAuthenticationFailure where error.isAuthenticationFailure {
                try Task.checkCancellation()
                CookieHeaderCache.clear(provider: provider, scope: scope)
                session = try await resolve(false)
            }
        }
        let result = try await fetch(session.headers)
        try Task.checkCancellation()
        if case let .imported(header, label) = session.source {
            CookieHeaderCache.store(provider: provider, scope: scope, cookieHeader: header, sourceLabel: label)
        }
        return result
    }
}
