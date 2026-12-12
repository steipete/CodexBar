import Foundation
import Testing
@testable import CodexBarCore

struct AntigravityDesktopEnvironmentTests {
    /// Official Hub 2.34.0/2.38.0 dist/lsDefaults.js and dist/languageServer.js.
    private let desktop = AntigravityStatusProbe.ProcessEntry(
        pid: 321,
        command: "/Applications/Antigravity.app/Contents/Resources/bin/language_server " +
            "--standalone --override_ide_name antigravity --subclient_type hub " +
            "--override_ide_version 2.34.0 --override_user_agent_name antigravity " +
            "--https_server_port 0 --app_data_dir antigravity " +
            "--host_bridge_url=http://127.0.0.1:54321 --read_host_bridge_token_from_stdin",
        executablePath: "/Applications/Antigravity.app/Contents/Resources/bin/language_server")

    @Test
    func `desktop discovers the environment csrf without treating the host bridge as quota auth`() throws {
        let results = try AntigravityStatusProbe.processInfos(
            fromEntries: [self.desktop],
            scope: .appOnly,
            desktopCSRFToken: { entry in
                #expect(entry.pid == 321)
                return "synthetic-desktop-csrf"
            })
        let result = try #require(results.first)
        #expect(result.csrfToken == "synthetic-desktop-csrf")
        #expect(result.extensionServerCSRFToken == nil)
        #expect(!result.commandLine.contains("synthetic-desktop-csrf"))
    }

    @Test
    func `unavailable or empty desktop environment still requires authentication`() {
        for token: String? in [nil, "", " \n"] {
            #expect(throws: AntigravityStatusProbeError.missingCSRFToken) {
                try AntigravityStatusProbe.processInfos(
                    fromEntries: [self.desktop], scope: .appOnly, desktopCSRFToken: { _ in token })
            }
        }
    }

    @Test
    func `environment lookup stays scoped to tokenless desktop candidates`() throws {
        let legacy = AntigravityStatusProbe.ProcessEntry(
            pid: 1, command: self.desktop.command + " --csrf_token legacy-token")
        let ide = AntigravityStatusProbe.ProcessEntry(
            pid: 2,
            command: "/Applications/Antigravity IDE.app/Contents/Resources/app/extensions/antigravity/" +
                "bin/language_server_macos_arm --app_data_dir antigravity-ide")
        let cli = AntigravityStatusProbe.ProcessEntry(pid: 3, command: "/opt/bin/agy")
        let unrelated = AntigravityStatusProbe.ProcessEntry(pid: 4, command: "/opt/bin/helper")
        let results = try AntigravityStatusProbe.processInfos(
            fromEntries: [legacy, ide, cli, unrelated], desktopCSRFToken: { _ in
                Issue.record("Must not read environments for legacy, IDE, CLI, or unrelated processes")
                return "unexpected"
            })
        #expect(results.map(\.csrfToken) == ["legacy-token", ""])
        #expect(throws: AntigravityStatusProbeError.notRunning) {
            try AntigravityStatusProbe.processInfos(
                fromEntries: [self.desktop], scope: .ideOnly, desktopCSRFToken: { _ in
                    Issue.record("Must not read a desktop environment outside the selected scope")
                    return "unexpected"
                })
        }
    }
}
