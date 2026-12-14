import Darwin
import Testing
@testable import CodexBarCore

@Suite(.serialized)
struct ShellCommandForegroundTests {
    @Test
    func `shell probe requests a detached session`() {
        let flags = ShellCommandLocator.shellSpawnFlags

        #expect(flags & Int16(POSIX_SPAWN_SETSID) != 0)
        #expect(flags & Int16(POSIX_SPAWN_CLOEXEC_DEFAULT) != 0)
        #expect(flags & Int16(POSIX_SPAWN_SETPGROUP) == 0)
    }
}
