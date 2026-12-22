import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct LumoLinuxTests {
    @Test
    func `plain-HTTP Lumo session fetch passes the Linux web support gate without a login`() async {
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto, provider: .lumo, environment: [:]))
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .web, provider: .lumo, environment: [:]))
    }
}
