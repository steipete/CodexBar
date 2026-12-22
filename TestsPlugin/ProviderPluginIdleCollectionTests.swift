import Foundation
import Testing
@testable import CodexBarCore

struct ProviderPluginIdleCollectionTests {
    @Test
    func `QuickJS releases the registration object while keeping the fetch function`() async throws {
        let runtime = try ProviderPluginRuntime(source: """
        function fetchUsage() {
          return {primary: {usedPercent: registration.deref() === undefined ? 7 : 99}};
        }
        let registration;
        (() => {
          const definition = {id: "synthetic", name: "Fixture", endpoints: ["https://example.test"],
                              settings: [], fetchUsage};
          registration = new WeakRef(definition);
          defineProvider(definition);
        })();
        """, engine: .quickJS)
        _ = try await runtime.fetchUsage()
        #expect(try await runtime.fetchUsage().primary?.usedPercent == 7)
    }

    @Test(arguments: [false, true])
    func `idle QuickJS runtimes release unreachable response cycles`(fails: Bool) async throws {
        let runtime = try ProviderPluginRuntime(source: """
        defineProvider({id: "synthetic", name: "Fixture", endpoints: ["https://example.test"], settings: [],
          async fetchUsage(ctx) {
            if (globalThis.previousResponse) {
              return {primary: {usedPercent: globalThis.previousResponse.deref() === undefined
                && ctx.cache.get("retained").value === 7 ? 7 : 99}};
            }
            const response = {rows: Array.from({length: 10000}, (_, i) => ({value: i}))};
            response.self = response;
            globalThis.previousResponse = new WeakRef(response);
            ctx.cache.set("retained", {value: 7}, 60);
            \(fails ? "throw new Error('synthetic failure');" : "return {primary: {usedPercent: 42}};")
          }});
        """, engine: .quickJS)
        if fails {
            await #expect(throws: ProviderPluginError.self) { try await runtime.fetchUsage() }
        } else {
            #expect(try await runtime.fetchUsage().primary?.usedPercent == 42)
        }
        // A worker barrier leaves the runtime alive and idle without allocating another response.
        _ = try runtime.globalType(of: "absentFixtureGlobal")
        let snapshot = try await runtime.fetchUsage()
        #expect(snapshot.primary?.usedPercent == 7)
    }
}
