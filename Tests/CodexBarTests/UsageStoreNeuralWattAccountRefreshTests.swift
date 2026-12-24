import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

private actor NeuralWattAccountRefreshRecorder {
    private(set) var events: [String] = []
    let sleeping = TestGate()

    func record() { self.events.append("fetch") }

    func sleep(for duration: Duration) async {
        #expect(duration == .seconds(1))
        self.events.append("sleep")
        await self.sleeping.wait()
    }
}

private struct NeuralWattAccountRefreshStrategy: ProviderFetchStrategy {
    let recorder: NeuralWattAccountRefreshRecorder

    let id = "neuralwatt-account-refresh-test"
    let kind: ProviderFetchKind = .apiToken

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        await self.recorder.record()
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 25,
                windowMinutes: nil,
                resetsAt: nil,
                resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        return self.makeResult(usage: snapshot, sourceLabel: self.id)
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}

@MainActor
@Suite(.serialized)
struct UsageStoreNeuralWattAccountRefreshTests {
    @Test(.timeLimit(.minutes(1)))
    func `multi-account refresh respects Neuralwatt quota rate limit`() async throws {
        let recorder = NeuralWattAccountRefreshRecorder()
        let store = try Self.makeStore(recorder: recorder)
        let accounts = Self.addAccounts(to: store, count: 2)

        let task = Task {
            await store.refreshTokenAccounts(
                provider: .neuralwatt,
                accounts: accounts,
                sleep: { await recorder.sleep(for: $0) })
        }
        await recorder.sleeping.waitForArrival()
        #expect(await recorder.events == ["fetch", "sleep"])
        recorder.sleeping.open()
        await task.value
        #expect(await recorder.events == ["fetch", "sleep", "fetch"])
    }

    private static func makeStore(recorder: NeuralWattAccountRefreshRecorder) throws -> UsageStore {
        let settings = testSettingsStore(
            suiteName: "UsageStoreNeuralWattAccountRefreshTests-\(UUID().uuidString)",
            tokenAccountStore: InMemoryTokenAccountStore())
        settings.providerDetectionCompleted = true
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        let store = testUsageStore(settings: settings, environmentBase: [:])
        let baseSpec = try #require(store.providerSpecs[.neuralwatt])
        let baseDescriptor = baseSpec.descriptor
        let strategy = NeuralWattAccountRefreshStrategy(recorder: recorder)
        store.providerSpecs[.neuralwatt] = ProviderSpec(
            style: baseSpec.style,
            isEnabled: { true },
            descriptor: ProviderDescriptor(
                id: .neuralwatt,
                metadata: baseDescriptor.metadata,
                branding: baseDescriptor.branding,
                tokenCost: baseDescriptor.tokenCost,
                fetchPlan: ProviderFetchPlan(
                    sourceModes: [.auto, .api],
                    pipeline: ProviderFetchPipeline { _ in [strategy] }),
                cli: baseDescriptor.cli),
            makeFetchContext: baseSpec.makeFetchContext)
        return store
    }

    private static func addAccounts(to store: UsageStore, count: Int) -> [ProviderTokenAccount] {
        for index in 0..<count {
            store.settings.addTokenAccount(
                provider: .neuralwatt,
                label: "Account \(index)",
                token: "sk-\(index)")
        }
        return store.settings.tokenAccounts(for: .neuralwatt)
    }
}
