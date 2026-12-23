import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Qwen Cloud transport that applies its OneConsole redirect policy per request.
///
/// Stop sign-in redirects so the caller can distinguish an expired session from an API error.
struct QwenCloudHTTPTransport: ProviderHTTPTransport {
    private static let sharedSession: URLSession = {
        let configuration = ProviderHTTPClient.defaultConfiguration()
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    let routing: OneConsoleCookieRouting

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let delegate = RedirectDelegate(routing: self.routing)
        return try await Self.sharedSession.proxyData(for: request, delegate: delegate)
    }

    private final class RedirectDelegate: NSObject, URLSessionTaskDelegate {
        private let routing: OneConsoleCookieRouting

        init(routing: OneConsoleCookieRouting) {
            self.routing = routing
        }

        func urlSession(
            _: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest) async -> URLRequest?
        {
            guard !response.isQwenLoginRedirect, let original = task.originalRequest,
                  ProviderNetworkProxy.allowsRedirect(from: response.url, to: request.url)
            else { return nil }
            return self.routing.redirectedRequest(
                forRedirectFrom: original,
                response: response,
                to: request)
        }
    }
}
