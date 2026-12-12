import Foundation
import Testing
@testable import CodexBarCore

struct ProviderPluginQuickJSSafetyTests {
    @Test(arguments: [
        "allocate();",
        "ctx.cache.set('fixture', { toJSON: allocate }, 60);",
        "await ctx.http.get('https://example.com', { toJSON: allocate });",
    ])
    func `heap exhaustion cannot be caught by plugin code`(operation: String) async throws {
        let runtime = try ProviderPluginTransportTests.runtime(.quickJS, body: """
        if (globalThis.attemptedAllocation) return { primary: { usedPercent: 7 } };
        globalThis.attemptedAllocation = true;
        const allocate = () => new ArrayBuffer(128 * 1024 * 1024);
        try {
          \(operation)
        } catch (error) {
          return { primary: { usedPercent: 99 } };
        }
        throw new Error("allocation unexpectedly succeeded");
        """)

        await #expect(throws: ProviderPluginError.script("out of memory")) {
            try await runtime.fetchUsage()
        }
        #expect(try await runtime.fetchUsage().primary?.usedPercent == 7)
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `host validation failures remain catchable`(engine: ProviderPluginEngineKind) async throws {
        let runtime = try ProviderPluginTransportTests.runtime(engine, body: """
        try {
          ctx.settings.getSecret("UNDECLARED");
        } catch (error) {
          if (!(error instanceof Error) || !error.message.includes("not declared")) throw error;
          return { primary: { usedPercent: 7 } };
        }
        throw new Error("undeclared setting was accepted");
        """)

        #expect(try await runtime.fetchUsage().primary?.usedPercent == 7)
    }
}
