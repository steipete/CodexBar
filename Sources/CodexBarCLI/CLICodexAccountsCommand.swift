import CodexBarCore
import Commander
import Foundation

extension CodexBarCLI {
    static func codexAccountsCommandDescriptor() -> CommandDescriptor {
        CommandDescriptor(
            name: "codex-accounts",
            abstract: "List managed Codex accounts or promote one to the system account",
            discussion: nil,
            signature: CommandSignature(),
            subcommands: [
                commandDescriptor(
                    "list",
                    "List managed accounts without credential contents",
                    options: CLICommonOptions()),
                commandDescriptor(
                    "promote",
                    "Explicitly replace system auth after preserving its account",
                    options: CodexAccountPromoteOptions()),
            ],
            defaultSubcommandName: "list")
    }

    @MainActor
    static func runCodexAccounts(path: [String], values: ParsedValues) async {
        let output = CLIOutputPreferences.from(values: values)
        #if os(macOS)
        do {
            let store = FileManagedCodexAccountStore()
            let liveHome = CodexHomeScope.ambientHomeURL(env: ProcessInfo.processInfo.environment)
            if path == ["codex-accounts", "list"] {
                let rows = try Self.codexAccountRows(
                    accounts: store.loadAccounts().accounts,
                    liveHome: liveHome,
                    reader: DefaultCodexAuthMaterialReader())
                if output.format == .json {
                    Self.printJSON(rows, pretty: output.pretty)
                } else {
                    for row in rows {
                        print("\(row.isSystemAccount ? "*" : " ") \(row.id) \(row.email)")
                    }
                }
                return
            }
            guard path == ["codex-accounts", "promote"], let selector = values.positional.first else {
                throw CodexAccountCLIError.missingSelector
            }
            let transaction = CodexAccountPromotionTransaction(
                store: store,
                homeFactory: CLICodexManagedHomeFactory(),
                authMaterialReader: DefaultCodexAuthMaterialReader(),
                liveAuthSwapper: DefaultCodexLiveAuthSwapper(),
                baseEnvironment: ProcessInfo.processInfo.environment)
            let result = try await transaction.promoteManagedAccount(resolveTargetID: { accounts in
                try Self.resolveCodexAccount(selector: selector, accounts: accounts).id
            })
            let receipt = CodexAccountPromotionReceipt(
                id: result.targetManagedAccountID.uuidString, changedSystemAuth: result.didMutateLiveAuth)
            if output.format == .json { Self.printJSON(receipt, pretty: output.pretty) } else {
                let action = result.didMutateLiveAuth ? "Promoted" : "Already system account:"
                print(
                    "\(action) \(result.targetManagedAccountID.uuidString). "
                        + "Existing Codex processes may retain their current account.")
            }
        } catch {
            Self.exit(code: .failure, message: error.localizedDescription, output: output, kind: .runtime)
        }
        #else
        Self.exit(
            code: .failure,
            message: "Managed Codex account commands are only available on macOS.",
            output: output,
            kind: .args)
        #endif
    }

    static func resolveCodexAccount(selector: String, accounts: [ManagedCodexAccount]) throws -> ManagedCodexAccount {
        let normalized = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = UUID(uuidString: normalized)
        let matches = accounts.filter {
            id == nil ? $0.email.caseInsensitiveCompare(normalized) == .orderedSame : $0.id == id
        }
        guard matches.count == 1, let account = matches.first else {
            throw matches.isEmpty ? CodexAccountCLIError.unknownAccount : CodexAccountCLIError.ambiguousAccount
        }
        return account
    }

    @MainActor
    static func codexAccountRows(
        accounts: [ManagedCodexAccount],
        liveHome: URL,
        reader: any CodexAuthMaterialReading) -> [CodexAccountListRow]
    {
        func inspect(_ home: URL) -> CodexAuthBackedAccount? {
            guard let data = try? reader.readAuthData(homeURL: home) else { return nil }
            return try? PreparedPromotionContextBuilder.runtimeAccount(from: data)
        }
        var runtimeAccounts: [UUID: CodexAuthBackedAccount] = [:]
        for account in accounts {
            runtimeAccounts[account.id] = inspect(URL(fileURLWithPath: account.managedHomePath, isDirectory: true))
        }
        return Self.codexAccountRows(accounts: accounts, live: inspect(liveHome), runtimeAccounts: runtimeAccounts)
    }

    static func codexAccountRows(
        accounts: [ManagedCodexAccount],
        live: CodexAuthBackedAccount?,
        runtimeAccounts: [UUID: CodexAuthBackedAccount] = [:]) -> [CodexAccountListRow]
    {
        accounts.map { account in
            CodexAccountListRow(id: account.id.uuidString, email: account.email, isSystemAccount: live.flatMap { live in
                runtimeAccounts[account.id].map { runtime in
                    let identity = account.effectiveWorkspaceAccountID.map { CodexIdentity.providerAccount(id: $0) }
                        ?? runtime.identity
                    return CodexIdentityMatcher.matches(
                        identity,
                        lhsEmail: runtime.email,
                        live.identity,
                        rhsEmail: live.email)
                }
            } ?? false)
        }
    }
}

struct CodexAccountPromoteOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Argument(help: "Exact managed account UUID or unambiguous email") var account: String = ""
}

struct CodexAccountListRow: Encodable {
    let id: String
    let email: String
    let isSystemAccount: Bool
}

private struct CodexAccountPromotionReceipt: Encodable {
    let id: String
    let changedSystemAuth: Bool
}

enum CodexAccountCLIError: Error, LocalizedError, Equatable {
    case missingSelector, unknownAccount, ambiguousAccount, unsafeHome
    var errorDescription: String? {
        switch self {
        case .missingSelector: "Provide a managed account UUID or email."
        case .unknownAccount: "No matching managed Codex account."
        case .ambiguousAccount: "Several managed accounts share that email. Use an exact UUID."
        case .unsafeHome: "Managed account home is outside the managed home directory."
        }
    }
}

private struct CLICodexManagedHomeFactory: ManagedCodexHomeProducing {
    private var root: URL {
        FileManagedCodexAccountStore.defaultURL().deletingLastPathComponent()
            .appendingPathComponent("managed-codex-homes", isDirectory: true)
    }

    func makeHomeURL() -> URL { self.root.appendingPathComponent(UUID().uuidString, isDirectory: true) }
    func validateManagedHomeForDeletion(_ url: URL) throws {
        guard url.standardizedFileURL.path.hasPrefix(self.root.standardizedFileURL.path + "/") else {
            throw CodexAccountCLIError.unsafeHome
        }
    }
}
