#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// AWS Signature V4 and Volcengine V4 build the same canonical request, scope and key chain.
/// They differ in the names below and in which headers the caller signs.
struct RequestSignerV4 {
    let algorithm: String
    let keyPrefix: String
    let terminator: String
    let accessKeyID: String
    let secretAccessKey: String
    let region: String
    let service: String

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter
    }()

    static func timestamp(_ date: Date) -> String {
        self.timestampFormatter.string(from: date)
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Returns the `Authorization` value for a request whose signed headers are already set.
    func authorization(
        for request: URLRequest,
        signing headers: [String: String],
        payloadHash: String,
        timestamp: String) -> String
    {
        // The server sorts headers by lower-cased name and recomputes, so an unsorted list yields HTTP 403.
        let headers = headers
            .map { (name: $0.key.lowercased(), value: $0.value.trimmingCharacters(in: .whitespaces)) }
            .sorted { $0.name < $1.name }
        let signedHeaders = headers.map(\.name).joined(separator: ";")
        let canonicalRequest = ([
            request.httpMethod ?? "GET",
            Self.canonicalPath(request.url),
            Self.canonicalQuery(request.url),
        ] + headers.map { "\($0.name):\($0.value)" } + ["", signedHeaders, payloadHash]).joined(separator: "\n")

        let scope = [String(timestamp.prefix(8)), self.region, self.service, self.terminator]
        let stringToSign = [
            self.algorithm,
            timestamp,
            scope.joined(separator: "/"),
            Self.sha256Hex(Data(canonicalRequest.utf8)),
        ].joined(separator: "\n")
        let signature = (scope + [stringToSign])
            .reduce(Data((self.keyPrefix + self.secretAccessKey).utf8)) { key, message in
                Data(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: key)))
            }
            .map { String(format: "%02x", $0) }.joined()
        return "\(self.algorithm) Credential=\(self.accessKeyID)/\(scope.joined(separator: "/")), "
            + "SignedHeaders=\(signedHeaders), Signature=\(signature)"
    }

    private static func canonicalPath(_ url: URL?) -> String {
        let path = url?.path ?? ""
        return path.isEmpty ? "/" : self.percentEncode(path, allowing: "-_.~/")
    }

    private static func canonicalQuery(_ url: URL?) -> String {
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return items
            .map { (self.percentEncode($0.name), self.percentEncode($0.value ?? "")) }
            .sorted { $0 < $1 }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "&")
    }

    private static func percentEncode(_ value: String, allowing extra: String = "-_.~") -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: extra))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}
