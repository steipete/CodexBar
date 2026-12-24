import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeKeychainOverrideIsolationTests {
    @Test
    func `keychain overrides stay isolated across concurrent tasks`() async {
        let expected = [Data([0x01]), Data([0x02])]
        let barrier = TestGate()
        let observed = await withTaskGroup(of: Data?.self, returning: [Data].self) { group in
            for data in expected {
                group.addTask {
                    await ClaudeOAuthCredentialsStore.withClaudeKeychainOverridesForTesting(
                        data: data,
                        fingerprint: nil)
                    {
                        await barrier.wait()
                        return ClaudeOAuthCredentialsStore.taskClaudeKeychainDataOverride
                    }
                }
            }

            await barrier.waitForArrival(2)
            barrier.open()
            var values: [Data] = []
            for await value in group {
                if let value {
                    values.append(value)
                }
            }
            return values
        }

        #expect(Set(observed) == Set(expected))
        #expect(ClaudeOAuthCredentialsStore.taskClaudeKeychainDataOverride == nil)
    }
}
