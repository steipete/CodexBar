import Foundation

public enum QoderWebSite: CaseIterable, Sendable {
    case international
    case china

    public var dashboardURL: URL {
        URL(string: "\(self.webOrigin)/account/usage")!
    }

    var webOrigin: String {
        switch self {
        case .international: "https://qoder.com"
        case .china: "https://qoder.com.cn"
        }
    }
}

enum QoderCookieRouting {
    /// Only unrecognized input may fall through to the next capture format.
    private enum ManualCookieRoute {
        case site(QoderWebSite)
        case invalid
    }

    static func site(forManualCookieHeader rawHeader: String?) -> QoderWebSite? {
        guard let rawHeader else { return .international }
        if let route = self.curlRequestRoute(rawHeader) ?? self.httpRequestRoute(rawHeader) {
            guard case let .site(site) = route else { return nil }
            return site
        }

        var routedSite: QoderWebSite?
        for part in rawHeader.split(separator: ";") {
            let pieces = part.split(separator: "=", maxSplits: 1)
            guard pieces.count == 2,
                  pieces[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "domain"
            else { continue }
            let value = pieces[1]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard let site = self.site(forHost: value), routedSite == nil || routedSite == site else { return nil }
            routedSite = site
        }
        return routedSite ?? .international
    }

    private static func httpRequestRoute(_ rawHeader: String) -> ManualCookieRoute? {
        let lines = rawHeader.split(whereSeparator: \.isNewline)
        var requestSite: QoderWebSite?
        var sawRequestLine = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }

            let method = parts[0].lowercased()
            guard ["get", "post", "put", "patch", "delete", "head", "options"].contains(method) else {
                if method == "trace" || method == "connect" { return .invalid }
                if parts.count >= 3, parts[2].lowercased().hasPrefix("http/"),
                   parts[0].allSatisfy({ $0.isASCII && $0.isLetter }) { return .invalid }
                continue
            }

            guard !sawRequestLine else { return .invalid }
            sawRequestLine = true
            if !parts[1].hasPrefix("/") {
                guard let site = self.site(forURLText: String(parts[1])) else { return .invalid }
                requestSite = site
            }
        }

        guard sawRequestLine else { return nil }
        for line in lines {
            let pieces = line.split(separator: ":", maxSplits: 1)
            guard pieces.count == 2,
                  pieces[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "host"
            else { continue }
            guard let site = self.site(forHost: String(pieces[1])),
                  requestSite == nil || requestSite == site else { return .invalid }
            requestSite = site
        }
        return requestSite.map(ManualCookieRoute.site) ?? .invalid
    }

    private static func curlRequestRoute(_ rawHeader: String) -> ManualCookieRoute? {
        guard let preprocessedHeader = self.preprocessedCurlShellText(rawHeader) else {
            return self.containsCurlExecutableText(rawHeader) ? .invalid : nil
        }

        let tokens = self.shellTokens(preprocessedHeader)
        let command = tokens.drop(while: self.isShellAssignment)
        guard let executable = command.first, self.isCurlExecutableToken(executable) else {
            return tokens.contains(where: self.isCurlExecutableToken) ? .invalid : nil
        }

        let arguments = command.dropFirst()
        guard let site = self.curlTarget(arguments), self.curlHeadersMatch(arguments, site: site) else {
            return .invalid
        }
        return .site(site)
    }

    /// Accept one URL, either immediately after curl or explicitly supplied with --url.
    /// Inspect all tokens, including option values, for ambiguous additional targets.
    private static func curlTarget(_ arguments: ArraySlice<String>) -> QoderWebSite? {
        var target: QoderWebSite?
        var tokens = arguments.indices.makeIterator()
        while let index = tokens.next() {
            let token = arguments[index]
            let option = token.lowercased()
            let site: QoderWebSite?
            if option == "--url" {
                guard let value = tokens.next() else { return nil }
                site = self.site(forURLText: arguments[value])
            } else if option.hasPrefix("--url=") {
                site = self.site(forURLText: String(token.dropFirst("--url=".count)))
            } else if let host = self.host(forURLText: token) {
                guard index == arguments.startIndex else { return nil }
                site = self.site(forHost: host)
            } else {
                continue
            }
            guard target == nil, let site else { return nil }
            target = site
        }
        return target
    }

    private static func curlHeadersMatch(_ arguments: ArraySlice<String>, site: QoderWebSite) -> Bool {
        var tokens = arguments.makeIterator()
        while let token = tokens.next() {
            let option = token.lowercased()
            let header: String?
            if option == "--config" || option.hasPrefix("--config=") ||
                option.hasPrefix("--expand-") || option == "--location-trusted"
            {
                return false
            } else if option == "--header" {
                header = tokens.next()
            } else if option.hasPrefix("--header=") {
                header = String(token.dropFirst("--header=".count))
            } else if token.hasPrefix("-"), !token.hasPrefix("--") {
                let flags = token.dropFirst()
                guard !flags.contains("K") else { return false }
                guard let index = flags.firstIndex(of: "H") else { continue }
                guard flags[..<index].allSatisfy({ "fsSL".contains($0) }) else { return false }
                let attached = flags[flags.index(after: index)...]
                header = attached.isEmpty ? tokens.next() : String(attached)
            } else {
                continue
            }
            guard let header, self.curlHeaderMatches(header, site: site) else { return false }
        }
        return true
    }

    private static func curlHeaderMatches(_ header: String, site: QoderWebSite) -> Bool {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("@") else { return false }
        let pieces = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard pieces.count == 2 else {
            let name = trimmed.lowercased()
            return name != "host" && !name.hasPrefix("host ") && !name.hasPrefix("host\t") && !name.hasPrefix("host;")
        }
        let name = pieces[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name != "host" || self.site(forHost: String(pieces[1])) == site
    }

    private static func isCurlExecutableToken(_ token: String) -> Bool {
        guard !token.contains("="),
              !token.contains("://")
        else {
            return false
        }
        let executable = token.split(separator: "/").last.map(String.init) ?? token
        return executable.lowercased() == "curl"
    }

    private static func containsCurlExecutableText(_ text: String) -> Bool {
        if self.shellTokens(text).contains(where: self.isCurlExecutableToken) {
            return true
        }
        let pattern = #"(^|[\s;])(?:[^\s;=]+/)?curl($|[\s;])"#
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isShellAssignment(_ token: String) -> Bool {
        guard !token.contains(";"),
              let equals = token.firstIndex(of: "="),
              equals != token.startIndex
        else {
            return false
        }
        let name = token[..<equals]
        guard let first = name.first,
              first == "_" || first.isLetter
        else {
            return false
        }
        return name.allSatisfy { character in
            character == "_" || character.isLetter || character.isNumber
        }
    }

    private static func preprocessedCurlShellText(_ text: String) -> String? {
        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        var index = scalars.startIndex
        var quote: UnicodeScalar?

        while index < scalars.endIndex {
            let scalar = scalars[index]
            let nextIndex = scalars.index(after: index)

            if scalar == "\\" {
                if quote == nil {
                    if nextIndex < scalars.endIndex, scalars[nextIndex] == "\n" {
                        index = scalars.index(after: nextIndex)
                        continue
                    }
                    if nextIndex < scalars.endIndex, scalars[nextIndex] == "\r" {
                        let afterReturn = scalars.index(after: nextIndex)
                        if afterReturn < scalars.endIndex, scalars[afterReturn] == "\n" {
                            index = scalars.index(after: afterReturn)
                            continue
                        }
                    }
                }
                if quote != "'",
                   nextIndex < scalars.endIndex,
                   "'\"\\".unicodeScalars.contains(scalars[nextIndex])
                {
                    output.append(scalar)
                    output.append(scalars[nextIndex])
                    index = scalars.index(after: nextIndex)
                    continue
                }
                if quote == "\"" {
                    return nil
                }
            }

            guard scalar.value >= 0x20, scalar.value != 0x7F else { return nil }
            if quote == scalar {
                quote = nil
            } else if quote == nil, scalar == "'" || scalar == "\"" {
                quote = scalar
            } else if quote == nil, ";|&<>".unicodeScalars.contains(scalar) {
                return nil
            } else if quote != "'", scalar == "`" || self.isUnsupportedShellDollarExpansion(in: scalars, at: index) {
                return nil
            }

            output.append(scalar)
            index = nextIndex
        }
        return quote == nil ? String(output) : nil
    }

    private static func isUnsupportedShellDollarExpansion(in scalars: [UnicodeScalar], at index: Int) -> Bool {
        guard scalars[index] == "$" else { return false }
        let nextIndex = scalars.index(after: index)
        guard nextIndex < scalars.endIndex else { return false }

        let next = scalars[nextIndex]
        if next == "'" || next == "\"" || next == "(" || next == "{" || next == "[" {
            return true
        }
        if next == "_" || next.properties.isAlphabetic || (48...57).contains(Int(next.value)) {
            return true
        }
        return "*@#?$!-".unicodeScalars.contains(next)
    }

    private static func host(forURLText text: String) -> String? {
        let trimmed = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        let lowercased = trimmed.lowercased()
        guard lowercased.hasPrefix("https://") || lowercased.hasPrefix("http://") else { return nil }
        return URL(string: trimmed)?.host(percentEncoded: false)?.lowercased()
    }

    private static func site(forURLText text: String) -> QoderWebSite? {
        guard let host = self.host(forURLText: text) else { return nil }
        return self.site(forHost: host)
    }

    private static func site(forHost host: String) -> QoderWebSite? {
        var normalized = String(host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .lowercased()
            .trimmingPrefix("."))
        if let portSeparator = normalized.lastIndex(of: ":") {
            let port = normalized[normalized.index(after: portSeparator)...]
            let hostname = normalized[..<portSeparator]
            guard !hostname.contains(":"),
                  !port.isEmpty,
                  port.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let portNumber = Int(port),
                  (1...65535).contains(portNumber)
            else {
                return nil
            }
            normalized = String(hostname)
        }
        switch normalized {
        case "qoder.com", "www.qoder.com":
            return .international
        case "qoder.com.cn", "www.qoder.com.cn":
            return .china
        default:
            return nil
        }
    }

    private static func shellTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var isEscaped = false

        for character in text {
            if isEscaped {
                current.append(character)
                isEscaped = false
                continue
            }
            if character == "\\" {
                isEscaped = true
                continue
            }
            if let activeQuote = quote {
                if character == activeQuote {
                    quote = nil
                } else {
                    current.append(character)
                }
                continue
            }
            if character == "'" || character == "\"" {
                quote = character
                continue
            }
            if character.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                continue
            }
            current.append(character)
        }

        if isEscaped {
            current.append("\\")
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    static func site(for sourceLabel: String) -> QoderWebSite {
        sourceLabel == "qoder.com.cn" || sourceLabel.hasSuffix(" / qoder.com.cn") ? .china : .international
    }
}
