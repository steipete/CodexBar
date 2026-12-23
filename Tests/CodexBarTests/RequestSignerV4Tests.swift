import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Signatures recorded from the separate AWS and Volcengine signers this type replaced.
struct RequestSignerV4Tests {
    private static let date = Date(timeIntervalSince1970: 1_739_841_600)

    @Test
    func `AWS requests keep their recorded signature`() throws {
        var request = try URLRequest(url: #require(URL(string: "https://ce.us-east-1.amazonaws.com")))
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"a":1}"#.utf8)
        request.setValue("application/x-amz-json-1.1", forHTTPHeaderField: "Content-Type")
        BedrockAWSSigner.sign(
            request: &request,
            credentials: .init(accessKeyID: "AKIDEXAMPLE", secretAccessKey: "fixture-secret", sessionToken: "fixture"),
            region: "us-east-1",
            service: "ce",
            date: Self.date)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "AWS4-HMAC-SHA256 "
            + "Credential=AKIDEXAMPLE/20250218/us-east-1/ce/aws4_request, "
            + "SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date;x-amz-security-token, "
            + "Signature=e82ff6784db767734cb0666ecffc35017ad4f8d6ddfdb6f11956b11cbd9ce2cb")
    }

    @Test
    func `Volcengine requests keep their recorded signature`() throws {
        var request = try URLRequest(url: #require(
            URL(string: "https://open.volcengineapi.com/?Version=2024-01-01&Action=GetCodingPlanUsage")))
        request.httpMethod = "POST"
        DoubaoVolcengineSigner.sign(
            request: &request,
            body: Data(),
            credentials: .init(accessKeyID: "AKLTEXAMPLE", secretAccessKey: "fixture-secret", region: "cn-beijing"),
            date: Self.date)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "HMAC-SHA256 "
            + "Credential=AKLTEXAMPLE/20250218/cn-beijing/ark/request, "
            + "SignedHeaders=content-type;host;x-content-sha256;x-date, "
            + "Signature=cf5aff25b5cf33fd37484f64b817db1fab5d5dd2e8b0dcc957ed971705a3e8a8")
    }
}
