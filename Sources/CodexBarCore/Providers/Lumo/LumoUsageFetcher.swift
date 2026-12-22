import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Ported from L-K-M/LLimit (Clients/LumoQuotaClient.swift), released under the Unlicense.

enum LumoUsageError: LocalizedError, Equatable {
    case missingCredential
    case invalidCredential
    case reconnect
    case rateLimited(retryAfterSeconds: TimeInterval?)
    case api(statusCode: Int)
    case invalidResponse
    case network

    static let signIn =
        "Sign in with Lumo Code, or set the single AUTH-<UID>=<value> cookie from lumo.proton.me as the Lumo cookie."

    var classified: ProviderFetchClassifiedError {
        switch self {
        case .missingCredential:
            ProviderFetchClassifiedError(kind: .missingCredential, message: Self.signIn)
        case .invalidCredential:
            ProviderFetchClassifiedError(
                kind: .missingCredential,
                message: "Enter only the AUTH-<UID>=<value> cookie from lumo.proton.me, or sign in with Lumo Code.")
        case .reconnect:
            ProviderFetchClassifiedError(
                kind: .authenticationExpired,
                message: "Lumo rejected the session. Sign in to Lumo Code again or paste a current AUTH cookie.")
        case let .rateLimited(retryAfterSeconds):
            ProviderFetchClassifiedError(
                kind: .rateLimited,
                message: "Lumo is rate limiting balance requests. Try again later.",
                retryAfterSeconds: retryAfterSeconds)
        case .api:
            ProviderFetchClassifiedError(
                kind: .apiFailure, message: "Lumo could not report the API credit balance. Try again later.")
        case .invalidResponse:
            ProviderFetchClassifiedError(
                kind: .parseFailure, message: "Lumo returned an invalid credit balance. Try again later.")
        case .network:
            ProviderFetchClassifiedError(
                kind: .networkFailure, message: "Could not reach Lumo. Check your connection and try again.")
        }
    }

    var errorDescription: String? {
        self.classified.message
    }
}

struct LumoUsageFetcher: Sendable {
    static let maximumResponseBytes = 65_536

    private let transport: any ProviderHTTPTransport

    init(transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) {
        self.transport = transport
    }

    func fetch(session: LumoSession, now: Date = Date()) async throws -> UsageSnapshot {
        let request = session.request()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await self.transport.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw LumoUsageError.network
        }
        guard let http = response as? HTTPURLResponse else { throw LumoUsageError.network }
        // Redirects are refused: a followed or blocked redirect means the session was not accepted.
        guard http.url == nil || http.url == request.url else { throw LumoUsageError.reconnect }
        switch http.statusCode {
        case 200:
            break
        case 300..<400, 401, 403:
            throw LumoUsageError.reconnect
        case 429:
            throw LumoUsageError.rateLimited(
                retryAfterSeconds: Self.retryAfterSeconds(http.value(forHTTPHeaderField: "Retry-After"), now: now))
        default:
            throw LumoUsageError.api(statusCode: http.statusCode)
        }
        let balance = try Self.parseBalance(data)
        return try Self.snapshot(balance: balance, now: now)
    }

    private struct CreditResponse: Decodable {
        let code: Int
        let balance: String

        enum CodingKeys: String, CodingKey {
            case code = "Code"
            case balance = "Balance"
        }
    }

    struct Balance: Equatable {
        let remaining: Double
        let display: String
    }

    /// Reads the remaining credit balance only. `AutoTopUp.SpendingLimit` caps purchases and is never a denominator.
    static func parseBalance(_ data: Data) throws -> Balance {
        guard data.count <= Self.maximumResponseBytes,
              let result = try? JSONDecoder().decode(CreditResponse.self, from: data),
              result.code == 1000,
              result.balance.utf8.count <= 64,
              result.balance.range(of: #"^-?[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil,
              let value = Double(result.balance), value.isFinite
        else { throw LumoUsageError.invalidResponse }
        let remaining = max(0, value)
        let amount = remaining == 0 ? "0" : result.balance.replacingOccurrences(
            of: #"(\.[0-9]*[1-9])0+$|\.0+$"#,
            with: "$1",
            options: .regularExpression)
        return Balance(remaining: remaining, display: "\(amount) \(remaining == 1 ? "credit" : "credits")")
    }

    static func snapshot(balance: Balance, now: Date) throws -> UsageSnapshot {
        let row = try ProviderDetailSection.Row(label: "Balance", value: balance.display)
        let section = try ProviderDetailSection(title: "API balance", rows: [row])
        return UsageSnapshot(
            primary: nil,
            secondary: nil,
            details: [section],
            updatedAt: now,
            identity: nil,
            dataConfidence: .exact)
    }

    static func retryAfterSeconds(_ raw: String?, now: Date) -> TimeInterval? {
        guard let value = SettingsValue.cleaned(raw) else { return nil }
        if value.allSatisfy(\.isNumber), let seconds = Double(value) { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let date = formatter.date(from: value) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }
}
