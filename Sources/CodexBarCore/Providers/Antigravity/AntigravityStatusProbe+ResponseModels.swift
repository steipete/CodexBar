import Foundation

struct UserStatusResponse: Decodable {
    let code: CodeValue?
    let message: String?
    let userStatus: UserStatus?
}

struct UserStatus: Decodable {
    let email: String?
    let planStatus: PlanStatus?
    let cascadeModelConfigData: ModelConfigData?
    let userTier: UserTier?
}

struct UserTier: Decodable {
    let id: String?
    let name: String?
    let description: String?

    var preferredName: String? {
        guard let value = self.name?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return value.isEmpty ? nil : value
    }
}

struct PlanStatus: Decodable {
    let planInfo: AntigravityPlanInfoSummary?
}

extension AntigravityPlanInfoSummary {
    var preferredName: String? {
        let candidates = [
            self.planDisplayName,
            self.displayName,
            self.productName,
            self.planName,
            self.planShortName,
        ]
        for candidate in candidates {
            guard let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            if !value.isEmpty { return value }
        }
        return nil
    }
}

struct ModelConfigData: Decodable {
    let clientModelConfigs: [ModelConfig]?
}

struct ModelConfig: Decodable {
    let label: String
    let modelOrAlias: ModelAlias
    let quotaInfo: QuotaInfo?
}

struct ModelAlias: Decodable {
    let model: String
}

struct QuotaInfo: Decodable {
    let remainingFraction: Double?
    let resetTime: String?
}

struct CodeValue: Decodable {
    let failure: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int.self) {
            self.failure = value == 0 ? nil : String(value)
            return
        }
        if let value = try? container.decode(String.self) {
            self.failure = ["ok", "success", "0"].contains(value.lowercased()) ? nil : value
            return
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported code type")
    }
}
