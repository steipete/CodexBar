import Foundation

/// Shared parsing for "Copy as cURL" DevTools captures pasted by users into manual-auth provider
/// settings fields. Extracted from T3 Chat's original implementation (see #1830-era history) so
/// other web-cookie/bearer-token providers (e.g. ZoomMate) can reuse the exact same regex/shell
/// unescaping behavior instead of duplicating subtle parsing logic.
public enum CurlCaptureParser {
    /// Extracts the request URL from the standard DevTools "Copy as cURL" shape, where the URL is
    /// the first argument after `curl`. Returns `nil` for malformed captures or option-first forms.
    public static func requestURL(from raw: String) -> URL? {
        let pattern =
            #"(?s)(?:^|\s)curl\s+"# +
            #"(?:\$'((?:\\.|[^'\\])*)'|'([^']*)'|\"((?:\\.|[^\"\\])*)\"|([^\s\\]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let value = self.argument(in: match, raw: raw),
              let url = URL(string: value), url.scheme != nil, url.host != nil else { return nil }
        return url
    }

    /// Splits a raw cURL capture into the raw `-H "Name: Value"` / `--header 'Name: Value'` header
    /// field strings it contains, unescaping shell quoting (including ANSI-C `$'...'` strings).
    public static func headerFields(from raw: String) -> [String] {
        let pattern =
            #"(?s)(?:^|\s)(?:-H|--header)(?:\s+|=|(?=['"$]))"# +
            #"(?:\$'((?:\\.|[^'\\])*)'|'([^']*)'|"((?:\\.|[^"\\])*)"|(\S+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)).compactMap {
            self.argument(in: $0, raw: raw)
        }
    }

    /// Returns the value of the first header field whose name matches `name` (case-insensitive).
    public static func headerValue(named name: String, in fields: [String]) -> String? {
        for field in fields {
            guard let colon = field.firstIndex(of: ":") else { continue }
            let rawName = field[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            guard rawName.caseInsensitiveCompare(name) == .orderedSame else { continue }
            let value = field[field.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        return nil
    }

    /// Builds a `[canonicalHeaderName: value]` map from `fields`, keeping only headers whose
    /// lowercased name appears in `allowlist` (mapping lowercase name -> canonical HTTP header name).
    public static func forwardedHeaders(from fields: [String], allowlist: [String: String]) -> [String: String] {
        var headers: [String: String] = [:]
        for field in fields {
            guard let colon = field.firstIndex(of: ":") else { continue }
            let rawName = field[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = field[field.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawName.isEmpty, !value.isEmpty, let canonical = allowlist[rawName.lowercased()] else { continue }
            headers[canonical] = value
        }
        return headers
    }

    private static func argument(in match: NSTextCheckingResult, raw: String) -> String? {
        // Both patterns capture ANSI-C, single-quoted, double-quoted and bare arguments in this order.
        for index in 1..<match.numberOfRanges {
            guard let range = Range(match.range(at: index), in: raw) else { continue }
            let value = String(raw[range])
            return index == 2 ? value : self.unescapeShellSegment(value, ansi: index == 1)
        }
        return nil
    }

    private static func unescapeShellSegment(_ raw: String, ansi: Bool) -> String {
        var output = ""
        var characters = raw.makeIterator()
        while let character = characters.next() {
            guard character == "\\" else {
                output.append(character)
                continue
            }
            guard let next = characters.next() else { break }
            switch next {
            case "n" where ansi: output.append("\n")
            case "r" where ansi: output.append("\r")
            case "t" where ansi: output.append("\t")
            case "\n": break
            default: output.append(next)
            }
        }
        return output
    }
}
