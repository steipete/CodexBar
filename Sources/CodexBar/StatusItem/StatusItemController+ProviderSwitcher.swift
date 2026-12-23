import AppKit
import Carbon.HIToolbox
import CodexBarCore

/// Avoid AppKit peeks on hover. Session counters can lag behind queued keyboard events,
/// so check for a waiting key before skipping a pass.
@MainActor
final class ProviderSwitcherEventPeekGate {
    private let eventTypes: [CGEventType]
    private let counterProvider: (CGEventType) -> UInt32
    private var lastCounters: [UInt32]?
    private var heldKeyCodes: Set<UInt16> = []
    private var emptyPeekBudget = 0

    init(
        eventTypes: [CGEventType],
        counterProvider: @escaping (CGEventType) -> UInt32 = { type in
            CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
        })
    {
        self.eventTypes = eventTypes
        self.counterProvider = counterProvider
    }

    /// True when an event of a monitored kind may have been posted since the last check.
    func shouldPeek(hasQueuedKey: () -> Bool = { false }) -> Bool {
        let counters = self.eventTypes.map(self.counterProvider)
        let countersChanged = self.lastCounters.map { counters != $0 } ?? true
        self.lastCounters = counters
        if countersChanged {
            // The observer runs before run-loop sources. WindowServer can advance a counter
            // one pass before AppKit queues the NSEvent, so require two empty peeks before
            // considering the queue caught up.
            self.emptyPeekBudget = max(self.emptyPeekBudget, 2)
        }
        // CoreGraphics does not count key autorepeat events. Keep peeking while a key is
        // held so repeated provider-navigation events are still handled.
        return !self.heldKeyCodes.isEmpty || self.emptyPeekBudget > 0 || hasQueuedKey()
    }

    func observe(_ event: NSEvent) {
        // An unhandled event stays queued until AppKit processes it after this observer.
        // Keep peeking until a later pass proves the matching queue is empty.
        self.emptyPeekBudget = max(self.emptyPeekBudget, 1)
        switch event.type {
        case .keyDown:
            self.heldKeyCodes.insert(event.keyCode)
        case .keyUp:
            self.heldKeyCodes.remove(event.keyCode)
        default:
            break
        }
    }

    func observeQueueEmpty(afterFindingEvent: Bool) {
        if afterFindingEvent {
            // A counter snapshot can represent multiple events that AppKit delivers across
            // run-loop passes. Keep one empty proof pending after draining available events.
            self.emptyPeekBudget = max(self.emptyPeekBudget - 1, 1)
        } else if self.emptyPeekBudget > 0 {
            self.emptyPeekBudget -= 1
        }
    }
}

/// Handles provider-switcher keyboard shortcuts and overview scrolling while the merged
/// status menu is open. `NSMenu` tracking pulls events itself, so local event monitors,
/// Carbon dispatcher handlers, registered hot keys (tracking pushes a hotkey-disable mode),
/// and `menuHasKeyEquivalent` never see these events — peeking the queue from a run-loop
/// observer is the only delivery path.
///
/// The peek itself must not disturb the tracking session: `NSApp.nextEvent` re-enters the
/// event loop in the mode it is given, and re-entering `.eventTracking` dispatches the menu
/// session's own timers and sources mid-observer. When that landed during menu setup or amid
/// rapid claimed key repeats, it killed the session and left a zombie menu on screen that no
/// longer dequeued events: clicks sat in the queue for tens of seconds while the cursor
/// beach-balled. Three guards prevent that: peeks run in a private run-loop mode with no
/// sources or timers registered (the queue is mode-agnostic, so matching still works), the
/// peek only starts once the tracking loop is confirmed pumping, and mouse clicks are not
/// monitored at all (`ProviderSwitcherView` handles those via its own `mouseDown`/`mouseUp`
/// overrides), so the monitor never dequeues a click meant for AppKit.
@MainActor
final class ProviderSwitcherShortcutEventMonitor {
    private let observer: CFRunLoopObserver
    private let trackingState = ProviderSwitcherMenuTrackingState()
    private(set) var isActive = false

    /// A run-loop mode nothing else registers sources or timers in, so running the loop in
    /// this mode while polling the event queue cannot dispatch menu-session work re-entrantly.
    private static let peekMode = RunLoop.Mode("com.steipete.codexbar.switcher-peek")

    /// A physical key can already be queued while the session counters still look idle (#5219).
    /// Search without pumping the run loop or taking the event away from AppKit.
    private static func hasQueuedKey() -> Bool {
        FindSpecificEventInQueue(
            GetMainEventQueue(),
            { event, _ in
                guard GetEventClass(event) == kEventClassKeyboard else { return false }
                switch Int(GetEventKind(event)) {
                case kEventRawKeyDown, kEventRawKeyRepeat, kEventRawKeyUp: return true
                default: return false
                }
            },
            nil) != nil
    }

    init(callback: @escaping @MainActor (NSEvent) -> Bool) {
        let events: NSEvent.EventTypeMask = [.keyDown, .keyUp, .scrollWheel]
        let peekGate = ProviderSwitcherEventPeekGate(eventTypes: [.keyDown, .keyUp, .scrollWheel])
        let trackingState = self.trackingState

        self.observer = CFRunLoopObserverCreateWithHandler(
            nil,
            CFRunLoopActivity.beforeSources.rawValue,
            true,
            0)
        { [events, peekGate, callback, trackingState] _, _ in
            MainActor.assumeIsolated {
                guard trackingState.isTrackingActive,
                      peekGate.shouldPeek(hasQueuedKey: Self.hasQueuedKey) else { return }
                var foundEvent = false
                while let event = NSApp.nextEvent(
                    matching: events,
                    until: .distantPast,
                    inMode: Self.peekMode,
                    dequeue: false)
                {
                    foundEvent = true
                    peekGate.observe(event)
                    guard callback(event) else { return }
                    _ = NSApp.nextEvent(
                        matching: events,
                        until: .distantPast,
                        inMode: Self.peekMode,
                        dequeue: true)
                }
                peekGate.observeQueueEmpty(afterFindingEvent: foundEvent)
            }
        }
    }

    deinit {
        MainActor.assumeIsolated {
            self.stop()
        }
    }

    func start() {
        // Synthetic menus dispatch events directly. Peeking AppKit's queue can stop Swift Testing's outer run loop.
        guard !SettingsStore.isRunningTests, !self.isActive else { return }
        CFRunLoopAddObserver(
            RunLoop.main.getCFRunLoop(),
            self.observer,
            CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString))
        self.isActive = true
        // The menus this monitors are shown via `popUpMenuPositioningItem`, which posts no
        // NSMenu tracking notifications. Arm the gate from a block queued in the tracking
        // run-loop mode instead: it can only execute once the menu's tracking session is alive
        // and pumping the run loop, which keeps peeks away from menu setup.
        let trackingState = self.trackingState
        RunLoop.main.perform(inModes: [.eventTracking]) {
            MainActor.assumeIsolated {
                trackingState.isTrackingActive = true
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    func stop() {
        self.trackingState.isTrackingActive = false
        guard self.isActive else { return }
        CFRunLoopRemoveObserver(
            RunLoop.main.getCFRunLoop(),
            self.observer,
            CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString))
        self.isActive = false
    }
}

/// Tracks whether an `NSMenu` tracking session is currently alive, so the shortcut monitor
/// only touches the event queue while AppKit is actually pumping it.
@MainActor
private final class ProviderSwitcherMenuTrackingState {
    var isTrackingActive = false
}

@MainActor
enum ProviderSwitcherTrackingRunLoopScheduler {
    static func schedule(_ operation: @escaping @MainActor () -> Void) {
        let runLoop = CFRunLoopGetMain()
        // Main-actor tasks can starve while AppKit owns the modal menu loop. Queue in both modes so the
        // rebuild runs during tracking, with the default mode as a fallback if tracking ends first.
        let modes = [
            RunLoop.Mode.eventTracking.rawValue,
            RunLoop.Mode.default.rawValue,
        ]
        CFRunLoopPerformBlock(runLoop, modes as CFArray) {
            MainActor.assumeIsolated { operation() }
        }
        CFRunLoopWakeUp(runLoop)
    }
}

extension StatusItemController {
    func installProviderSwitcherShortcutMonitorIfNeeded(for menu: NSMenu) {
        guard self.isMenuRefreshEnabled else {
            return
        }
        let hasProviderSwitcher = self.shouldMergeIcons && menu.items.first?.view is ProviderSwitcherView
        let hasPersistentRefresh = menu.items.contains { self.isPersistentRefreshItem($0) }
        guard hasProviderSwitcher || hasPersistentRefresh else {
            return
        }

        self.removeProviderSwitcherShortcutMonitor()
        self.resetOverviewScrollAccumulation()
        // Every tracked menu observes wheel events so a manual scroll made after Refresh
        // invalidates that refresh's pending viewport restore. Unhandled wheel events remain
        // queued for AppKit's native menu scroller.
        let monitor = ProviderSwitcherShortcutEventMonitor { [weak self, weak menu] event in
            guard let self,
                  let menu,
                  self.openMenus[ObjectIdentifier(menu)] != nil
            else {
                return false
            }

            return self.handleMenuTrackingShortcutEvent(event, menu: menu)
        }
        monitor.start()
        self.providerSwitcherShortcutEventMonitor = monitor
        self.providerSwitcherShortcutMenuID = ObjectIdentifier(menu)
    }

    func removeProviderSwitcherShortcutMonitor() {
        self.providerSwitcherShortcutEventMonitor?.stop()
        self.providerSwitcherShortcutEventMonitor = nil
        self.providerSwitcherShortcutMenuID = nil
    }

    @discardableResult
    func handleMenuTrackingShortcutEvent(_ event: NSEvent, menu: NSMenu) -> Bool {
        if event.type == .scrollWheel {
            self.advanceMenuInteraction(for: menu)
        }
        if StatusItemMenu.isPersistentRefreshShortcut(for: event),
           menu.items.contains(where: self.isPersistentRefreshItem)
        {
            if let menu = menu as? StatusItemMenu {
                menu.requestPersistentRefreshAction()
            } else {
                self.performPersistentRefreshAction(in: ObjectIdentifier(menu))
            }
            return true
        }
        guard menu.items.first?.view is ProviderSwitcherView else { return false }
        switch event.type {
        case .keyDown:
            return self.handleProviderSwitcherShortcut(event, menu: menu)
        case .scrollWheel:
            return self.handleOverviewScrollWheel(event, menu: menu)
        default:
            return false
        }
    }

    func providerSwitcherContentStartIndex(in menu: NSMenu) -> Int {
        menu.items.first?.view is ProviderSwitcherView ? 2 : 0
    }

    @discardableResult
    func handleProviderSwitcherShortcut(_ event: NSEvent, menu: NSMenu) -> Bool {
        if let index = StatusItemMenu.providerSelectionIndex(
            for: event,
            mapping: self.settings.providerSwitcherShortcuts)
        {
            let switcher = menu.items.first?.view as? ProviderSwitcherView
            return switcher?.handleKeyboardSelection(at: index) ?? false
        }
        if let direction = StatusItemMenu.providerNavigationDirection(
            for: event,
            mapping: self.settings.providerSwitcherShortcuts)
        {
            self.navigateProviderSwitcher(direction, menu: menu)
            return true
        }
        return false
    }
}
