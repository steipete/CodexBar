import CodexBarCore
import Foundation
import Observation

/// Window-local state for the opt-in Codex Workspaces inspector.
///
/// The model deliberately owns only transient presentation state. Snapshot
/// loading remains with `CostUsageFetcher`; settings and cache ownership stay
/// outside the window so this view cannot accidentally mutate shared state.
@MainActor
@Observable
final class CodexWorkspacesInspectorModel {
    enum LoadReason: Equatable {
        case initial
        case inspectorDetail
        case refresh
    }

    struct Configuration: Sendable, Equatable {
        let codexHomePath: String?
        let scopeSignature: String
        let historyDays: Int
        let hidePersonalInfo: Bool
    }

    typealias CachedSnapshotLoader = @Sendable (Configuration) async -> CodexLocalProjectUsageSnapshot?
    typealias SnapshotLoader = @Sendable (
        Configuration,
        Bool,
        @escaping @Sendable (CodexLocalProjectUsageIndexProgress) -> Void)
        async throws -> CodexLocalProjectUsageSnapshot
    typealias ProjectIDRanker = @Sendable (CodexLocalProjectUsageSnapshot) -> [String]

    private(set) var snapshot: CodexLocalProjectUsageSnapshot?
    private(set) var progress: CodexLocalProjectUsageIndexProgress?
    private(set) var isLoading = false
    private(set) var loadReason: LoadReason?
    private(set) var hasLoadFailure = false
    private(set) var selectedProjectID: String?
    private(set) var selectedSessionID: String?

    private var configuration: Configuration
    @ObservationIgnored private let cachedSnapshotLoader: CachedSnapshotLoader
    @ObservationIgnored private let snapshotLoader: SnapshotLoader
    @ObservationIgnored private let projectIDRanker: ProjectIDRanker
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var requestGeneration = 0

    var hidesPersonalInfo: Bool {
        self.configuration.hidePersonalInfo
    }

    convenience init(
        configuration: Configuration,
        fetcher: CostUsageFetcher = CostUsageFetcher())
    {
        self.init(
            configuration: configuration,
            cachedSnapshotLoader: { configuration in
                await fetcher.loadCachedCodexLocalProjectUsageSnapshot(
                    codexHomePath: configuration.codexHomePath,
                    historyDays: configuration.historyDays,
                    hidePersonalInfo: configuration.hidePersonalInfo)
            },
            snapshotLoader: { configuration, forceRefresh, progress in
                try await fetcher.loadCodexLocalProjectUsageSnapshot(
                    forceRefresh: forceRefresh,
                    codexHomePath: configuration.codexHomePath,
                    historyDays: configuration.historyDays,
                    hidePersonalInfo: configuration.hidePersonalInfo,
                    progress: progress)
            })
    }

    init(
        configuration: Configuration,
        cachedSnapshotLoader: @escaping CachedSnapshotLoader,
        snapshotLoader: @escaping SnapshotLoader,
        projectIDRanker: @escaping ProjectIDRanker = { snapshot in
            CodexWorkspacesInspectorPresentation.projection.rankedProjects(snapshot.projects).map(\.id)
        })
    {
        self.configuration = configuration
        self.cachedSnapshotLoader = cachedSnapshotLoader
        self.snapshotLoader = snapshotLoader
        self.projectIDRanker = projectIDRanker
    }

    deinit {
        self.loadTask?.cancel()
    }

    /// Starts the normal cache-first open path. Repeated view updates share the
    /// active task, and reopening valid content does not begin an equivalent scan.
    /// Outdated content loads again, so closing the window early cannot keep old prices.
    func load() {
        guard self.loadTask == nil, self.snapshot?.isOutdated != false else { return }
        self.beginLoad(forceRefresh: false)
    }

    /// Bypasses the cache path and asks the fetcher to rescan source data.
    func refresh() {
        guard self.loadTask == nil else { return }
        self.beginLoad(forceRefresh: true)
    }

    /// Cancels only this window's request. Previously displayed content remains
    /// useful while a later load is pending or after a cancellation.
    func cancelLoading() {
        self.requestGeneration &+= 1
        self.loadTask?.cancel()
        self.finishLoading()
    }

    /// Configuration identifies a privacy and source scope boundary. Clearing
    /// immediately prevents a previous account or privacy mode from rendering
    /// while the next scope loads.
    func updateConfiguration(_ configuration: Configuration) {
        guard configuration != self.configuration else { return }

        self.cancelLoading()
        self.configuration = configuration
        self.snapshot = nil
        self.hasLoadFailure = false
        self.selectedProjectID = nil
        self.selectedSessionID = nil
    }

    func selectProject(id: String?) {
        if id != self.selectedProjectID {
            self.selectedSessionID = nil
        }
        self.selectedProjectID = id
        self.reconcileSelections()
    }

    func selectSession(id: String?) {
        guard let id, let snapshot else {
            self.selectedSessionID = nil
            return
        }
        self.selectedSessionID = self.containsSession(id, in: snapshot) ? id : nil
    }

    func waitForCurrentLoad() async {
        await self.loadTask?.value
    }

    private func beginLoad(forceRefresh: Bool) {
        self.requestGeneration &+= 1
        let generation = self.requestGeneration
        let configuration = self.configuration
        let cachedSnapshotLoader = self.cachedSnapshotLoader
        let snapshotLoader = self.snapshotLoader

        self.isLoading = true
        self.loadReason = forceRefresh ? .refresh : .initial
        self.progress = nil
        self.hasLoadFailure = false

        self.loadTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.isCurrent(generation: generation, configuration: configuration) {
                    self.finishLoading()
                }
            }
            if !forceRefresh {
                let cached = await cachedSnapshotLoader(configuration)
                guard !Task.isCancelled else { return }
                if let cached, Self.hasInspectorDetail(cached) {
                    self?.publish(cached, generation: generation, configuration: configuration)
                    // Outdated content stays visible while one normal load replaces it.
                    guard cached.isOutdated else { return }
                } else if cached != nil, let self,
                          self.isCurrent(generation: generation, configuration: configuration)
                {
                    self.loadReason = .inspectorDetail
                }
            }

            do {
                let loaded = try await snapshotLoader(configuration, forceRefresh) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.isCurrent(generation: generation, configuration: configuration) else {
                            return
                        }
                        self.progress = progress
                    }
                }
                guard !Task.isCancelled else { return }
                self?.publish(loaded, generation: generation, configuration: configuration)
            } catch {
                guard !Task.isCancelled, let self,
                      self.isCurrent(generation: generation, configuration: configuration) else { return }
                // Error text may contain local paths or account details. Retain only the outcome.
                self.hasLoadFailure = true
            }
        }
    }

    private func publish(
        _ snapshot: CodexLocalProjectUsageSnapshot,
        generation: Int,
        configuration: Configuration)
    {
        guard self.isCurrent(generation: generation, configuration: configuration) else { return }
        guard Self.hasInspectorDetail(snapshot) else {
            self.hasLoadFailure = true
            return
        }
        self.snapshot = snapshot
        self.hasLoadFailure = false
        self.reconcileSelections()
    }

    private func finishLoading() {
        self.loadTask = nil
        self.isLoading = false
        self.loadReason = nil
        self.progress = nil
    }

    private func isCurrent(generation: Int, configuration: Configuration) -> Bool {
        generation == self.requestGeneration && configuration == self.configuration
    }

    private static func hasInspectorDetail(_ snapshot: CodexLocalProjectUsageSnapshot) -> Bool {
        guard snapshot.hasInspectorDetail else { return false }
        return snapshot.total.totalTokens == 0 || !snapshot.projects.isEmpty
    }

    func reconcileSelections(rankedProjectIDs: [String]? = nil) {
        guard let snapshot else { return }
        let projectIDs = self.projectIDs(in: snapshot, rankedProjectIDs: rankedProjectIDs)
        guard !projectIDs.isEmpty else {
            self.selectedProjectID = nil
            self.selectedSessionID = nil
            return
        }

        if !projectIDs.contains(self.selectedProjectID ?? "") {
            self.selectedProjectID = projectIDs.first
        }

        if let selected = self.selectedSessionID, !self.containsSession(selected, in: snapshot) {
            self.selectedSessionID = nil
        }
    }

    private func projectIDs(
        in snapshot: CodexLocalProjectUsageSnapshot,
        rankedProjectIDs: [String]? = nil) -> [String]
    {
        let projectIDs = snapshot.projects.map(\.id)
        let availableIDs = Set(projectIDs)
        var seenIDs = Set<String>()
        let rankedIDs = (rankedProjectIDs ?? self.projectIDRanker(snapshot)).filter {
            availableIDs.contains($0) && seenIDs.insert($0).inserted
        }
        return rankedIDs + projectIDs.filter { seenIDs.insert($0).inserted }
    }

    private func containsSession(_ id: String, in snapshot: CodexLocalProjectUsageSnapshot) -> Bool {
        guard let projectID = self.selectedProjectID else { return false }
        var indexed = false
        for session in snapshot.sessions where session.projectId == projectID {
            if session.id == id { return true }
            indexed = true
        }
        return !indexed && snapshot.projects.contains { project in
            project.id == projectID && project.topSessions.contains { $0.projectId == projectID && $0.id == id }
        }
    }
}
