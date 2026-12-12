import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The legacy OpenCode dashboard and Zen balance use the same SolidStart server-function protocol.
struct OpenCodeServerRequest {
    static let baseURL = URL(string: "https://opencode.ai")!
    static let workspacesServerID = "def39973159c7f0483d8793a822b8dbb10d067e12c65455fcb4608459ba0234f"
    static let billingServerID = "c83b78a614689c38ebee981f9b39a8b377716db85c1fd7dbab604adc02d3313d"
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36"

    let serverID: String
    let args: [String]?
    let method: String
    let referer: URL

    func urlRequest(cookieHeader: String, timeout: TimeInterval) throws -> URLRequest {
        let serverURL = Self.baseURL.appendingPathComponent("_server")
        let argsData = try self.args.map { try JSONSerialization.data(withJSONObject: $0, options: []) }
        var url = serverURL
        if self.method.uppercased() == "GET" {
            var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false)
            var queryItems = [URLQueryItem(name: "id", value: self.serverID)]
            if let argsData, self.args?.isEmpty == false,
               let encodedArgs = String(data: argsData, encoding: .utf8)
            {
                queryItems.append(URLQueryItem(name: "args", value: encodedArgs))
            }
            components?.queryItems = queryItems
            url = components?.url ?? serverURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = self.method
        request.timeoutInterval = timeout
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(self.serverID, forHTTPHeaderField: "X-Server-Id")
        request.setValue("server-fn:\(UUID().uuidString)", forHTTPHeaderField: "X-Server-Instance")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.baseURL.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue(self.referer.absoluteString, forHTTPHeaderField: "Referer")
        request.setValue("text/javascript, application/json;q=0.9, */*;q=0.8", forHTTPHeaderField: "Accept")
        if self.method.uppercased() != "GET", let argsData {
            request.httpBody = argsData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }
}
