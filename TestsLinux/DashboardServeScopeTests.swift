import Commander
import Testing
@testable import CodexBarCLI

struct DashboardServeScopeTests {
    @Test
    func `live account expansion is opt in for serve and dashboard`() throws {
        let program = Program(descriptors: CodexBarCLI.commandDescriptors())
        for command in ["serve", "dashboard"] {
            let ordinary = try program.resolve(arguments: [command])
            let expanded = try program.resolve(arguments: [command, "--all-accounts"])
            #expect(!ordinary.parsedValues.flags.contains("allAccounts"))
            #expect(expanded.parsedValues.flags.contains("allAccounts"))
        }
    }
}
