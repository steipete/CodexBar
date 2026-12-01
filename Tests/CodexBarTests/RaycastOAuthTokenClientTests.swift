import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct RaycastOAuthTokenClientTests {
    private static let now = Date(timeIntervalSince1970: 1_700_000_000)
    private static let accessToken = "ACCESS-SECRET-VALUE"
    private static let refreshToken = "REFRESH-SECRET-VALUE"

    @Test
    func `exchange posts the authorization code form in order`() async throws {
        let recorder = Recorder()
        let client = self.client(recorder: recorder, status: 200, body: Self.tokenBody(
            access: Self.accessToken,
            refresh: "rotated-refresh",
            expiresAt: "2026-12-30T17:23:38.112Z",
            expiresIn: 1,
            createdAt: 0))
        let credentials = try await client.exchange(
            code: "a+b&= c",
            verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
            redirectURI: "http://127.0.0.1:53682/callback")
        let request = try #require(recorder.all.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url == RaycastOAuthConfig.tokenURL)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        let fields = try Self.formFields(#require(request.httpBody))
        #expect(fields.keys == [
            "grant_type", "client_id", "code_verifier", "code", "redirect_uri",
        ])
        #expect(fields.values == [
            "authorization_code",
            RaycastOAuthConfig.clientID,
            "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
            "a+b&= c",
            "http://127.0.0.1:53682/callback",
        ])
        #expect(credentials.accessToken == Self.accessToken)
        #expect(credentials.refreshToken == "rotated-refresh")
        #expect(credentials.expiresAt == Self.iso("2026-12-30T17:23:38.112Z"))
        #expect(credentials.scope == "read write")
        #expect(credentials.username == "ada")
        #expect(credentials.email == "ada@example.com")
        #expect(credentials.name == "Ada Lovelace")
        #expect(credentials.displayIdentity == "ada")
    }

    @Test
    func `refresh posts the refresh token and keeps a rotated one`() async throws {
        let recorder = Recorder()
        let client = self.client(recorder: recorder, status: 200, body: Self.tokenBody(
            access: "access-new",
            refresh: "refresh-new"))
        let credentials = try await client.refresh(refreshToken: Self.refreshToken)
        let fields = try Self.formFields(#require(recorder.all.first?.httpBody))
        #expect(fields.keys == ["grant_type", "client_id", "refresh_token"])
        #expect(fields.values == ["refresh_token", RaycastOAuthConfig.clientID, Self.refreshToken])
        #expect(credentials.accessToken == "access-new")
        #expect(credentials.refreshToken == "refresh-new")
    }

    @Test
    func `refresh keeps the previous refresh token when the body omits one`() async throws {
        let body = """
        {"access_token":"access-new","token_type":"Bearer","expires_in":2592000,"scope":" "}
        """
        let client = self.client(status: 200, body: body)
        let credentials = try await client.refresh(refreshToken: Self.refreshToken)
        #expect(credentials.refreshToken == Self.refreshToken)
        #expect(credentials.scope == nil)
        #expect(credentials.expiresAt == Self.now.addingTimeInterval(2_592_000))
    }

    @Test
    func `created at plus expires in wins when expires at is absent`() async throws {
        let body = """
        {"access_token":"access","refresh_token":"refresh","created_at":1700000000,"expires_in":100}
        """
        let client = self.client(status: 200, body: body)
        let credentials = try await client.refresh(refreshToken: "refresh")
        #expect(credentials.expiresAt == Date(timeIntervalSince1970: 1_700_000_100))
    }

    @Test
    func `unparseable expires at falls through to created at`() async throws {
        let body = """
        {"access_token":"access","refresh_token":"refresh","expires_at":"not-a-date","created_at":10,"expires_in":5}
        """
        let client = self.client(status: 200, body: body)
        let credentials = try await client.refresh(refreshToken: "refresh")
        #expect(credentials.expiresAt == Date(timeIntervalSince1970: 15))
    }

    @Test(arguments: [
        (400, #"{"error":"invalid_grant"}"#),
        (401, ""),
        (400, #"{"error":"invalid_request"}"#),
        (403, #"{"error":"invalid_grant"}"#),
    ])
    func `rejected grants become invalidGrant`(status: Int, body: String) async {
        let client = self.client(
            status: status,
            body: body,
            contentType: status == 401 ? "text/html" : "application/json")
        await Self.expect(RaycastOAuthTokenError.invalidGrant) {
            _ = try await client.refresh(refreshToken: Self.refreshToken)
        }
    }

    @Test
    func `server failures stay http errors without the token`() async {
        let client = self.client(
            status: 500,
            body: "{\"error\":\"server_error\",\"access_token\":\"\(Self.accessToken)\"}")
        await Self.expect(RaycastOAuthTokenError.http(status: 500)) {
            _ = try await client.exchange(
                code: "code",
                verifier: "verifier",
                redirectURI: "https://example.com/callback")
        }
    }

    @Test
    func `a token body without an access token does not decode`() async {
        let client = self.client(status: 200, body: #"{"refresh_token":"refresh"}"#)
        await Self.expect(RaycastOAuthTokenError.decoding) {
            _ = try await client.refresh(refreshToken: Self.refreshToken)
        }
    }

    @Test
    func `exchange requires a refresh token`() async {
        let client = self.client(status: 200, body: #"{"access_token":"access","expires_in":10}"#)
        await Self.expect(RaycastOAuthTokenError.decoding) {
            _ = try await client.exchange(code: "code", verifier: "verifier", redirectURI: "https://example.com/cb")
        }
    }

    private func client(
        recorder: Recorder = Recorder(),
        status: Int,
        body: String,
        contentType: String = "application/json") -> RaycastOAuthTokenClient
    {
        RaycastOAuthTokenClient(
            transport: ProviderHTTPTransportHandler { request in
                recorder.append(request)
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: nil,
                    headerFields: ["Content-Type": contentType]))
                return (Data(body.utf8), response)
            },
            now: { Self.now })
    }

    private static func expect(_ expected: RaycastOAuthTokenError, _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("Expected \(expected)")
        } catch let error as RaycastOAuthTokenError {
            #expect(error == expected)
            let message = error.localizedDescription
            #expect(!message.contains(Self.accessToken))
            #expect(!message.contains(Self.refreshToken))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    private static func tokenBody(
        access: String,
        refresh: String,
        expiresAt: String? = nil,
        expiresIn: Double = 2_592_000,
        createdAt: Double? = nil) -> String
    {
        var fields = [
            "\"access_token\":\"\(access)\"",
            "\"refresh_token\":\"\(refresh)\"",
            "\"token_type\":\"Bearer\"",
            "\"scope\":\"read write\"",
            "\"expires_in\":\(expiresIn)",
            "\"data\":{\"username\":\"ada\",\"email\":\"ada@example.com\",\"name\":\"Ada Lovelace\",\"avatar\":\"https://example.invalid/a.png\"}",
        ]
        if let expiresAt {
            fields.append("\"expires_at\":\"\(expiresAt)\"")
        }
        if let createdAt {
            fields.append("\"created_at\":\(createdAt)")
        }
        return "{\(fields.joined(separator: ","))}"
    }

    /// Percent-decodes without treating `+` as a space. `FormURLEncoding` emits `%2B` for plus.
    private static func formFields(_ data: Data) -> (keys: [String], values: [String]) {
        guard let text = String(bytes: data, encoding: .utf8) else { return ([], []) }
        var keys: [String] = []
        var values: [String] = []
        for pair in text.split(separator: "&", omittingEmptySubsequences: false) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            keys.append(self.percentDecode(String(parts[0])))
            values.append(parts.count > 1 ? self.percentDecode(String(parts[1])) : "")
        }
        return (keys, values)
    }

    private static func percentDecode(_ value: String) -> String {
        var bytes: [UInt8] = []
        var scalars = value.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            if scalar == "%",
               let high = scalars.next(),
               let low = scalars.next(),
               let byte = UInt8(String(high) + String(low), radix: 16)
            {
                bytes.append(byte)
            } else {
                bytes.append(contentsOf: String(scalar).utf8)
            }
        }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    private static func iso(_ raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: raw)
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [URLRequest] = []

        func append(_ request: URLRequest) {
            self.lock.withLock { self.requests.append(request) }
        }

        var all: [URLRequest] {
            self.lock.withLock { self.requests }
        }
    }
}

struct RaycastPKCETests {
    @Test
    func `RFC 7636 appendix B challenge matches the verifier`() {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        #expect(RaycastPKCE.challenge(for: verifier) == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test
    func `generated verifiers are unpadded base64url`() {
        let first = RaycastPKCE.verifier()
        let second = RaycastPKCE.verifier()
        #expect(first.count == 86)
        #expect(second.count == 86)
        #expect(first != second)
        #expect(first.allSatisfy { character in
            character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_")
        })
    }
}
