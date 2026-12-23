import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct DoubaoCodingPlanCredentials: Sendable {
    public let accessKeyID: String
    public let secretAccessKey: String
    public let region: String
}

enum DoubaoVolcengineSigner {
    static func sign(
        request: inout URLRequest,
        body: Data,
        credentials: DoubaoCodingPlanCredentials,
        date: Date = Date())
    {
        let timestamp = RequestSignerV4.timestamp(date)
        let payloadHash = RequestSignerV4.sha256Hex(body)
        let headers = [
            "Content-Type": request.value(forHTTPHeaderField: "Content-Type")
                ?? "application/x-www-form-urlencoded; charset=utf-8",
            "Host": request.url?.host ?? "",
            "X-Content-Sha256": payloadHash,
            "X-Date": timestamp,
        ]
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let signer = RequestSignerV4(
            algorithm: "HMAC-SHA256",
            keyPrefix: "",
            terminator: "request",
            accessKeyID: credentials.accessKeyID,
            secretAccessKey: credentials.secretAccessKey,
            region: credentials.region,
            service: "ark")
        request.setValue(
            signer.authorization(
                for: request,
                signing: headers,
                payloadHash: payloadHash,
                timestamp: timestamp),
            forHTTPHeaderField: "Authorization")
    }
}
