#if os(macOS)
import AppKit
import Foundation
import WebKit

@MainActor
public enum WebKitTeardown {
    private static var retained: [ObjectIdentifier: AnyObject] = [:]
    private static var scheduled: Set<ObjectIdentifier> = []
    private static let log = CodexBarLog.logger(LogCategories.webkitTeardown)

    public static func retain(_ owner: AnyObject) {
        self.retained[ObjectIdentifier(owner)] = owner
    }

    public static func scheduleCleanup(
        owner: AnyObject,
        window: NSWindow?,
        webView: WKWebView?,
        closeWindow: (() -> Void)? = nil)
    {
        let id = ObjectIdentifier(owner)
        self.retained[id] = owner
        guard !self.scheduled.contains(id) else { return }
        self.scheduled.insert(id)
        self.log.debug(
            "WebKit cleanup scheduled",
            metadata: ["window": "\(window != nil)", "webView": "\(webView != nil)"])

        Task { @MainActor in
            // Let WebKit unwind delegate callbacks before teardown on Intel.
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(250))
            await self.cleanup(window: window, webView: webView, closeWindow: closeWindow)
            self.retained.removeValue(forKey: id)
            self.scheduled.remove(id)
            self.log.debug("WebKit cleanup released")
        }
    }

    #if DEBUG
    static func isRetainedForTesting(_ owner: AnyObject) -> Bool {
        self.retained[ObjectIdentifier(owner)] != nil
    }

    static func isScheduledForTesting(_ owner: AnyObject) -> Bool {
        self.scheduled.contains(ObjectIdentifier(owner))
    }
    #endif

    private static func cleanup(window: NSWindow?, webView: WKWebView?, closeWindow: (() -> Void)?) async {
        self.log.debug(
            "WebKit cleanup",
            metadata: ["window": "\(window != nil)", "webView": "\(webView != nil)"])
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        window?.delegate = nil

        #if arch(x86_64)
        // Intel needs extra time to drain autoreleases, even after the window disappears.
        window?.orderOut(nil)
        let start = Date()
        while true {
            let elapsed = Date().timeIntervalSince(start)
            let inPlay = window?.isVisible == true || webView?.isLoading == true
            if elapsed >= 8 || (!inPlay && elapsed >= 2) { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        #else
        if let closeWindow {
            closeWindow()
        } else {
            window?.close()
        }
        #endif
    }
}
#endif
