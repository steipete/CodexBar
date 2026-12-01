import Foundation

extension ProviderConfig {
    public var stepfunRegion: StepFunRegion {
        get { self.sanitizedRegion.flatMap(StepFunRegion.init(rawValue:)) ?? .chinaMainland }
        set { self.region = newValue.rawValue }
    }

    /// Manual Oasis-Token. Older builds stored this in `region`; keep a read fallback until
    /// normalization migrates the value into the redacted `secretKey` field.
    public var stepfunManualToken: String? {
        get {
            if let token = self.sanitizedSecretKey { return token }
            if let legacy = self.sanitizedRegion, StepFunRegion(rawValue: legacy) == nil {
                return legacy
            }
            return nil
        }
        set { self.secretKey = newValue }
    }

    public var stepfunLegacyTokenMigrated: Bool? {
        get { self.extensionValue(forKey: "stepfunLegacyTokenMigrated") }
        set { self.setExtensionValue(newValue, forKey: "stepfunLegacyTokenMigrated") }
    }

    public mutating func migrateStepFunLegacyTokenIfNeeded() {
        if self.sanitizedSecretKey == nil,
           let legacy = self.sanitizedRegion,
           StepFunRegion(rawValue: legacy) == nil
        {
            self.secretKey = legacy
            self.region = StepFunRegion.chinaMainland.rawValue
            self.stepfunLegacyTokenMigrated = true
        } else if self.sanitizedSecretKey != nil,
                  let legacy = self.sanitizedRegion,
                  StepFunRegion(rawValue: legacy) == nil
        {
            self.region = nil
        }
    }
}
