#if canImport(Darwin)
import Darwin

extension AntigravityStatusProbe {
    static func desktopCSRFToken(for entry: ProcessEntry) -> String? {
        guard let pid = Int32(exactly: entry.pid),
              let path = entry.executablePath,
              antigravityProcessKind(path) == .app,
              let before = DarwinProcessEnumerator.processInfo(pid: pid),
              before.pbi_uid == geteuid(),
              DarwinProcessEnumerator.executablePath(pid: pid) == path
        else { return nil }

        // Google's Hub 2.34.0/2.38.0 launcher puts only the local CSRF credential here.
        let name = "ANTIGRAVITY_SERVER_CSRF_TOKEN"
        let token = DarwinProcessEnumerator.environment(pid: pid, names: [name])?[name]
        guard let after = DarwinProcessEnumerator.processInfo(pid: pid),
              after.pbi_uid == before.pbi_uid,
              after.pbi_start_tvsec == before.pbi_start_tvsec,
              after.pbi_start_tvusec == before.pbi_start_tvusec,
              DarwinProcessEnumerator.executablePath(pid: pid) == path
        else { return nil }
        return token
    }
}
#endif
