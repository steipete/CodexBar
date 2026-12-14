import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum VeniceCookieHeader {
    public static let sessionCookieName = "__venice-auth.session-token"

    public static func isSessionCookieName(_ name: String) -> Bool {
        if name == "__session" || (name.hasPrefix("__session_") && name.count > "__session_".count) {
            return true
        }
        if name == self.sessionCookieName {
            return true
        }
        let prefix = self.sessionCookieName + "."
        guard name.hasPrefix(prefix), let index = Int(name.dropFirst(prefix.count)) else { return false }
        return index >= 0
    }

    public static func header(from cookies: [HTTPCookie]) -> String? {
        let cookies = cookies.filter {
            $0.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) == "venice.ai"
        }
        return self.header(from: cookies.map { (name: $0.name, value: $0.value) })
    }

    public static func header(from raw: String?) -> String? {
        let pairs = CookieHeaderNormalizer.pairs(from: raw ?? "")
        return self.header(from: pairs)
    }

    public static func header(from pairs: [(name: String, value: String)]) -> String? {
        var exact: String?
        var clerk: String?
        var chunks: [Int: String] = [:]

        for pair in pairs {
            let name = pair.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !value.isEmpty, self.isSessionCookieName(name) else { continue }
            if name == "__session" || name.hasPrefix("__session_") {
                if clerk == nil || name == "__session" { clerk = "\(name)=\(value)" }
                continue
            }
            if name == self.sessionCookieName {
                exact = value
                continue
            }
            let prefix = self.sessionCookieName + "."
            guard let index = Int(name.dropFirst(prefix.count)) else { continue }
            chunks[index] = value
        }

        if let exact { return "\(self.sessionCookieName)=\(exact)" }
        guard !chunks.isEmpty else { return clerk }
        var token = ""
        for index in 0..<chunks.count {
            guard let chunk = chunks[index] else { return clerk }
            token += chunk
        }
        return "\(self.sessionCookieName)=\(token)"
    }
}
