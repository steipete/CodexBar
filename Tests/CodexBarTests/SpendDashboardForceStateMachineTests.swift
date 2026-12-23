import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct SpendDashboardForceStateMachineTests {
    @Test
    func `A forced failures dominate stale capture and retain only trusted old rows`() async throws {
        let initial = Self.configuration(owner: "owner", revision: "R")
        let latest = Self.configuration(owner: "owner", revision: "L")
        let oldInputs = [
            Self.input(id: "claude", provider: .claude, cost: 3),
            Self.input(id: "codex:a", provider: .codex, cost: 5),
        ]
        let failedIDs: Set = ["claude", "codex:a"]
        let builder = SpendDashboardBuildScript([
            .init(mode: .refreshMissing, request: Self.request(initial, mode: .refreshMissing)),
            .init(
                mode: .forceRefresh,
                request: Self.request(
                    initial,
                    mode: .forceRefresh,
                    codexAccount: true)),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    latest,
                    mode: .captureOnly,
                    inputs: [
                        Self.input(id: "claude", provider: .claude, cost: 90),
                        Self.input(id: "codex:a", provider: .codex, cost: 90),
                    ])),
        ])
        let loader = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in await builder.next(mode) },
            loader: { request in await loader.load(request) })

        controller.update(configuration: initial)
        try await loader.waitForPendingCount(1)
        loader.resume(result: SpendDashboardLoadResult(inputs: oldInputs, failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        controller.refresh()
        try await loader.waitForPendingCount(1)
        controller.update(configuration: latest)
        loader.resume(result: SpendDashboardLoadResult(inputs: [], failedSourceIDs: failedIDs))
        await expectEventually { !controller.isRefreshing }

        #expect(builder.modes == [.refreshMissing, .forceRefresh, .captureOnly])
        #expect(loader.forces == [false, true])
        #expect(controller.failedSourceCount == 2)
        #expect(controller.model.groups.first?.totalCost == 8)
    }

    @Test
    func `B capture drift wins for providers while forced Codex success carries`() async throws {
        let initial = Self.configuration(owner: "owner", revision: "R")
        let latest = Self.configuration(owner: "owner", revision: "L")
        let builder = SpendDashboardBuildScript([
            .init(
                mode: .forceRefresh,
                request: Self.request(
                    initial,
                    mode: .forceRefresh,
                    confirmedEmptySourceIDs: ["claude"],
                    codexAccount: true)),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    latest,
                    mode: .captureOnly,
                    inputs: [Self.input(id: "claude", provider: .claude, cost: 7)])),
        ])
        let loader = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in await builder.next(mode) },
            loader: { request in await loader.load(request) })

        controller.update(configuration: initial, force: true)
        try await loader.waitForPendingCount(1)
        controller.update(configuration: latest)
        loader.resume(result: SpendDashboardLoadResult(
            inputs: [Self.input(id: "codex:a", provider: .codex, cost: 5)],
            failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        #expect(builder.modes == [.forceRefresh, .captureOnly])
        #expect(loader.forces == [true])
        #expect(controller.configuration == latest)
        #expect(controller.model.groups.first?.totalCost == 12)
    }

    @Test
    func `C same owner barrier churn repeats capture only and preserves failures`() async throws {
        let initial = Self.configuration(owner: "owner", revision: "R")
        let first = Self.configuration(owner: "owner", revision: "L")
        let second = Self.configuration(owner: "owner", revision: "M")
        let third = Self.configuration(owner: "owner", revision: "N")
        let latest = Self.configuration(owner: "owner", revision: "O")
        let firstCaptureGate = TestGate()
        defer { firstCaptureGate.open() }
        let secondCaptureGate = TestGate()
        defer { secondCaptureGate.open() }
        let thirdCaptureGate = TestGate()
        defer { thirdCaptureGate.open() }
        let builder = SpendDashboardBuildScript([
            .init(mode: .forceRefresh, request: Self.request(initial, mode: .forceRefresh)),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    first,
                    mode: .captureOnly,
                    confirmedEmptySourceIDs: ["claude"]),
                gate: firstCaptureGate),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    second,
                    mode: .captureOnly,
                    unavailableSourceIDs: ["claude"]),
                gate: secondCaptureGate),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    third,
                    mode: .captureOnly,
                    inputs: [Self.input(id: "claude", provider: .claude, cost: 3)]),
                gate: thirdCaptureGate),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    latest,
                    mode: .captureOnly,
                    confirmedEmptySourceIDs: ["claude"])),
        ])
        let loader = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in await builder.next(mode) },
            loader: { request in await loader.load(request) })

        controller.update(configuration: initial, force: true)
        try await loader.waitForPendingCount(1)
        controller.update(configuration: first)
        loader.resume(result: SpendDashboardLoadResult(inputs: [], failedSourceIDs: ["openai"]))
        await firstCaptureGate.waitForArrival()
        controller.update(configuration: second)
        firstCaptureGate.open()
        await secondCaptureGate.waitForArrival()
        controller.update(configuration: third)
        secondCaptureGate.open()
        await thirdCaptureGate.waitForArrival()
        controller.update(configuration: latest)
        thirdCaptureGate.open()
        await expectEventually { !controller.isRefreshing }

        #expect(builder.modes == [
            .forceRefresh,
            .captureOnly,
            .captureOnly,
            .captureOnly,
            .captureOnly,
        ])
        #expect(loader.forces == [true])
        #expect(controller.configuration == latest)
        #expect(controller.failedSourceCount == 1)
        #expect(controller.model.groups.isEmpty)
    }

    @Test
    func `D mandatory barrier catches delayed observation without later reload`() async throws {
        let initial = Self.configuration(owner: "owner", revision: "R")
        let latest = Self.configuration(owner: "owner", revision: "L")
        let builder = SpendDashboardBuildScript([
            .init(mode: .forceRefresh, request: Self.request(initial, mode: .forceRefresh)),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    latest,
                    mode: .captureOnly,
                    inputs: [Self.input(id: "claude", provider: .claude, cost: 7)])),
        ])
        let loader = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in await builder.next(mode) },
            loader: { request in await loader.load(request) })

        controller.update(configuration: initial, force: true)
        try await loader.waitForPendingCount(1)
        loader.resume(result: SpendDashboardLoadResult(
            inputs: [Self.input(id: "claude", provider: .claude, cost: 1)],
            failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        let settledGeneration = controller.generation
        controller.update(configuration: latest)
        await Task.yield()

        #expect(builder.modes == [.forceRefresh, .captureOnly])
        #expect(loader.forces == [true])
        #expect(controller.configuration == latest)
        #expect(controller.generation == settledGeneration)
        #expect(controller.model.groups.first?.totalCost == 7)
    }

    @Test
    func `E owner change during barrier discards carry and forces new owner`() async throws {
        let firstOwner = Self.configuration(owner: "owner-one", revision: "R")
        let firstOwnerLatest = Self.configuration(owner: "owner-one", revision: "S")
        let secondOwner = Self.configuration(owner: "owner-two", revision: "L")
        let learnedEmptyGate = TestGate()
        defer { learnedEmptyGate.open() }
        let oldBarrierGate = TestGate()
        defer { oldBarrierGate.open() }
        let builder = SpendDashboardBuildScript([
            .init(
                mode: .forceRefresh,
                request: Self.request(firstOwner, mode: .forceRefresh, codexAccount: true)),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    firstOwner,
                    mode: .captureOnly,
                    confirmedEmptySourceIDs: ["claude"]),
                gate: learnedEmptyGate),
            .init(
                mode: .captureOnly,
                request: Self.request(firstOwnerLatest, mode: .captureOnly),
                gate: oldBarrierGate),
            .init(mode: .forceRefresh, request: Self.request(secondOwner, mode: .forceRefresh)),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    secondOwner,
                    mode: .captureOnly,
                    inputs: [Self.input(id: "claude", provider: .claude, cost: 8)])),
        ])
        let loader = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in await builder.next(mode) },
            loader: { request in await loader.load(request) })

        controller.update(configuration: firstOwner, force: true)
        try await loader.waitForPendingCount(1)
        loader.resume(result: SpendDashboardLoadResult(
            inputs: [Self.input(id: "codex:a", provider: .codex, cost: 5)],
            failedSourceIDs: []))
        await learnedEmptyGate.waitForArrival()
        controller.update(configuration: firstOwnerLatest)
        learnedEmptyGate.open()
        await oldBarrierGate.waitForArrival()

        controller.update(configuration: secondOwner)
        try await loader.waitForPendingCount(1)
        loader.resume(result: SpendDashboardLoadResult(
            inputs: [Self.input(id: "claude", provider: .claude, cost: 7)],
            failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }
        oldBarrierGate.open()
        await Task.yield()

        #expect(builder.modes == [.forceRefresh, .captureOnly, .captureOnly, .forceRefresh, .captureOnly])
        #expect(loader.forces == [true, true])
        #expect(controller.configuration == secondOwner)
        #expect(controller.model.groups.first?.totalCost == 8)
        #expect(controller.model.groups.flatMap(\.providers).allSatisfy { $0.id != "codex:a" })
    }

    @Test
    func `F confirmed empty capture wins over forced provider success`() async throws {
        let configuration = Self.configuration(owner: "owner", revision: "R")
        let oldInput = Self.input(id: "claude", provider: .claude, cost: 4)
        let builder = SpendDashboardBuildScript([
            .init(mode: .refreshMissing, request: Self.request(configuration, mode: .refreshMissing)),
            .init(mode: .forceRefresh, request: Self.request(configuration, mode: .forceRefresh)),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    configuration,
                    mode: .captureOnly,
                    confirmedEmptySourceIDs: ["claude"])),
        ])
        let loader = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in await builder.next(mode) },
            loader: { request in await loader.load(request) })

        controller.update(configuration: configuration)
        try await loader.waitForPendingCount(1)
        loader.resume(result: SpendDashboardLoadResult(inputs: [oldInput], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        controller.refresh()
        try await loader.waitForPendingCount(1)
        loader.resume(result: SpendDashboardLoadResult(
            inputs: [Self.input(id: "claude", provider: .claude, cost: 6)],
            failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        #expect(builder.modes == [.refreshMissing, .forceRefresh, .captureOnly])
        #expect(loader.forces == [false, true])
        #expect(controller.model.groups.isEmpty)
        #expect(controller.failedSourceCount == 0)
    }

    @Test
    func `G forced Codex invalidation suppresses stale capture and retained row`() async throws {
        let configuration = Self.configuration(owner: "owner", revision: "R")
        let codexInput = Self.input(id: "codex:a", provider: .codex, cost: 4)
        let builder = SpendDashboardBuildScript([
            .init(mode: .refreshMissing, request: Self.request(configuration, mode: .refreshMissing)),
            .init(
                mode: .forceRefresh,
                request: Self.request(configuration, mode: .forceRefresh, codexAccount: true)),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    configuration,
                    mode: .captureOnly,
                    inputs: [Self.input(id: "codex:a", provider: .codex, cost: 99)])),
        ])
        let loader = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in await builder.next(mode) },
            loader: { request in await loader.load(request) })

        controller.update(configuration: configuration)
        try await loader.waitForPendingCount(1)
        loader.resume(result: SpendDashboardLoadResult(inputs: [codexInput], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        controller.refresh()
        try await loader.waitForPendingCount(1)
        loader.resume(result: SpendDashboardLoadResult(
            inputs: [],
            failedSourceIDs: ["codex:a"],
            invalidatedSourceIDs: ["codex:a"]))
        await expectEventually { !controller.isRefreshing }

        #expect(builder.modes == [.refreshMissing, .forceRefresh, .captureOnly])
        #expect(loader.forces == [false, true])
        #expect(controller.model.groups.isEmpty)
        #expect(controller.failedSourceCount == 1)
    }

    @Test
    func `H ordinary update uses refresh missing and one loader without barrier`() async throws {
        let configuration = Self.configuration(owner: "owner", revision: "R")
        let input = Self.input(id: "claude", provider: .claude, cost: 3)
        let builder = SpendDashboardBuildScript([
            .init(
                mode: .refreshMissing,
                request: Self.request(configuration, mode: .refreshMissing, inputs: [input])),
        ])
        let loader = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in await builder.next(mode) },
            loader: { request in await loader.load(request) })

        controller.update(configuration: configuration)
        try await loader.waitForPendingCount(1)
        loader.resume(result: SpendDashboardLoadResult(inputs: [input], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        #expect(builder.modes == [.refreshMissing])
        #expect(loader.forces == [false])
        #expect(controller.generation == 1)
        #expect(controller.model.groups.first?.totalCost == 3)
    }

    @Test
    func `I empty provider published during Codex scan clears retained spend without later reload`() async {
        let initial = Self.configuration(owner: "owner", revision: "R")
        let confirmedEmpty = Self.configuration(owner: "owner", revision: "E")
        let oldProviderInput = Self.input(id: "claude", provider: .claude, cost: 4)
        let codexInput = Self.input(id: "codex:a", provider: .codex, cost: 2)
        let builder = SpendDashboardBuildScript([
            .init(
                mode: .refreshMissing,
                request: Self.request(initial, mode: .refreshMissing, inputs: [oldProviderInput])),
            .init(
                mode: .forceRefresh,
                request: Self.request(
                    initial,
                    mode: .forceRefresh,
                    unavailableSourceIDs: ["claude"],
                    codexAccount: true)),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    confirmedEmpty,
                    mode: .captureOnly,
                    confirmedEmptySourceIDs: ["claude"])),
        ])
        let codexGate = TestGate()
        defer { codexGate.open() }
        let loaderRecorder = SpendDashboardStateLoadRecorder()
        let controller = SpendDashboardController(
            requestBuilder: { mode in await builder.next(mode) },
            loader: { request in
                await loaderRecorder.record(request)
                return await SpendDashboardSource.load(request, codexSnapshotLoader: { _ in
                    await codexGate.wait()
                    return codexInput.snapshot
                })
            })

        controller.update(configuration: initial)
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 4)

        controller.refresh()
        await codexGate.waitForArrival()
        controller.update(configuration: confirmedEmpty)
        codexGate.open()
        await expectEventually { !controller.isRefreshing }

        let settledGeneration = controller.generation
        let settledLoadCount = await loaderRecorder.count
        controller.update(configuration: confirmedEmpty)
        await Task.yield()

        #expect(builder.modes == [.refreshMissing, .forceRefresh, .captureOnly])
        #expect(settledLoadCount == 2)
        #expect(await loaderRecorder.count == settledLoadCount)
        #expect(controller.generation == settledGeneration)
        #expect(controller.configuration == confirmedEmpty)
        #expect(controller.failedSourceCount == 1)
        #expect(controller.model.groups.first?.totalCost == 2)
        #expect(controller.model.groups.flatMap(\.providers).map(\.id) == ["codex:a"])
    }

    @Test
    func `J forced empty survives unavailable capture churn without restoring old spend`() async {
        let initial = Self.configuration(owner: "owner", revision: "R")
        let unavailable = Self.configuration(owner: "owner", revision: "U")
        let latest = Self.configuration(owner: "owner", revision: "M")
        let oldProviderInput = Self.input(id: "claude", provider: .claude, cost: 4)
        let codexInput = Self.input(id: "codex:a", provider: .codex, cost: 2)
        let captureGate = TestGate()
        defer { captureGate.open() }
        let builder = SpendDashboardBuildScript([
            .init(
                mode: .refreshMissing,
                request: Self.request(initial, mode: .refreshMissing, inputs: [oldProviderInput])),
            .init(
                mode: .forceRefresh,
                request: Self.request(
                    initial,
                    mode: .forceRefresh,
                    confirmedEmptySourceIDs: ["claude"],
                    codexAccount: true)),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    unavailable,
                    mode: .captureOnly,
                    unavailableSourceIDs: ["claude"]),
                gate: captureGate),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    latest,
                    mode: .captureOnly,
                    unavailableSourceIDs: ["claude"])),
        ])
        let codexGate = TestGate()
        defer { codexGate.open() }
        let loaderRecorder = SpendDashboardStateLoadRecorder()
        let controller = SpendDashboardController(
            requestBuilder: { mode in await builder.next(mode) },
            loader: { request in
                await loaderRecorder.record(request)
                return await SpendDashboardSource.load(request, codexSnapshotLoader: { _ in
                    await codexGate.wait()
                    return codexInput.snapshot
                })
            })

        controller.update(configuration: initial)
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 4)

        controller.refresh()
        await codexGate.waitForArrival()
        controller.update(configuration: unavailable)
        codexGate.open()
        await captureGate.waitForArrival()
        controller.update(configuration: latest)
        captureGate.open()
        await expectEventually { !controller.isRefreshing }

        let settledGeneration = controller.generation
        controller.update(configuration: latest)
        await Task.yield()

        #expect(builder.modes == [.refreshMissing, .forceRefresh, .captureOnly, .captureOnly])
        #expect(await loaderRecorder.forces == [false, true])
        #expect(controller.generation == settledGeneration)
        #expect(controller.configuration == latest)
        #expect(controller.failedSourceCount == 1)
        #expect(controller.model.groups.first?.totalCost == 2)
        #expect(controller.model.groups.flatMap(\.providers).map(\.id) == ["codex:a"])
    }

    @Test
    func `K learned empty survives superseded capture then unavailable barrier`() async throws {
        let initial = Self.configuration(owner: "owner", revision: "R")
        let confirmedEmpty = Self.configuration(owner: "owner", revision: "E")
        let unavailable = Self.configuration(owner: "owner", revision: "U")
        let oldProviderInput = Self.input(id: "claude", provider: .claude, cost: 4)
        let forcedProviderInput = Self.input(id: "claude", provider: .claude, cost: 6)
        let learnedEmptyGate = TestGate()
        defer { learnedEmptyGate.open() }
        let builder = SpendDashboardBuildScript([
            .init(mode: .refreshMissing, request: Self.request(initial, mode: .refreshMissing)),
            .init(mode: .forceRefresh, request: Self.request(initial, mode: .forceRefresh)),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    confirmedEmpty,
                    mode: .captureOnly,
                    confirmedEmptySourceIDs: ["claude"]),
                gate: learnedEmptyGate),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    unavailable,
                    mode: .captureOnly,
                    unavailableSourceIDs: ["claude"])),
        ])
        let loader = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in await builder.next(mode) },
            loader: { request in await loader.load(request) })

        controller.update(configuration: initial)
        try await loader.waitForPendingCount(1)
        loader.resume(result: SpendDashboardLoadResult(inputs: [oldProviderInput], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        controller.refresh()
        try await loader.waitForPendingCount(1)
        controller.update(configuration: confirmedEmpty)
        loader.resume(result: SpendDashboardLoadResult(inputs: [forcedProviderInput], failedSourceIDs: []))
        await learnedEmptyGate.waitForArrival()
        controller.update(configuration: unavailable)
        learnedEmptyGate.open()
        await expectEventually { !controller.isRefreshing }

        let settledGeneration = controller.generation
        controller.update(configuration: unavailable)
        await Task.yield()

        #expect(builder.modes == [.refreshMissing, .forceRefresh, .captureOnly, .captureOnly])
        #expect(loader.forces == [false, true])
        #expect(controller.generation == settledGeneration)
        #expect(controller.configuration == unavailable)
        #expect(controller.failedSourceCount == 1)
        #expect(controller.model.groups.isEmpty)
    }

    @Test
    func `L fresh nonempty after empty survives later unavailable despite forced failure`() async throws {
        let initial = Self.configuration(owner: "owner", revision: "R")
        let confirmedEmpty = Self.configuration(owner: "owner", revision: "E")
        let fresh = Self.configuration(owner: "owner", revision: "N")
        let unavailable = Self.configuration(owner: "owner", revision: "U")
        let oldProviderInput = Self.input(id: "claude", provider: .claude, cost: 4)
        let freshProviderInput = Self.input(id: "claude", provider: .claude, cost: 7)
        let emptyGate = TestGate()
        defer { emptyGate.open() }
        let freshGate = TestGate()
        defer { freshGate.open() }
        let builder = SpendDashboardBuildScript([
            .init(mode: .refreshMissing, request: Self.request(initial, mode: .refreshMissing)),
            .init(mode: .forceRefresh, request: Self.request(initial, mode: .forceRefresh)),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    confirmedEmpty,
                    mode: .captureOnly,
                    confirmedEmptySourceIDs: ["claude"]),
                gate: emptyGate),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    fresh,
                    mode: .captureOnly,
                    inputs: [freshProviderInput]),
                gate: freshGate),
            .init(
                mode: .captureOnly,
                request: Self.request(
                    unavailable,
                    mode: .captureOnly,
                    unavailableSourceIDs: ["claude"])),
        ])
        let loader = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in await builder.next(mode) },
            loader: { request in await loader.load(request) })

        controller.update(configuration: initial)
        try await loader.waitForPendingCount(1)
        loader.resume(result: SpendDashboardLoadResult(inputs: [oldProviderInput], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        controller.refresh()
        try await loader.waitForPendingCount(1)
        controller.update(configuration: confirmedEmpty)
        loader.resume(result: SpendDashboardLoadResult(inputs: [], failedSourceIDs: ["claude"]))
        await emptyGate.waitForArrival()
        controller.update(configuration: fresh)
        emptyGate.open()
        await freshGate.waitForArrival()
        controller.update(configuration: unavailable)
        freshGate.open()
        await expectEventually { !controller.isRefreshing }

        let settledGeneration = controller.generation
        controller.update(configuration: unavailable)
        await Task.yield()

        #expect(builder.modes == [
            .refreshMissing,
            .forceRefresh,
            .captureOnly,
            .captureOnly,
            .captureOnly,
        ])
        #expect(loader.forces == [false, true])
        #expect(controller.generation == settledGeneration)
        #expect(controller.configuration == unavailable)
        #expect(controller.failedSourceCount == 1)
        #expect(controller.model.groups.first?.totalCost == 7)
        #expect(controller.model.groups.flatMap(\.providers).map(\.id) == ["claude"])
    }

    @Test
    func `M newer source publication supersedes failed force stale row`() async throws {
        let initial = Self.configuration(owner: "owner", revision: "claude:snapshot:1:old")
        let latest = Self.configuration(owner: "owner", revision: "claude:snapshot:2:fresh")
        let oldProviderInput = Self.input(id: "claude", provider: .claude, cost: 4)
        let freshProviderInput = Self.input(id: "claude", provider: .claude, cost: 7)
        let builder = SpendDashboardBuildScript([
            .init(
                mode: .refreshMissing,
                request: Self.request(initial, mode: .refreshMissing, inputs: [oldProviderInput])),
            .init(mode: .forceRefresh, request: Self.request(initial, mode: .forceRefresh)),
            .init(
                mode: .captureOnly,
                request: Self.request(latest, mode: .captureOnly, inputs: [freshProviderInput])),
        ])
        let loader = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in await builder.next(mode) },
            loader: { request in await loader.load(request) })

        controller.update(configuration: initial)
        try await loader.waitForPendingCount(1)
        loader.resume(result: SpendDashboardLoadResult(inputs: [oldProviderInput], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        controller.refresh()
        try await loader.waitForPendingCount(1)
        loader.resume(result: SpendDashboardLoadResult(inputs: [], failedSourceIDs: ["claude"]))
        await expectEventually { !controller.isRefreshing }

        #expect(builder.modes == [.refreshMissing, .forceRefresh, .captureOnly])
        #expect(loader.forces == [false, true])
        #expect(controller.configuration == latest)
        #expect(controller.failedSourceCount == 1)
        #expect(controller.model.groups.first?.totalCost == 7)
        #expect(controller.model.groups.flatMap(\.providers).map(\.id) == ["claude"])
    }

    private static func configuration(owner: String, revision: String) -> SpendDashboardConfiguration {
        SpendDashboardConfiguration(
            costUsageEnabled: true,
            providerIDs: [UsageProvider.codex.rawValue, UsageProvider.claude.rawValue],
            codexAccountIdentities: ["a|\(owner)"],
            sourceOwnershipFingerprints: ["claude:\(owner)"],
            sourceRevisions: [revision])
    }

    private static func request(
        _ configuration: SpendDashboardConfiguration,
        mode: SpendDashboardRequestBuildMode,
        inputs: [SpendDashboardModel.ProviderInput] = [],
        unavailableSourceIDs: Set<String> = [],
        confirmedEmptySourceIDs: Set<String> = [],
        codexAccount: Bool = false) -> SpendDashboardLoadRequest
    {
        SpendDashboardLoadRequest(
            configuration: configuration,
            capturedInputs: inputs,
            unavailableSourceIDs: unavailableSourceIDs,
            confirmedEmptySourceIDs: confirmedEmptySourceIDs,
            codexRequests: codexAccount ? [self.codexRequest()] : [],
            now: Date(timeIntervalSince1970: 1_784_179_200),
            force: mode.forcesLoader)
    }

    private static func codexRequest() -> CodexSpendScanRequest {
        CodexSpendScanRequest(
            id: "a",
            displayName: "Codex",
            source: .profileHome(path: "/synthetic/codex-a"),
            homePath: "/synthetic/codex-a",
            authFingerprint: nil,
            authFileWasReadable: false,
            cacheIdentity: "synthetic-a")
    }

    private static func input(
        id: String,
        provider: UsageProvider,
        cost: Double) -> SpendDashboardModel.ProviderInput
    {
        let entry = CostUsageDailyReport.Entry(
            date: "2026-07-15",
            inputTokens: nil,
            outputTokens: nil,
            totalTokens: 10,
            costUSD: cost,
            modelsUsed: nil,
            modelBreakdowns: nil)
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: 10,
            last30DaysCostUSD: cost,
            daily: [entry],
            updatedAt: Date(timeIntervalSince1970: 1_784_179_200))
        return SpendDashboardModel.ProviderInput(
            id: id,
            provider: provider,
            displayName: provider.rawValue,
            modelProviderName: provider == .codex ? "Codex" : nil,
            snapshot: snapshot)
    }
}

@MainActor
private final class SpendDashboardBuildScript {
    struct Step {
        let mode: SpendDashboardRequestBuildMode
        let request: SpendDashboardLoadRequest
        let gate: TestGate?

        init(
            mode: SpendDashboardRequestBuildMode,
            request: SpendDashboardLoadRequest,
            gate: TestGate? = nil)
        {
            self.mode = mode
            self.request = request
            self.gate = gate
        }
    }

    private var steps: [Step]
    private(set) var modes: [SpendDashboardRequestBuildMode] = []

    init(_ steps: [Step]) {
        self.steps = steps
    }

    func next(_ mode: SpendDashboardRequestBuildMode) async -> SpendDashboardLoadRequest {
        guard !self.steps.isEmpty else {
            Issue.record("Unexpected dashboard build mode: \(mode)")
            return SpendDashboardLoadRequest(
                configuration: SpendDashboardConfiguration(
                    costUsageEnabled: false,
                    providerIDs: [],
                    codexAccountIdentities: []),
                capturedInputs: [],
                unavailableSourceIDs: [],
                codexRequests: [],
                now: Date(timeIntervalSince1970: 1_784_179_200),
                force: mode.forcesLoader)
        }
        let step = self.steps.removeFirst()
        self.modes.append(mode)
        #expect(mode == step.mode)
        if let gate = step.gate {
            await gate.wait()
        }
        return step.request
    }
}

private actor SpendDashboardStateLoadRecorder {
    private(set) var count = 0
    private(set) var forces: [Bool] = []

    func record(_ request: SpendDashboardLoadRequest) {
        self.count += 1
        self.forces.append(request.force)
    }
}
