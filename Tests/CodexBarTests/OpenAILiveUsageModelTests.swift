import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct OpenAILiveUsageModelTests {
    @Test
    func `filter defaults to all models and retains absent selection after refresh`() async {
        let source = Source()
        let model = OpenAILiveUsageModel(environment: { [:] }, fetch: { _, minutes in
            try await source.fetch(minutes: minutes)
        })
        #expect(model.filter == .allModels)
        #expect(model.windowMinutes == 60)
        model.start()
        await model.waitForRefresh()
        #expect(model.snapshot != nil)
        model.filter = .model("absent-model")
        model.windowMinutes = 15
        await model.waitForRefresh()
        #expect(model.filter == .model("absent-model"))
        #expect(model.snapshot?.windowMinutes == 15)
        #expect(await source.ranges == [60, 15])
        model.stop()
        #expect(!model.isActive)
        #expect(model.nextRefreshAt == nil)
    }

    @Test
    func `switching credentials drops the previous organization's usage and filter`() async {
        let source = Source()
        var environment = ["OPENAI_ADMIN_KEY": "first-org-key"]
        let model = OpenAILiveUsageModel(
            environment: { environment },
            fetchLimits: { _ in .init(byModel: [:], projectsSampled: 0, truncated: false, fetchedAt: Date()) },
            fetch: { _, minutes in try await source.fetch(minutes: minutes) })
        model.start()
        await model.waitForRefresh()
        #expect(model.snapshot != nil)
        model.filter = .model("first-org-model")
        environment["OPENAI_ADMIN_KEY"] = "second-org-key"
        await source.setError(.apiFailure(500))
        model.refresh()
        #expect(model.snapshot == nil)
        #expect(model.filter == .allModels)
        await model.waitForRefresh()
        #expect(model.snapshot == nil)
        #expect(model.lastError != nil)
        model.stop()
    }

    @Test
    func `non-scope settings keep live usage and project caps`() async {
        let source = Source()
        let limitCalls = CallCounter()
        var environment = ["OPENAI_ADMIN_KEY": "org-key", "OPENAI_LIVE_MINUTES": "60"]
        let model = OpenAILiveUsageModel(
            environment: { environment },
            fetchLimits: { _ in
                await limitCalls.increment()
                return OpenAIOrgRateLimits(byModel: [:], projectsSampled: 1, truncated: false, fetchedAt: Date())
            },
            fetch: { _, minutes in try await source.fetch(minutes: minutes) })
        model.start()
        await model.waitForRefresh()
        await model.waitForLimitsRefresh()
        model.filter = .model("kept-model")
        environment["OPENAI_LIVE_MINUTES"] = "0"
        model.refresh()
        await model.waitForRefresh()
        await model.waitForLimitsRefresh()
        #expect(model.snapshot != nil)
        #expect(model.filter == .model("kept-model"))
        #expect(model.projectCaps != nil)
        #expect(await limitCalls.count == 1)
        model.stop()
    }

    @Test
    func `failed refresh preserves snapshot and backs off until success`() async {
        let source = Source()
        let model = OpenAILiveUsageModel(environment: { [:] }, fetch: { _, minutes in
            try await source.fetch(minutes: minutes)
        })
        model.start()
        await model.waitForRefresh()
        let good = model.snapshot
        await source.setError(.rateLimited)
        model.refresh()
        await model.waitForRefresh()
        #expect(model.snapshot == good)
        #expect(model.lastError != nil)
        #expect(model.isRateLimited)
        #expect(model.pollingInterval == 60)
        #expect(model.nextRefreshAt != nil)
        model.refresh()
        await model.waitForRefresh()
        #expect(model.pollingInterval == 120)
        await source.setError(nil)
        model.refresh()
        await model.waitForRefresh()
        #expect(model.pollingInterval == 30)
        #expect(model.lastError == nil)
        #expect(!model.isRateLimited)
        model.stop()
    }

    @Test
    func `polling doubles only for rate limits caps at five minutes and resets on success`() {
        #expect(OpenAILiveUsagePolling.interval(after: .rateLimited, previous: 30) == 60)
        #expect(OpenAILiveUsagePolling.interval(after: .rateLimited, previous: 120) == 240)
        #expect(OpenAILiveUsagePolling.interval(after: .rateLimited, previous: 240) == 300)
        #expect(OpenAILiveUsagePolling.interval(after: .rateLimited, previous: 300) == 300)
        #expect(OpenAILiveUsagePolling.interval(after: .apiFailure(500), previous: 60) == 60)
        #expect(OpenAILiveUsagePolling.interval(after: nil, previous: 300) == 30)
    }

    @Test
    func `menu entry follows configured credential availability without AppKit menus`() {
        let settings = testSettingsStore(
            suiteName: "OpenAILiveUsageModelTests", userDefaults: InMemoryUserDefaults())
        let provider = OpenAIAPIProviderImplementation()
        #expect(provider.liveUsageMenuEntries(settings: settings, environment: [:]).isEmpty)
        let entries = provider.liveUsageMenuEntries(settings: settings, environment: ["OPENAI_ADMIN_KEY": "test-key"])
        #expect(entries.count == 1)
        #expect(MenuDescriptor.MenuAction.openOpenAILiveUsage.systemImageName == "chart.bar.xaxis")
        if case let .action(title, action) = entries.first {
            #expect(title == L("Live Usage"))
            #expect(action == .openOpenAILiveUsage)
        } else {
            Issue.record("Expected Live Usage action")
        }
        settings[providerConfig: .openai, field: .apiKey] = "test-config-key"
        #expect(provider.liveUsageMenuEntries(settings: settings, environment: [:]).count == 1)
    }

    @Test
    func `menu entry honors a selected token account like refreshes do`() {
        let settings = testSettingsStore(
            suiteName: "OpenAILiveUsageModelTests.tokenAccount", userDefaults: InMemoryUserDefaults())
        let provider = OpenAIAPIProviderImplementation()
        #expect(provider.liveUsageMenuEntries(settings: settings, environment: [:]).isEmpty)
        settings.addTokenAccount(provider: .openai, label: "Org", token: "test-admin-key")
        #expect(provider.liveUsageMenuEntries(settings: settings, environment: [:]).count == 1)
    }

    @Test
    func `range changes coalesce in flight and closing rejects late results`() async {
        let requests = Requests()
        let model = OpenAILiveUsageModel(environment: { [:] }, fetch: { _, minutes in
            await requests.fetch(minutes: minutes)
        })
        model.start()
        await requests.gates[0].waitForArrival()
        model.refresh()
        model.windowMinutes = 15
        model.windowMinutes = 360
        #expect(await requests.ranges == [60])
        requests.gates[0].open()
        await requests.gates[1].waitForArrival()
        #expect(await requests.ranges == [60, 360])
        #expect(model.snapshot == nil)
        model.stop()
        requests.gates[1].open()
        await model.waitForRefresh()
        #expect(model.snapshot == nil)
        #expect(!model.isLoading)
        #expect(model.nextRefreshAt == nil)
        model.start()
        await requests.gates[2].waitForArrival()
        requests.gates[2].open()
        await model.waitForRefresh()
        #expect(model.snapshot?.windowMinutes == 360)
        model.stop()
    }

    private actor Requests {
        private(set) var ranges: [Int] = []
        let gates = [TestGate(), TestGate(), TestGate()]

        func fetch(minutes: Int) async -> OpenAILiveUsageSnapshot {
            let index = self.ranges.count
            self.ranges.append(minutes)
            if self.gates.indices.contains(index) {
                await self.gates[index].wait()
            } else {
                Issue.record("Unexpected live usage request")
            }
            return .init(minutes: [], windowMinutes: minutes, fetchedAt: Date(), projectID: nil)
        }
    }

    private actor CallCounter {
        private(set) var count = 0

        func increment() {
            self.count += 1
        }
    }

    private actor Source {
        var error: OpenAILiveUsageError?
        var ranges: [Int] = []

        func setError(_ error: OpenAILiveUsageError?) {
            self.error = error
        }

        func fetch(minutes: Int) throws -> OpenAILiveUsageSnapshot {
            self.ranges.append(minutes)
            if let error { throw error }
            return .init(minutes: [], windowMinutes: minutes, fetchedAt: Date(), projectID: nil)
        }
    }
}
