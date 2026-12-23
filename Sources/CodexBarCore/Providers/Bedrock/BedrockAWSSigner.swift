import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum BedrockAWSSigner {
    struct Credentials {
        let accessKeyID: String
        let secretAccessKey: String
        let sessionToken: String?
    }

    private static let signer = RequestSignerV4(
        algorithm: "AWS4-HMAC-SHA256", keyPrefix: "AWS4", terminator: "aws4_request")

    static func sign(
        request: inout URLRequest,
        credentials: Credentials,
        region: String,
        service: String,
        date: Date = Date())
    {
        let timestamp = RequestSignerV4.timestamp(date)
        let payloadHash = RequestSignerV4.sha256Hex(request.httpBody ?? Data())
        request.setValue(timestamp, forHTTPHeaderField: "X-Amz-Date")
        if let sessionToken = credentials.sessionToken {
            request.setValue(sessionToken, forHTTPHeaderField: "X-Amz-Security-Token")
        }
        request.setValue(request.url?.host ?? "", forHTTPHeaderField: "Host")
        request.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        request.setValue(
            self.signer.authorization(
                for: request,
                signing: request.allHTTPHeaderFields ?? [:],
                payloadHash: payloadHash,
                timestamp: timestamp,
                accessKeyID: credentials.accessKeyID,
                secretAccessKey: credentials.secretAccessKey,
                region: region,
                service: service),
            forHTTPHeaderField: "Authorization")
    }
}
