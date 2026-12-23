import Foundation
import Testing
@testable import CodexBarCore

struct AlibabaTokenPlanSECTokenScrapeTests {
    @Test
    func `extracts the OneConsole SEC_TOKEN embedded in the dashboard shell`() {
        // The aliyun OneConsole shell embeds the token as an upper-case, unquoted key inside
        // `window.ALIYUN_CONSOLE_CONFIG` — the shape the mainland Personal/Solo gateway requires.
        let html = """
        <script>
          window.ALIYUN_CONSOLE_CONFIG = {
            LANG: "zh",
            SEC_TOKEN: "NwsiCAv9SDsHsNab4Jexample",
            ACCOUNT_NAME: "someone"
          };
        </script>
        """
        #expect(OneConsoleSECTokenResolver.alibabaToken(from: html) == "NwsiCAv9SDsHsNab4Jexample")
    }

    @Test
    func `still extracts the lower-case secToken and sec_token shapes`() {
        #expect(
            OneConsoleSECTokenResolver.alibabaToken(from: #"{"secToken":"abc123"}"#) == "abc123")
        #expect(
            OneConsoleSECTokenResolver.alibabaToken(from: #"var x = { sec_token: 'def456' };"#) == "def456")
    }

    @Test
    func `returns nil when no token is present`() {
        #expect(OneConsoleSECTokenResolver.alibabaToken(from: "<html><body>no token here</body></html>") == nil)
    }
}

struct AlibabaHTTPSessionReuseTests {
    @Test
    func `API and dashboard refreshes share their connection pool`() {
        let api = AlibabaTokenPlanUsageFetcher.usageSession
        let dashboard = AlibabaTokenPlanUsageFetcher.usageSession
        #expect(api === dashboard)
        #expect(api.delegate == nil)
        #expect(api.configuration.timeoutIntervalForRequest == URLSessionConfiguration.default
            .timeoutIntervalForRequest)
        #expect(api.configuration.timeoutIntervalForResource == URLSessionConfiguration.default
            .timeoutIntervalForResource)
    }
}
