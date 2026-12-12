import Foundation

public enum CLIProbeSessionResetter {
    public static func resetAll() async {
        await ClaudeCLISession.shared.reset()
        await AntigravityCLISession.shared.reset()
    }
}
