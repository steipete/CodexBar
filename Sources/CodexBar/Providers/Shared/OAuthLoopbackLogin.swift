import AppKit
import Foundation

enum OAuthLoopbackLoginOutcome: Equatable, Sendable {
    case success(String?)
    case cancelled
    case timedOut
    case launchFailed(String)
    case failed(String)
}

enum OAuthLoopbackLoginError: Error, Equatable {
    case timedOut
    case launchFailed(String)
}

enum OAuthLoopbackLogin {
    typealias URLOpener = @Sendable (URL) async -> Bool

    /// Turns the shared callback verdict into a login outcome. `exchange` runs only for an accepted code.
    static func finish(
        _ callback: OAuthLoopbackCallback,
        missingState missingStateMessage: String,
        mismatchedState mismatchedStateMessage: String,
        missingCode missingCodeMessage: String,
        exchange: (_ code: String) async throws -> OAuthLoopbackLoginOutcome)
        async throws -> OAuthLoopbackLoginOutcome
    {
        switch callback.verdict {
        case let .accepted(code):
            try await exchange(code)
        case .rejected(.missingState):
            .failed(missingStateMessage)
        case .rejected(.mismatchedState):
            .failed(mismatchedStateMessage)
        case let .rejected(.providerError(error)):
            error == "access_denied" ? .cancelled : .failed(error)
        case .rejected(.missingCode):
            .failed(missingCodeMessage)
        }
    }

    static let openInBrowser: URLOpener = { url in
        await MainActor.run {
            NSWorkspace.shared.open(url)
        }
    }

    static func run(
        server: OAuthLoopbackServer,
        timeout: TimeInterval,
        openURL: URLOpener = Self.openInBrowser,
        makeAuthorizationURL: (_ redirectURL: URL) throws -> URL,
        onWaitingBrowser: () -> Void,
        complete: (_ callback: OAuthLoopbackCallback, _ redirectURL: URL) async throws -> OAuthLoopbackLoginOutcome)
        async -> OAuthLoopbackLoginOutcome
    {
        defer { server.stop() }
        do {
            let redirectURL = try await server.start()
            let authURL = try makeAuthorizationURL(redirectURL)
            onWaitingBrowser()
            let callback = try await Self.awaitCallback(
                server: server,
                authURL: authURL,
                timeout: timeout,
                openURL: openURL)
            server.stop()
            return try await complete(callback, redirectURL)
        } catch is CancellationError {
            return .cancelled
        } catch OAuthLoopbackLoginError.timedOut {
            return .timedOut
        } catch let OAuthLoopbackLoginError.launchFailed(url) {
            return .launchFailed(url)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Every exit path resumes the server's callback wait.
    static func awaitCallback(
        server: OAuthLoopbackServer,
        authURL: URL,
        timeout: TimeInterval,
        openURL: URLOpener) async throws -> OAuthLoopbackCallback
    {
        guard await openURL(authURL) else {
            throw OAuthLoopbackLoginError.launchFailed(authURL.absoluteString)
        }

        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: OAuthLoopbackCallback.self) { group in
                group.addTask {
                    try await server.waitForCallback()
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeout))
                    server.cancelCallbackWait(with: OAuthLoopbackLoginError.timedOut)
                    throw OAuthLoopbackLoginError.timedOut
                }
                defer { group.cancelAll() }
                guard let callback = try await group.next() else {
                    throw CancellationError()
                }
                return callback
            }
        } onCancel: {
            server.cancelCallbackWait(with: CancellationError())
        }
    }
}
