import CodexBarCore
import Foundation
import Testing

struct PoeSettingsReaderTests {
    @Test
    func `api key trims quotes`() {
        let env = [PoeProviderDescriptor.spec.environmentKey: " 'poe-key' "]
        #expect(PoeProviderDescriptor.spec.apiKey(environment: env) == "poe-key")
    }
}
