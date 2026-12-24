import CodexBarCore
import Foundation

enum ClaudeLoginRunner {
    enum Phase {
        case requesting
        case waitingBrowser
    }

    struct Result {
        enum Outcome {
            case success
            case timedOut
            case failed(status: Int32)
            case missingBinary
            case launchFailed(String)
        }

        let outcome: Outcome
        let output: String
    }

    static func run(
        timeout: TimeInterval = 120,
        binary: String = ClaudeProviderDescriptor.descriptor.cli.name,
        environment: [String: String]? = nil,
        onPhaseChange: @escaping @Sendable (Phase) -> Void) async -> Result
    {
        await Task(priority: .userInitiated) {
            onPhaseChange(.requesting)
            var options = TTYCommandRunner.Options(
                rows: 50,
                cols: 160,
                timeout: timeout,
                extraArgs: ["auth", "login", "--claudeai"],
                baseEnvironment: environment,
                sendOnSubstrings: ["press ENTER to open in browser": "\r"],
                returnOnEmptyProcessExit: true)
            options.allowGracefulExit = true
            do {
                // A success banner can precede the credential write. Only process exit confirms login.
                let runResult = try TTYCommandRunner().run(
                    binary: binary,
                    send: "",
                    options: options,
                    onURLDetected: { onPhaseChange(.waitingBrowser) })
                let outcome: Result.Outcome = switch runResult.completion {
                case .processExited(status: 0): .success
                case let .processExited(status): .failed(status: status)
                case .outputCondition, .idleTimeout, .deadlineExceeded: .timedOut
                }
                return Result(outcome: outcome, output: runResult.text)
            } catch TTYCommandRunner.Error.binaryNotFound {
                return Result(outcome: .missingBinary, output: "")
            } catch TTYCommandRunner.Error.timedOut {
                return Result(outcome: .timedOut, output: "")
            } catch {
                return Result(outcome: .launchFailed(error.localizedDescription), output: "")
            }
        }.value
    }
}
