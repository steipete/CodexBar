import Foundation

enum CopilotUsageFixture {
    static func data(
        plan: String,
        quotas: [String: [String: Any]]? = nil,
        fields: [String: Any] = [:]) throws -> Data
    {
        var payload = fields
        payload["copilot_plan"] = plan
        payload["quota_snapshots"] = quotas
        return try JSONSerialization.data(withJSONObject: payload)
    }

    static func quota(
        _ id: String,
        entitlement: Any? = nil,
        remaining: Any? = nil,
        percent: Any? = nil,
        unlimited: Bool? = nil,
        credits: Any? = nil) -> [String: Any]
    {
        var payload: [String: Any] = ["quota_id": id]
        payload["entitlement"] = entitlement
        payload["remaining"] = remaining
        payload["percent_remaining"] = percent
        payload["unlimited"] = unlimited
        payload["credits_used"] = credits
        return payload
    }
}
