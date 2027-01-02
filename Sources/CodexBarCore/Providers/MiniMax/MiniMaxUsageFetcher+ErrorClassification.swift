import Foundation

extension MiniMaxUsageFetcher {
    enum PermissionDeniedError: Error {
        case forbidden
        case planEnvelope(MiniMaxUsageError)
    }

    struct TokenPlanPermissionFallbackError: Error {
        let error: MiniMaxUsageError
    }

    struct PreservedLegacyOutageError: Error {
        let underlying: Error
    }

    static func isPlanPermissionBaseResponse(_ data: Data) -> Bool {
        guard let baseResponse = MiniMaxUsageParser.decodeBaseResponse(data: data),
              baseResponse.statusCode == 403,
              !MiniMaxUsageParser.isExplicitCredentialRejection(baseResponse)
        else { return false }
        return true
    }

    static func isLegacyFallbackEligibleBaseResponse(_ data: Data) -> Bool {
        guard let baseResponse = MiniMaxUsageParser.decodeBaseResponse(data: data),
              let status = baseResponse.statusCode,
              status != 0
        else { return false }
        let lower = (baseResponse.statusMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("cookie") || lower.contains("log in") || lower.contains("login")
    }

    static func isLegacyEndpointOutage(_ error: Error) -> Bool {
        if case .networkError = error as? MiniMaxUsageError {
            return true
        }
        if case let .apiError(message) = error as? MiniMaxUsageError,
           self.isTransientHTTPOutage(message)
        {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code != NSURLErrorCancelled
    }

    private static func isTransientHTTPOutage(_ message: String) -> Bool {
        guard let code = self.httpStatusCode(from: message) else { return false }
        return code == 408 || code == 429 || (500...599).contains(code)
    }

    private static func httpStatusCode(from message: String) -> Int? {
        guard let range = message.range(of: #"HTTP\s+(\d{3})"#, options: .regularExpression) else {
            return nil
        }
        let token = message[range].split(whereSeparator: \.isWhitespace).last
        return token.flatMap { Int($0) }
    }

    static func terminalPermissionDenial(_ error: Error? = nil, classify: Bool) -> Error {
        if case let .planEnvelope(usageError) = error as? PermissionDeniedError {
            if classify {
                return ProviderFetchClassifiedError(
                    kind: .permissionDenied,
                    message: usageError.localizedDescription)
            }
            return usageError
        }
        if classify {
            return ProviderFetchClassifiedError(
                kind: .permissionDenied,
                message: "MiniMax denied access to Coding Plan usage (HTTP 403). " +
                    "Check your Coding Plan access in your MiniMax account.")
        }
        return MiniMaxUsageError.invalidCredentials
    }

    static func classifiedFallbackError(for error: Error) -> Error {
        if let permissionError = error as? PermissionDeniedError {
            return self.terminalPermissionDenial(permissionError, classify: true)
        }
        if let tokenPlanError = error as? TokenPlanPermissionFallbackError {
            return self.classifiedFallbackError(for: tokenPlanError.error)
        }
        if let minimaxError = error as? MiniMaxUsageError {
            return switch minimaxError {
            case .networkError:
                ProviderFetchClassifiedError(kind: .networkFailure, message: minimaxError.localizedDescription)
            case .parseFailed:
                ProviderFetchClassifiedError(kind: .parseFailure, message: minimaxError.localizedDescription)
            case .apiError:
                ProviderFetchClassifiedError(kind: .apiFailure, message: minimaxError.localizedDescription)
            case .invalidCredentials:
                minimaxError
            }
        }
        if (error as NSError).domain == NSURLErrorDomain {
            return ProviderFetchClassifiedError(kind: .networkFailure, message: error.localizedDescription)
        }
        return ProviderFetchClassifiedError(kind: .apiFailure, message: error.localizedDescription)
    }

    static func responseConfirmsInvalidCredentials(_ data: Data) -> Bool {
        guard let baseResponse = MiniMaxUsageParser.decodeBaseResponse(data: data) else {
            return false
        }
        return MiniMaxUsageParser.isExplicitCredentialRejection(baseResponse)
    }
}
