import CodexBarCore
import Foundation

struct ClaudeLoginRunner {
    static let loginArguments = ["auth", "login", "--claudeai"]
    private static let successMarkers = ["Successfully logged in", "Login successful", "Logged in successfully"]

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
            do {
                let runResult = try self.runPTY(
                    timeout: timeout,
                    binary: binary,
                    environment: environment,
                    onPhaseChange: onPhaseChange)
                let outcome: Result.Outcome = switch runResult.completion {
                case .processExited(status: 0): .success
                case let .processExited(status): .failed(status: status)
                case .outputCondition where self.successMarkers.contains(where: runResult.text.contains): .success
                case .outputCondition, .idleTimeout, .deadlineExceeded: .timedOut
                }
                return Result(outcome: outcome, output: runResult.text)
            } catch LoginError.binaryNotFound {
                return Result(outcome: .missingBinary, output: "")
            } catch let LoginError.timedOut(text) {
                return Result(outcome: .timedOut, output: text)
            } catch {
                return Result(outcome: .launchFailed(error.localizedDescription), output: "")
            }
        }.value
    }

    // MARK: - PTY runner

    private enum LoginError: Error {
        case binaryNotFound
        case timedOut(text: String)
        case launchFailed(String)
    }

    private static func runPTY(
        timeout: TimeInterval,
        binary: String,
        environment: [String: String]?,
        onPhaseChange: @escaping @Sendable (Phase) -> Void) throws -> TTYCommandRunner.Result
    {
        let runner = TTYCommandRunner()
        var options = TTYCommandRunner.Options(rows: 50, cols: 160, timeout: timeout)
        options.allowGracefulExit = true
        options.extraArgs = self.loginArguments
        options.baseEnvironment = environment
        options.stopOnURL = false // keep running until CLI confirms
        options.stopOnSubstrings = self.successMarkers
        options.sendOnSubstrings = ["press ENTER to open in browser": "\r"]
        options.settleAfterStop = 0.35
        options.returnOnEmptyProcessExit = true
        do {
            return try runner.run(
                binary: binary,
                send: "",
                options: options,
                onURLDetected: { onPhaseChange(.waitingBrowser) })
        } catch TTYCommandRunner.Error.binaryNotFound {
            throw LoginError.binaryNotFound
        } catch TTYCommandRunner.Error.timedOut {
            throw LoginError.timedOut(text: "")
        } catch let TTYCommandRunner.Error.launchFailed(msg) {
            throw LoginError.launchFailed(msg)
        } catch {
            throw LoginError.launchFailed(error.localizedDescription)
        }
    }
}
