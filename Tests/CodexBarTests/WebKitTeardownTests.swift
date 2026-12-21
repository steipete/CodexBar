#if os(macOS)
import AppKit
import Testing
@testable import CodexBarCore

@MainActor
struct WebKitTeardownTests {
    final class Owner {}

    @Test
    func `cleanup retains its owner through close and releases it without further polling`() async {
        let owner = Owner()
        #if arch(x86_64)
        WebKitTeardown.scheduleCleanup(owner: owner, window: nil, webView: nil)
        #expect(WebKitTeardown.isRetainedForTesting(owner))
        #expect(WebKitTeardown.isScheduledForTesting(owner))
        #else
        await withCheckedContinuation { closed in
            WebKitTeardown.scheduleCleanup(owner: owner, window: nil, webView: nil) {
                #expect(WebKitTeardown.isRetainedForTesting(owner))
                closed.resume()
            }
            #expect(WebKitTeardown.isScheduledForTesting(owner))
        }
        #expect(!WebKitTeardown.isRetainedForTesting(owner))
        #expect(!WebKitTeardown.isScheduledForTesting(owner))
        #endif
    }
}
#endif
