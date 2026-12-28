import AppKit
import CodexBarCore
import KeyboardShortcuts
import Observation
import QuartzCore
import Security
import SwiftUI

enum CodexBarLaunchMode: Equatable {
    case application
    case hookEvent

    static func resolve(arguments: [String]) -> Self {
        // Other CodexBar installations can leave this app path registered in ~/.codex/hooks.json.
        // Treat those invocations as a no-op before AppKit creates a second set of status items.
        arguments.dropFirst().contains("--hook-event") ? .hookEvent : .application
    }
}

@main
enum CodexBarEntryPoint {
    @MainActor
    static func main() {
        self.removeAllocatorEnvironmentOverride()
        // Packaging launch smoke check (#2738): force the resource loads that
        // trapped in 0.48.0 and exit before any AppKit/UI setup.
        if CodexBarCoreResourceSmoke.isRequested() {
            exit(CodexBarCoreResourceSmoke.run())
        }
        // Keychain ACL inspection subprocess: answer one request and exit before any AppKit/UI setup.
        if KeychainACLInspectionSubprocess.isRequested() {
            KeychainAccessGate.isDisabled = SettingsStore.loadDebugDisableKeychainAccess(userDefaults: .standard)
            exit(KeychainACLInspectionSubprocess.run())
        }
        // A separate cold process exercises real maintenance, outside the test-process safety guard.
        if ProcessInfo.processInfo.environment["CODEXBAR_WEBKIT_SMOKE"] == "1" {
            Task { @MainActor in
                guard await OpenAIDashboardWebsiteDataStore.clearNetworkCaches() == 1 else { exit(1) }
                print("CODEXBAR_WEBKIT_SMOKE_OK")
                exit(0)
            }
            RunLoop.main.run()
            return
        }
        #if DEBUG
        if MenuBarLayoutNativeProof.runIfRequested() {
            return
        }
        #endif
        guard CodexBarLaunchMode.resolve(arguments: CommandLine.arguments) == .application else {
            return
        }
        // A second copy (installed app plus a local build) otherwise draws another menu bar.
        // Return before AppKit starts; terminating here would create the application just to quit it.
        guard CodexBarSingleInstance.shouldContinueLaunch(arguments: CommandLine.arguments) else {
            return
        }
        TerminalLauncher().cleanUpAbandonedConfigs()
        KeychainACLInspectionSubprocess.enableForCurrentExecutable()
        CodexBarApp.main()
    }

    static func removeAllocatorEnvironmentOverride() {
        // malloc consumes its startup policy before main. Keep it out of provider CLIs and helpers.
        unsetenv("MallocSpaceEfficient")
    }
}

struct CodexBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var settings: SettingsStore
    @State private var store: UsageStore
    @State private var managedCodexAccountCoordinator: ManagedCodexAccountCoordinator
    @State private var codexAccountPromotionCoordinator: CodexAccountPromotionCoordinator
    private let preferencesSelection: PreferencesSelection

    init() {
        let env = ProcessInfo.processInfo.environment
        let storedLevel = CodexBarLog.parseLevel(UserDefaults.standard.string(forKey: "debugLogLevel")) ?? .verbose
        let level = CodexBarLog.parseLevel(env["CODEXBAR_LOG_LEVEL"]) ?? storedLevel
        CodexBarLog.bootstrapIfNeeded(.init(
            destination: .oslog(subsystem: "com.steipete.codexbar"),
            level: level,
            json: false))

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let gitCommit = Bundle.main.object(forInfoDictionaryKey: "CodexGitCommit") as? String ?? "unknown"
        let buildTimestamp = Bundle.main.object(forInfoDictionaryKey: "CodexBuildTimestamp") as? String ?? "unknown"
        CodexBarLog.logger(LogCategories.app).info(
            "CodexBar starting",
            metadata: [
                "version": version,
                "build": build,
                "git": gitCommit,
                "built": buildTimestamp,
            ])

        HTTPDiskStorage.disable()
        KeychainAccessGate.isDisabled = SettingsStore.loadDebugDisableKeychainAccess(userDefaults: .standard)
        KeychainPromptCoordinator.install()
        if MainThreadHangWatchdog.isEnabledForCurrentProcess {
            MainThreadHangWatchdog.shared.start()
        }

        let preferencesSelection = PreferencesSelection()
        let settings = SettingsStore()
        ProviderNetworkProxy.configureApp(proxy: settings.networkProxy)
        Self.applyLanguagePreference(from: settings)
        configureUsageFormatterLocalizationProvider()
        let managedCodexAccountCoordinator = ManagedCodexAccountCoordinator()
        managedCodexAccountCoordinator.onManagedAccountsDidChange = {
            _ = settings.refreshCodexAccountReconciliationAfterManagedAccountsDidChange()
        }
        _ = settings.persistResolvedCodexActiveSourceCorrectionIfNeeded()
        let fetcher = UsageFetcher()
        let browserDetection = BrowserDetection(cacheTTL: BrowserDetection.defaultCacheTTL)
        let account = fetcher.loadAccountInfo()
        let store = UsageStore(fetcher: fetcher, browserDetection: browserDetection, settings: settings)
        let codexAccountPromotionCoordinator = CodexAccountPromotionCoordinator(
            settingsStore: settings,
            usageStore: store,
            managedAccountCoordinator: managedCodexAccountCoordinator)
        self.preferencesSelection = preferencesSelection
        _settings = State(wrappedValue: settings)
        _store = State(wrappedValue: store)
        _managedCodexAccountCoordinator = State(wrappedValue: managedCodexAccountCoordinator)
        _codexAccountPromotionCoordinator = State(wrappedValue: codexAccountPromotionCoordinator)
        CodexBarLog.setLogLevel(settings.debugLogLevel)
        self.appDelegate.configure(.init(
            store: store,
            settings: settings,
            account: account,
            selection: preferencesSelection,
            managedCodexAccountCoordinator: managedCodexAccountCoordinator,
            codexAccountPromotionCoordinator: codexAccountPromotionCoordinator))
    }

    @SceneBuilder
    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(L("About CodexBar")) {
                    self.appDelegate.openSettings(pane: .about)
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button(self.settingsMenuTitle) {
                    self.appDelegate.openSettings(pane: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .help) {
                Button(L("CodexBar Help")) {
                    guard let url = URL(string: "https://github.com/steipete/CodexBar/blob/main/README.md")
                    else { return }
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    private var settingsMenuTitle: String {
        // Establish an Observation dependency so the command title follows in-app language changes.
        _ = self.settings.appLanguage
        return L("Settings...")
    }

    private static func applyLanguagePreference(from settings: SettingsStore) {
        AppLanguagePreferenceMigration.clearLegacyOverrideIfOwned(storedAppLanguage: settings.appLanguage)
        resetCodexBarLocalizationCache()
    }
}

// MARK: - Updater abstraction

@MainActor
protocol UpdaterProviding: AnyObject {
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var isAvailable: Bool { get }
    var unavailableReason: String? { get }
    var updateStatus: UpdateStatus { get }
    func checkForUpdates(_ sender: Any?)
    func installUpdate()
}

/// Applies CodexBar's "Check for updates automatically" preference to an updater.
///
/// Automatic installs are a separate choice that Sparkle persists itself (`SUAutomaticallyUpdate`), whether it was
/// made in Settings or in Sparkle's update alert. Launch and the About pane apply only the check preference through
/// here, so applying it can never overwrite that choice.
@MainActor
enum UpdaterPreferenceSync {
    static func applyAutomaticChecks(_ enabled: Bool, to updater: UpdaterProviding) {
        updater.automaticallyChecksForUpdates = enabled
    }
}

/// No-op updater used for debug builds and non-bundled runs to suppress Sparkle dialogs.
final class DisabledUpdaterController: UpdaterProviding {
    var automaticallyChecksForUpdates: Bool = false
    var automaticallyDownloadsUpdates: Bool = false
    let isAvailable: Bool = false
    let unavailableReason: String?
    let updateStatus = UpdateStatus()

    init(unavailableReason: String? = nil) {
        self.unavailableReason = unavailableReason
    }

    func checkForUpdates(_ sender: Any?) {}
    func installUpdate() {}
}

@MainActor
@Observable
final class UpdateStatus {
    var isUpdateReady = false
    /// A newer version that can be installed on demand, for updaters that do not stage downloads.
    var availableVersion: String?
    var isInstalling = false
}

#if canImport(Sparkle) && ENABLE_SPARKLE
import Sparkle

@MainActor
final class SparkleUpdaterController: NSObject, UpdaterProviding, SPUUpdaterDelegate,
    SPUStandardUserDriverDelegate
{
    private static let presentationTimeout: Duration = .seconds(60)

    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false,
        updaterDelegate: self,
        userDriverDelegate: self)
    let updateStatus = UpdateStatus()
    let unavailableReason: String? = nil
    let isAvailable = true
    private var dockPresentationAttemptID: DockIconPresentationAttemptID?

    init(savedAutoCheck: Bool, startingUpdater: Bool = true) {
        super.init()
        guard startingUpdater else { return }
        UpdaterPreferenceSync.applyAutomaticChecks(savedAutoCheck, to: self)
        self.controller.startUpdater()
    }

    var automaticallyChecksForUpdates: Bool {
        get { self.controller.updater.automaticallyChecksForUpdates }
        set { self.controller.updater.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyDownloadsUpdates: Bool {
        get { self.controller.updater.automaticallyDownloadsUpdates }
        set { self.controller.updater.automaticallyDownloadsUpdates = newValue }
    }

    func checkForUpdates(_ sender: Any?) {
        self.dockPresentationAttemptID = DockIconController.shared.promote(
            presentationTimeout: Self.presentationTimeout)
        self.controller.checkForUpdates(sender)
    }

    func installUpdate() {
        self.checkForUpdates(nil)
    }

    nonisolated func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem, error: Error) {
        self.clearUpdateReadyState()
    }

    nonisolated func userDidCancelDownload(_ updater: SPUUpdater) {
        self.clearUpdateReadyState()
    }

    nonisolated func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock _: @escaping () -> Void)
        -> Bool
    {
        Task { @MainActor in
            self.updateStatus.isUpdateReady = true
        }
        // Taking installation control stalls Sparkle's session and makes manual checks no-op.
        // Let Sparkle resume the staged installer and present its UI when the user asks.
        return false
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        self.clearUpdateReadyState()
    }

    private nonisolated func clearUpdateReadyState() {
        Task { @MainActor in
            self.updateStatus.isUpdateReady = false
        }
    }

    nonisolated func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: Error?)
    {
        CodexBarLog.logger(LogCategories.app).debug(
            "Sparkle update cycle finished",
            metadata: [
                "check": String(describing: updateCheck),
                "hadError": error == nil ? "0" : "1",
            ])
        Task { @MainActor in
            guard let attemptID = self.dockPresentationAttemptID else { return }
            self.dockPresentationAttemptID = nil
            DockIconController.shared.finishPresentationAttempt(attemptID)
        }
    }

    nonisolated func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState)
    {
        let readyToInstall = state.stage == .downloaded || state.stage == .installing
        Task { @MainActor in
            if choice == .dismiss {
                self.updateStatus.isUpdateReady = readyToInstall
            } else {
                self.updateStatus.isUpdateReady = false
            }
        }
    }

    /// Scheduled alerts can appear without key, main, or occlusion notifications.
    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate _: SUAppcastItem,
        state: SPUUserUpdateState)
    {
        guard handleShowingUpdate, !state.userInitiated else { return }
        Task { @MainActor in
            if self.dockPresentationAttemptID == nil {
                self.dockPresentationAttemptID = DockIconController.shared.promote(
                    presentationTimeout: Self.presentationTimeout)
            }
            DockIconController.shared.windowsMayHaveChanged()
        }
    }

    nonisolated func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        UpdateChannel.current.allowedSparkleChannels
    }
}

private func isDeveloperIDSigned(bundleURL: URL) -> Bool {
    var staticCode: SecStaticCode?
    guard SecStaticCodeCreateWithPath(bundleURL as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
          let code = staticCode else { return false }

    var infoCF: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
          let info = infoCF as? [String: Any],
          let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
          let leaf = certs.first else { return false }

    return (SecCertificateCopySubjectSummary(leaf) as String?)?.hasPrefix("Developer ID Application:") == true
}

@MainActor
private func makeUpdaterController() -> UpdaterProviding {
    let bundleURL = Bundle.main.bundleURL
    guard bundleURL.pathExtension == "app" else {
        return DisabledUpdaterController(unavailableReason: "Updates unavailable in this build.")
    }

    if InstallOrigin.isHomebrewCask(appBundleURL: bundleURL) {
        return HomebrewUpdaterController(
            savedAutoCheck: (UserDefaults.standard.object(forKey: "autoUpdateEnabled") as? Bool) ?? true,
            notifier: HomebrewUpdateNotifier(dependencies: .live))
    }

    guard isDeveloperIDSigned(bundleURL: bundleURL) else {
        return DisabledUpdaterController(unavailableReason: "Updates unavailable in this build.")
    }

    // Both choices default to on for first launch; Sparkle preserves the saved automatic-install choice.
    return SparkleUpdaterController(
        savedAutoCheck: (UserDefaults.standard.object(forKey: "autoUpdateEnabled") as? Bool) ?? true)
}
#else
private func makeUpdaterController() -> UpdaterProviding {
    DisabledUpdaterController()
}
#endif

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let settingsMenuReadinessRetryCount = 2
    private static let settingsMenuFallbackVerificationRetryCount = 2

    struct Dependencies {
        let store: UsageStore
        let settings: SettingsStore
        let account: AccountInfo
        let selection: PreferencesSelection
        let managedCodexAccountCoordinator: ManagedCodexAccountCoordinator
        let codexAccountPromotionCoordinator: CodexAccountPromotionCoordinator
    }

    let updaterController: UpdaterProviding = makeUpdaterController()
    let cloudSyncState = CloudSyncState()
    private let confettiOverlayController = ScreenConfettiOverlayController()
    private let confettiLogger = CodexBarLog.logger(LogCategories.confetti)
    private let dockIconController = DockIconController.shared
    private lazy var memoryPressureMonitor = MemoryPressureMonitor(trimAppCaches: { [weak self] in
        self?.trimRebuildableCachesForMemoryPressure() ?? MemoryPressureCacheTrimSummary()
    })

    private var statusController: StatusItemControlling?
    private var store: UsageStore?
    private var settings: SettingsStore?
    private var account: AccountInfo?
    private var preferencesSelection: PreferencesSelection?
    private var managedCodexAccountCoordinator: ManagedCodexAccountCoordinator?
    private var codexAccountPromotionCoordinator: CodexAccountPromotionCoordinator?
    private var cloudSyncCoordinator: CloudSyncCoordinator?
    private var settingsWindowController: SettingsWindowController?
    private var pendingUpdateSettingsOpen = false
    private lazy var placeholderSettingsWindowGuard = PlaceholderSettingsWindowGuard(
        isKnownSettingsWindow: { [weak self] window in
            self?.settingsWindowController?.window === window
        })
    private var hasInstalledLimitResetObservers = false
    private var isWaitingForConfigPersistence = false
    #if DEBUG
    private var debugMemoryPressureObserver: NSObjectProtocol?
    #endif
    var terminateActiveProcessesForAppShutdown: () -> Void = {
        TTYCommandRunner.terminateActiveProcessesForAppShutdown()
    }

    var replyToApplicationShouldTerminate: (NSApplication, Bool) -> Void = { application, shouldTerminate in
        application.reply(toApplicationShouldTerminate: shouldTerminate)
    }

    #if DEBUG
    func _test_configureSettings(_ settings: SettingsStore) {
        self.settings = settings
    }
    #endif

    func configure(_ dependencies: Dependencies) {
        self.store = dependencies.store
        self.settings = dependencies.settings
        self.account = dependencies.account
        self.preferencesSelection = dependencies.selection
        self.managedCodexAccountCoordinator = dependencies.managedCodexAccountCoordinator
        self.codexAccountPromotionCoordinator = dependencies.codexAccountPromotionCoordinator
        self.cloudSyncCoordinator = CloudSyncCoordinator(settings: dependencies.settings, state: self.cloudSyncState)
        self.settingsWindowController = SettingsWindowController(
            settings: dependencies.settings,
            store: dependencies.store,
            cloudSyncState: self.cloudSyncState,
            updater: self.updaterController,
            selection: dependencies.selection,
            managedCodexAccountCoordinator: dependencies.managedCodexAccountCoordinator,
            codexAccountPromotionCoordinator: dependencies.codexAccountPromotionCoordinator,
            runProviderLoginFlow: { [weak self] provider in
                guard let self else { return }
                await self.runProviderLoginFlow(provider)
            })
        if self.pendingUpdateSettingsOpen {
            self.pendingUpdateSettingsOpen = false
            self.openSettings(pane: .about)
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        MenuBarStatusItemWindowProbe.trace("will-finish-launching")
        AppNotifications.shared.configureUpdateAction { [weak self] in
            guard let self else { return }
            if self.settingsWindowController == nil {
                self.pendingUpdateSettingsOpen = true
            } else {
                self.openSettings(pane: .about)
            }
        }
        self.configureAppIconForMacOSVersion()
        // The SwiftUI `Settings` scene is an empty placeholder; macOS otherwise presents it at launch.
        self.placeholderSettingsWindowGuard.start()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        // CodexBar lives in the menu bar and has no untitled document to open at launch or on reopen.
        false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MenuBarStatusItemWindowProbe.trace("did-finish-launching")
        WidgetExtensionRecovery.launch(reload: UsageStore.reloadWidgetTimelines)
        self.dockIconController.start()
        self.memoryPressureMonitor.start()
        Task { await OpenAIDashboardWebsiteDataStore.clearNetworkCaches() }
        #if DEBUG
        self.installDebugMemoryPressureObserverIfNeeded()
        #endif
        self.ensureStatusController()
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(self.exportUsageSnapshot(_:)),
            name: UsageSnapshotExportRequest.notification(for: ProcessInfo.processInfo.processIdentifier),
            object: nil,
            suspensionBehavior: .deliverImmediately)
        self.observeSettingsApplicationMenuLanguage()
        self.scheduleSettingsApplicationMenuValidation(
            missingItemRetriesRemaining: Self.settingsMenuReadinessRetryCount,
            fallbackVerificationRetriesRemaining: Self.settingsMenuFallbackVerificationRetryCount)
        self.cloudSyncCoordinator?.start()
        Task { await self.settings?.httpServer.startSaved() }
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let settings = self?.settings else { return }
            AdaptiveActivityConsentPresenter.presentIfNeeded(settings: settings)
            AppNotifications.shared.requestAuthorizationOnStartup()
            // A persisted non-USD choice opts into the daily exchange-rate refresh. The service
            // returns before networking for the default USD setting and Auto.
            guard CurrencyExchange.requiresLiveRates(
                preferredCurrencyCode: settings.preferredCurrencyCode)
            else { return }
            await CurrencyExchange.shared.fetchLatestRatesIfNeeded(
                preferredCurrencyCode: settings.preferredCurrencyCode)
        }
        KeyboardShortcuts.onKeyUp(for: .openMenu) { [weak self] in
            // KeyboardShortcuts dispatches both normal and menu-tracking hotkeys on the main event loop.
            MainActor.assumeIsolated {
                self?.statusController?.openMenuFromShortcut()
            }
        }
        KeyboardShortcuts.onKeyUp(for: .cycleProvider) { [weak self] in
            MainActor.assumeIsolated {
                self?.statusController?.cycleProviderFromShortcut()
            }
        }
        if !self.hasInstalledLimitResetObservers {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(self.handleSessionLimitResetNotification(_:)),
                name: .codexbarSessionLimitReset,
                object: nil)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(self.handleWeeklyLimitResetNotification(_:)),
                name: .codexbarWeeklyLimitReset,
                object: nil)
            self.hasInstalledLimitResetObservers = true
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !self.isWaitingForConfigPersistence else { return .terminateLater }
        let serverStop = self.settings?.httpServer.stopForTermination()
        let save = self.settings?.persistPendingConfigForTermination()
        guard save != nil || serverStop != nil else { return .terminateNow }
        self.isWaitingForConfigPersistence = true
        Task.detached {
            await save?.value
            await serverStop?.value
            // NSApplication may be inside a modal loop entered from the main dispatch queue.
            // A MainActor task cannot reliably resume there; deliver the reply on that run loop.
            RunLoop.main.perform(inModes: [.default, .modalPanel]) {
                MainActor.assumeIsolated {
                    self.isWaitingForConfigPersistence = false
                    self.replyToApplicationShouldTerminate(sender, true)
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        return .terminateLater
    }

    @objc private func exportUsageSnapshot(_ notification: Notification) {
        guard let rawID = notification.object as? String,
              let id = UUID(uuidString: rawID),
              let controller = self.statusController as? StatusItemController
        else { return }
        guard let request = try? UsageSnapshotExportRequest(id: id), request.isPrivateDirectory() else { return }

        // An empty reply distinguishes missing data from an app that did not respond.
        let image = controller.overviewShareStatsPayload().flatMap { ShareStatsRenderer.pngData(for: $0) }
        try? (image ?? Data()).write(to: request.response, options: .atomic)
    }

    func applicationWillTerminate(_ notification: Notification) {
        DistributedNotificationCenter.default().removeObserver(
            self,
            name: UsageSnapshotExportRequest.notification(for: ProcessInfo.processInfo.processIdentifier),
            object: nil)
        self.cloudSyncCoordinator?.stop()
        self.memoryPressureMonitor.stop()
        #if DEBUG
        self.removeDebugMemoryPressureObserver()
        #endif
        self.statusController?.prepareForAppShutdown()
        self.confettiOverlayController.dismiss()
        self.dismissAppKitWindowsForShutdown()
        self.terminateActiveProcessesForAppShutdown()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        self.cloudSyncCoordinator?.applicationDidBecomeActive()
    }

    func runProviderLoginFlow(_ provider: UsageProvider) async {
        self.ensureStatusController()
        guard let statusController else { return }
        await statusController.runLoginFlowFromSettings(provider: provider)
    }

    func openSettings(pane: SettingsPane?) {
        // Escape NSMenu's synchronous tracking callback before activating and presenting a window.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard let settingsWindowController = self.settingsWindowController else {
                self.dockIconController.settingsWindowPresentationFailed()
                CodexBarLog.logger(LogCategories.app).error("Settings window controller was not configured")
                return
            }
            settingsWindowController.open(pane: pane)
        }
    }

    @objc private func showSettingsFromApplicationMenu(_: Any?) {
        self.openSettings(pane: nil)
    }

    @objc private func handleSessionLimitResetNotification(_ notification: Notification) {
        guard let event = notification.object as? SessionLimitResetEvent,
              self.settings?.confettiOnSessionLimitResetsEnabled == true else { return }
        self.playLimitResetConfetti(
            provider: event.provider,
            accountIdentifier: event.accountIdentifier,
            resetKind: "session")
    }

    @objc private func handleWeeklyLimitResetNotification(_ notification: Notification) {
        guard let event = notification.object as? WeeklyLimitResetEvent,
              self.settings?.confettiOnWeeklyLimitResetsEnabled == true else { return }
        self.playLimitResetConfetti(
            provider: event.provider,
            accountIdentifier: event.accountIdentifier,
            resetKind: "weekly")
    }

    private func playLimitResetConfetti(
        provider: UsageProvider,
        accountIdentifier: String,
        resetKind: String)
    {
        let origin = self.statusController?.celebrationOriginPoint(for: provider)
        let palette = ProviderDescriptorRegistry.descriptor(for: provider).branding.confettiPalette
        self.confettiLogger.info(
            "Triggering confetti",
            metadata: [
                "provider": provider.rawValue,
                "accountIdentifier": accountIdentifier,
                "resetKind": resetKind,
                "originKnown": origin == nil ? "0" : "1",
            ])
        self.confettiOverlayController.play(originInScreen: origin, colors: palette)
    }

    /// Use the classic (non-Liquid Glass) app icon on macOS versions before 26.
    private func configureAppIconForMacOSVersion() {
        if #unavailable(macOS 26) {
            self.applyClassicAppIcon()
        }
    }

    private func applyClassicAppIcon() {
        guard let classicIcon = Self.loadClassicIcon() else { return }
        NSApp.applicationIconImage = classicIcon
    }

    private static func loadClassicIcon() -> NSImage? {
        guard let url = self.classicIconURL(),
              let image = NSImage(contentsOf: url)
        else {
            return nil
        }
        return image
    }

    private static func classicIconURL() -> URL? {
        Bundle.main.url(forResource: "Icon-classic", withExtension: "icns")
    }

    private func dismissAppKitWindowsForShutdown() {
        guard let app = NSApp else { return }
        for window in app.windows {
            window.orderOut(nil)
        }
    }

    private func observeSettingsApplicationMenuLanguage() {
        guard let settings else { return }
        withObservationTracking {
            _ = settings.appLanguage
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeSettingsApplicationMenuLanguage()
                self.scheduleSettingsApplicationMenuValidation(
                    missingItemRetriesRemaining: Self.settingsMenuReadinessRetryCount,
                    fallbackVerificationRetriesRemaining: Self.settingsMenuFallbackVerificationRetryCount)
            }
        }
    }

    private func scheduleSettingsApplicationMenuValidation(
        missingItemRetriesRemaining: Int,
        fallbackVerificationRetriesRemaining: Int)
    {
        DispatchQueue.main.async { [weak self] in
            self?.ensureSingleSettingsApplicationMenuItem(
                missingItemRetriesRemaining: missingItemRetriesRemaining,
                fallbackVerificationRetriesRemaining: fallbackVerificationRetriesRemaining)
        }
    }

    private func ensureSingleSettingsApplicationMenuItem(
        missingItemRetriesRemaining: Int,
        fallbackVerificationRetriesRemaining: Int)
    {
        guard let mainMenu = NSApp.mainMenu else {
            if missingItemRetriesRemaining > 0 {
                self.scheduleSettingsApplicationMenuValidation(
                    missingItemRetriesRemaining: missingItemRetriesRemaining - 1,
                    fallbackVerificationRetriesRemaining: fallbackVerificationRetriesRemaining)
            } else {
                CodexBarLog.logger(LogCategories.app).error("Application menu unavailable for Settings validation")
            }
            return
        }
        let result = SettingsApplicationMenu.ensureSingleItem(
            in: mainMenu,
            localizedTitle: L("Settings..."),
            target: self,
            action: #selector(self.showSettingsFromApplicationMenu(_:)),
            allowMissingItemRepair: missingItemRetriesRemaining == 0)
        switch result {
        case let .unchanged(isFallback):
            if isFallback, fallbackVerificationRetriesRemaining > 0 {
                self.scheduleSettingsApplicationMenuValidation(
                    missingItemRetriesRemaining: Self.settingsMenuReadinessRetryCount,
                    fallbackVerificationRetriesRemaining: fallbackVerificationRetriesRemaining - 1)
            }
        case .retryNeeded:
            self.scheduleSettingsApplicationMenuValidation(
                missingItemRetriesRemaining: max(0, missingItemRetriesRemaining - 1),
                fallbackVerificationRetriesRemaining: fallbackVerificationRetriesRemaining)
        case let .repaired(previousCount, installedFallback):
            CodexBarLog.logger(LogCategories.app).warning(
                "Repaired application Settings menu",
                metadata: [
                    "installedFallback": installedFallback ? "1" : "0",
                    "previousCount": "\(previousCount)",
                ])
            if installedFallback, fallbackVerificationRetriesRemaining > 0 {
                self.scheduleSettingsApplicationMenuValidation(
                    missingItemRetriesRemaining: Self.settingsMenuReadinessRetryCount,
                    fallbackVerificationRetriesRemaining: fallbackVerificationRetriesRemaining - 1)
            }
        case .missingApplicationMenu:
            if missingItemRetriesRemaining > 0 {
                self.scheduleSettingsApplicationMenuValidation(
                    missingItemRetriesRemaining: missingItemRetriesRemaining - 1,
                    fallbackVerificationRetriesRemaining: fallbackVerificationRetriesRemaining)
            } else {
                CodexBarLog.logger(LogCategories.app).error("Could not repair application Settings menu")
            }
        }
    }

    private func ensureStatusController() {
        if self.statusController != nil {
            return
        }

        if let store,
           let settings,
           let account,
           let selection = self.preferencesSelection,
           let managedCodexAccountCoordinator,
           let codexAccountPromotionCoordinator
        {
            let statusController = StatusItemController.factory(
                store,
                settings,
                account,
                self.updaterController,
                selection,
                managedCodexAccountCoordinator,
                codexAccountPromotionCoordinator)
            statusController.setSettingsOpenHandler { [weak self] pane in
                self?.openSettings(pane: pane)
            }
            self.statusController = statusController
            if let concreteStatusController = statusController as? StatusItemController {
                concreteStatusController.cloudSyncState = self.cloudSyncState
                MenuSwitchFlickerProbe.startIfRequested(controller: concreteStatusController)
            }
            return
        }

        // Defensive fallback: this should not be hit in normal app lifecycle.
        CodexBarLog.logger(LogCategories.app)
            .error("StatusItemController fallback path used; settings/store mismatch likely.")
        assertionFailure("StatusItemController fallback path used; check app lifecycle wiring.")
        let fallbackSettings = SettingsStore()
        let fetcher = UsageFetcher()
        let browserDetection = BrowserDetection(cacheTTL: BrowserDetection.defaultCacheTTL)
        let fallbackAccount = fetcher.loadAccountInfo()
        let fallbackStore = UsageStore(fetcher: fetcher, browserDetection: browserDetection, settings: fallbackSettings)
        let fallbackManagedCodexAccountCoordinator = ManagedCodexAccountCoordinator()
        let fallbackCodexAccountPromotionCoordinator = CodexAccountPromotionCoordinator(
            settingsStore: fallbackSettings,
            usageStore: fallbackStore,
            managedAccountCoordinator: fallbackManagedCodexAccountCoordinator)
        let statusController = StatusItemController.factory(
            fallbackStore,
            fallbackSettings,
            fallbackAccount,
            self.updaterController,
            PreferencesSelection(),
            fallbackManagedCodexAccountCoordinator,
            fallbackCodexAccountPromotionCoordinator)
        statusController.setSettingsOpenHandler { [weak self] pane in
            self?.openSettings(pane: pane)
        }
        self.statusController = statusController
    }

    private func trimRebuildableCachesForMemoryPressure() -> MemoryPressureCacheTrimSummary {
        var summary = MemoryPressureCacheTrimSummary()
        let statusSummary = self.statusController?.trimRebuildableCachesForMemoryPressure()
            ?? MemoryPressureCacheTrimSummary()
        let storeSummary = self.store?.trimRebuildableCachesForMemoryPressure()
            ?? MemoryPressureCacheTrimSummary()
        summary.merge(statusSummary)
        summary.merge(storeSummary)
        return summary
    }

    #if DEBUG
    private func installDebugMemoryPressureObserverIfNeeded() {
        guard self.debugMemoryPressureObserver == nil else { return }
        self.debugMemoryPressureObserver = DistributedNotificationCenter.default().addObserver(
            forName: .codexbarDebugSimulateMemoryPressure,
            object: nil,
            queue: .main)
        { [weak self] notification in
            let rawLevel = notification.userInfo?["level"] as? String
            let shouldSeedCaches = notification.userInfo?["seedCaches"] as? String == "1"
            MainActor.assumeIsolated {
                self?.handleDebugMemoryPressureNotification(
                    rawLevel: rawLevel,
                    shouldSeedCaches: shouldSeedCaches)
            }
        }
    }

    private func removeDebugMemoryPressureObserver() {
        guard let observer = self.debugMemoryPressureObserver else { return }
        DistributedNotificationCenter.default().removeObserver(observer)
        self.debugMemoryPressureObserver = nil
    }

    private func handleDebugMemoryPressureNotification(rawLevel: String?, shouldSeedCaches: Bool) {
        let isCritical = rawLevel?.caseInsensitiveCompare("critical") == .orderedSame
        if shouldSeedCaches {
            OpenAIDashboardFetcher.seedCachedWebViewsForMemoryPressureProof()
            self.statusController?.seedRebuildableCachesForMemoryPressureProof()
            self.store?.seedRebuildableCachesForMemoryPressureProof()
        }
        CodexBarLog.logger(LogCategories.memoryPressure).info(
            "Debug memory pressure notification received",
            metadata: [
                "level": isCritical ? "critical" : "warning",
                "seedCaches": shouldSeedCaches ? "1" : "0",
            ])
        self.memoryPressureMonitor.handleMemoryPressureForTesting(isWarning: !isCritical, isCritical: isCritical)
    }
    #endif

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}
