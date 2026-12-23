import Foundation

enum ProviderEndpointOverrideError: LocalizedError, Equatable {
    case minimax(String)
    case alibabaCodingPlan(String)

    var errorDescription: String? {
        switch self {
        case let .minimax(key):
            "MiniMax endpoint override \(key) is not allowed. " +
                "Use an HTTPS endpoint without user info or encoded host tricks. " +
                "If MINIMAX_REQUIRE_PROVIDER_ENDPOINT_OVERRIDES=true is set, the endpoint must also be MiniMax-owned."
        case let .alibabaCodingPlan(key):
            "Alibaba Coding Plan endpoint override \(key) is not allowed. " +
                "Use an HTTPS endpoint without user info or encoded host tricks. " +
                "If ALIBABA_CODING_PLAN_REQUIRE_PROVIDER_ENDPOINT_OVERRIDES=true is set, " +
                "the endpoint must also be Alibaba-owned."
        }
    }
}

struct ProviderEndpointOverrideValidator {
    enum HostPolicy {
        case allowAnyHTTPSHost
        case providerOwnedOnly

        init(requireProviderOwned value: String?) {
            let value = SettingsValue.cleaned(value)?.lowercased() ?? ""
            self = ["1", "true", "yes", "on"].contains(value) ? .providerOwnedOnly : .allowAnyHTTPSHost
        }
    }

    private let allowedHosts: Set<String>
    private let allowedDomainSuffixes: Set<String>

    init(allowedHosts: [String] = [], allowedDomainSuffixes: [String] = []) {
        self.allowedHosts = Set(allowedHosts.map { $0.lowercased() })
        self.allowedDomainSuffixes = Set(allowedDomainSuffixes.map { $0.lowercased() })
    }

    func rejectedOverrideKey(
        environment: [String: String],
        keys: [String],
        hostKey: String,
        policy: HostPolicy) -> String?
    {
        keys.first { key in
            guard let value = SettingsValue.cleaned(environment[key]) else { return false }
            return key == hostKey
                ? self.validatedHost(value, policy: policy) == nil
                : self.validatedURL(value, policy: policy) == nil
        }
    }

    func validatedHost(_ raw: String?, policy: HostPolicy = .allowAnyHTTPSHost) -> String? {
        guard let raw,
              let url = Self.normalizedHTTPSURL(from: raw),
              let host = self.validatedDecodedHost(for: url, policy: policy)
        else { return nil }
        return self.hostAuthority(host: host, port: url.port)
    }

    func validatedURL(_ raw: String?, policy: HostPolicy = .allowAnyHTTPSHost) -> URL? {
        guard let raw,
              let url = Self.normalizedHTTPSURL(from: raw),
              self.validatedDecodedHost(for: url, policy: policy) != nil
        else { return nil }
        return url
    }

    func validatedURLAllowingLoopbackHTTP(_ raw: String?) -> URL? {
        self.validatedURL(raw, allowingHTTPFor: Self.isLoopbackHost)
    }

    func validatedURLAllowingPrivateNetworkHTTP(_ raw: String?) -> URL? {
        self.validatedURL(raw, allowingHTTPFor: Self.isPrivateNetworkHost)
    }

    private func validatedURL(_ raw: String?, allowingHTTPFor isAllowedHTTPHost: (String) -> Bool) -> URL? {
        guard let raw,
              Self.hasExplicitURLScheme(raw),
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.user == nil,
              url.password == nil,
              let host = self.validatedDecodedHost(for: url, policy: .allowAnyHTTPSHost),
              scheme == "https" || isAllowedHTTPHost(host)
        else { return nil }
        return url
    }

    static func normalizedHTTPSURL(from raw: String) -> URL? {
        guard let url = URL(string: self.hasExplicitURLScheme(raw) ? raw : "https://\(raw)"),
              url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              self.unambiguousDecodedHost(of: url) != nil
        else { return nil }
        return url
    }

    private static func hasExplicitURLScheme(_ raw: String) -> Bool {
        guard let colonIndex = raw.firstIndex(of: ":") else { return false }
        if raw[colonIndex...].hasPrefix("://") { return true }

        if let authorityEnd = raw.firstIndex(where: { ["/", "?", "#"].contains($0) }),
           colonIndex > authorityEnd
        {
            return false
        }

        let afterColon = raw.index(after: colonIndex)
        guard afterColon < raw.endIndex else { return true }
        let portEnd = raw[afterColon...].firstIndex { Set<Character>(["/", "?", "#"]).contains($0) } ?? raw.endIndex
        let suffix = raw[afterColon..<portEnd]
        if !suffix.isEmpty, suffix.allSatisfy(\.isNumber) {
            return false
        }

        let scheme = raw[..<colonIndex]
        guard let first = scheme.first, first.isLetter else { return false }
        return scheme.dropFirst().allSatisfy { $0.isLetter || $0.isNumber || ["+", "-", "."].contains($0) }
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        if host == "localhost" || host == "::1" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4,
              let first = UInt8(octets[0]),
              octets.dropFirst().allSatisfy({ UInt8($0) != nil })
        else { return false }
        return first == 127
    }

    private static func isPrivateNetworkHost(_ host: String) -> Bool {
        if self.isLoopbackHost(host) {
            return true
        }

        let hostname = host.hasSuffix(".") ? String(host.dropLast()) : host
        if hostname.hasSuffix(".local"), hostname.count > ".local".count {
            return true
        }

        if let octets = Self.ipv4Octets(host) {
            return octets[0] == 10 ||
                (octets[0] == 172 && (16...31).contains(octets[1])) ||
                (octets[0] == 192 && octets[1] == 168) ||
                (octets[0] == 169 && octets[1] == 254)
        }

        guard Self.isValidIPv6Address(host),
              let firstGroup = host.split(separator: ":", omittingEmptySubsequences: false).first,
              !firstGroup.isEmpty,
              let firstValue = UInt16(firstGroup, radix: 16)
        else { return false }

        return firstValue & 0xFE00 == 0xFC00 || firstValue & 0xFFC0 == 0xFE80
    }

    private static func ipv4Octets(_ host: String) -> [UInt8]? {
        let components = host.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 4 else { return nil }

        var octets: [UInt8] = []
        octets.reserveCapacity(4)
        for component in components {
            guard !component.isEmpty,
                  component.utf8.allSatisfy({ (48...57).contains($0) }),
                  component == "0" || component.first != "0",
                  let octet = UInt8(component)
            else { return nil }
            octets.append(octet)
        }
        return octets
    }

    private static func isValidIPv6Address(_ host: String) -> Bool {
        guard host.contains(":") else { return false }

        var address = host
        if address.contains(".") {
            guard let lastColon = address.lastIndex(of: ":"),
                  Self.ipv4Octets(String(address[address.index(after: lastColon)...])) != nil
            else { return false }
            address.replaceSubrange(address.index(after: lastColon)..., with: "0:0")
        }

        let compressedParts = address.components(separatedBy: "::")
        guard compressedParts.count <= 2 else { return false }
        let groupCounts = compressedParts.map(Self.ipv6GroupCount)
        guard groupCounts.allSatisfy({ $0 != nil }) else { return false }
        let groupCount = groupCounts.compactMap(\.self).reduce(0, +)

        return compressedParts.count == 2 ? groupCount < 8 : groupCount == 8
    }

    private static func ipv6GroupCount(_ part: String) -> Int? {
        if part.isEmpty {
            return 0
        }
        let groups = part.split(separator: ":", omittingEmptySubsequences: false)
        guard groups.allSatisfy({ group in
            (1...4).contains(group.utf8.count) && group.utf8.allSatisfy(Self.isASCIIHexDigit)
        }) else { return nil }
        return groups.count
    }

    private static func isASCIIHexDigit(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }

    private func hostAuthority(host: String, port: Int?) -> String {
        let authorityHost = host.contains(":") ? "[\(host)]" : host
        guard let port else { return authorityHost }
        return "\(authorityHost):\(port)"
    }

    private func validatedDecodedHost(for url: URL, policy: HostPolicy) -> String? {
        guard let host = Self.unambiguousDecodedHost(of: url) else { return nil }
        switch policy {
        case .allowAnyHTTPSHost:
            return host
        case .providerOwnedOnly:
            let isAllowed = self.allowedHosts.contains(host) || self.allowedDomainSuffixes.contains { suffix in
                host == suffix || host.hasSuffix(".\(suffix)")
            }
            return isAllowed ? host : nil
        }
    }

    /// The lowercased host, or nil when its encoded form could be read as a different authority.
    private static func unambiguousDecodedHost(of url: URL) -> String? {
        guard let decodedHost = url.host(percentEncoded: false)?.lowercased(),
              !decodedHost.isEmpty,
              !decodedHost.contains("%"),
              decodedHost.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              decodedHost.rangeOfCharacter(from: .controlCharacters) == nil,
              let encodedHost = url.host(percentEncoded: true)?.lowercased(),
              self.hostHasNoEncodedDelimiters(encodedHost, decodedHost: decodedHost, url: url)
        else { return nil }
        return decodedHost
    }

    private static func hostHasNoEncodedDelimiters(_ encodedHost: String, decodedHost: String, url: URL) -> Bool {
        if decodedHost.contains(":") {
            guard encodedHost == decodedHost,
                  let componentHost = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host,
                  componentHost.hasPrefix("["),
                  componentHost.hasSuffix("]")
            else { return false }

            let address = componentHost.dropFirst().dropLast()
            return !address.isEmpty && address.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." }
        }

        let decodedDelimiters = CharacterSet(charactersIn: "/\\?#@:")
        guard decodedHost.rangeOfCharacter(from: decodedDelimiters) == nil else { return false }

        let encodedDelimiters = ["%2f", "%5c", "%3f", "%23", "%40", "%3a"]
        return !encodedDelimiters.contains { encodedHost.contains($0) }
    }
}
