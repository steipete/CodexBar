import Foundation

/// Reads single settings from Codex's `config.toml`.
enum CodexConfigTOML {
    /// The string a root key holds. Root keys come before the first table; the same key inside a table such as
    /// `[profiles.<name>]` is a different setting. Text inside multiline strings is neither a key nor a table.
    static func rootString(_ key: String, in contents: String) -> String? {
        // Hardly any config sets these keys, and splitting a long one into lines is slow.
        guard contents.contains(key) else { return nil }
        let lines = contents.components(separatedBy: .newlines)
        var multilineQuote: Character?
        for (lineIndex, rawLine) in lines.enumerated() {
            if multilineQuote != nil {
                multilineQuote = Self.multilineQuote(afterScanning: rawLine, startingWith: multilineQuote)
                continue
            }
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else {
                continue
            }
            if line.hasPrefix("[") {
                return nil
            }
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2,
                  Self.matches(String(parts[0]), key: key)
            else {
                multilineQuote = Self.multilineQuote(afterScanning: rawLine, startingWith: nil)
                continue
            }
            return Self.tomlString(String(parts[1]), followingLines: lines.dropFirst(lineIndex + 1))
        }
        return nil
    }

    private static func matches(_ rawKey: String, key: String) -> Bool {
        let rawKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return rawKey == key || Self.tomlString(rawKey) == key
    }

    /// Only triple-quoted values can carry string state across TOML lines. A '#' inside
    /// either kind of quoted value is content, and only double quotes allow escapes.
    private static func multilineQuote(afterScanning line: String, startingWith initial: Character?) -> Character? {
        let characters = Array(line)
        var quote = initial
        var multiline = initial != nil
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if let delimiter = quote {
                if delimiter == "\"", character == "\\" {
                    index += 2
                    continue
                }
                if character == delimiter, !multiline || self.hasTripleQuote(delimiter, at: index, in: characters) {
                    quote = nil
                    index += multiline ? 3 : 1
                    continue
                }
            } else if character == "#" {
                break
            } else if character == "\"" || character == "'" {
                quote = character
                multiline = self.hasTripleQuote(character, at: index, in: characters)
                index += multiline ? 3 : 1
                continue
            }
            index += 1
        }
        return multiline ? quote : nil
    }

    private static func hasTripleQuote(_ quote: Character, at index: Int, in characters: [Character]) -> Bool {
        index + 2 < characters.count &&
            characters[index] == quote &&
            characters[index + 1] == quote &&
            characters[index + 2] == quote
    }

    private static func tomlString(
        _ rawValue: String,
        followingLines: ArraySlice<String> = [])
        -> String?
    {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("\"\"\"") || value.hasPrefix("'''") {
            let delimiter = value.hasPrefix("\"\"\"") ? "\"\"\"" : "'''"
            var fragments = [String(value.dropFirst(3))]
            fragments.append(contentsOf: followingLines)
            for index in fragments.indices {
                guard let end = fragments[index].range(of: delimiter) else { continue }
                fragments[index] = String(fragments[index][..<end.lowerBound])
                let startIndex = fragments.first?.isEmpty == true && index > 0 ? 1 : 0
                let content = fragments[startIndex...index].joined(separator: "\n")
                return delimiter == "'''" ? content : Self.decodeMultilineBasicString(content)
            }
            return nil
        }
        guard let quote = value.first, quote == "\"" || quote == "'" else { return nil }
        if quote == "'" {
            guard let end = value.dropFirst().firstIndex(of: "'") else { return nil }
            return String(value[value.index(after: value.startIndex)..<end])
        }

        var escaped = false
        for index in value.indices.dropFirst() {
            let character = value[index]
            if character == "\"", !escaped {
                return try? JSONDecoder().decode(String.self, from: Data(value[...index].utf8))
            }
            escaped = character == "\\" && !escaped
        }
        return nil
    }

    private static func decodeMultilineBasicString(_ value: String) -> String? {
        let scalars = Array(value.unicodeScalars)
        var result = ""
        var index = 0
        while index < scalars.count {
            guard scalars[index] == "\\" else {
                result.unicodeScalars.append(scalars[index])
                index += 1
                continue
            }

            index += 1
            guard index < scalars.count else { return nil }
            let escape = scalars[index]
            switch escape {
            case "b": result.append("\u{8}")
            case "t": result.append("\t")
            case "n": result.append("\n")
            case "f": result.append("\u{c}")
            case "r": result.append("\r")
            case "\"": result.append("\"")
            case "\\": result.append("\\")
            case "u", "U":
                let digitCount = escape == "u" ? 4 : 8
                let start = index + 1
                let end = start + digitCount
                guard end <= scalars.count,
                      let codePoint = UInt32(String(String.UnicodeScalarView(scalars[start..<end])), radix: 16),
                      let scalar = UnicodeScalar(codePoint)
                else { return nil }
                result.unicodeScalars.append(scalar)
                index = end - 1
            case " ", "\t", "\n":
                var whitespaceIndex = index
                while whitespaceIndex < scalars.count,
                      scalars[whitespaceIndex] == " " || scalars[whitespaceIndex] == "\t"
                {
                    whitespaceIndex += 1
                }
                guard whitespaceIndex < scalars.count, scalars[whitespaceIndex] == "\n" else { return nil }
                index = whitespaceIndex
                while index + 1 < scalars.count,
                      scalars[index + 1].properties.isWhitespace
                {
                    index += 1
                }
            default: return nil
            }
            index += 1
        }
        return result
    }
}
