import CodexBarCore
import Commander
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

struct PluginSecretOptions: CommanderParsable {
    @Argument(help: "Installed user plugin ID") var plugin: String = ""
    @Argument(help: "Declared secure setting key") var key: String = ""
    @Flag(name: .long("json"), help: "Emit a secret-free result as JSON") var json: Bool = false
}

extension CodexBarCLI {
    static func pluginCommandDescriptor() -> CommandDescriptor {
        CommandDescriptor(
            name: "plugin",
            abstract: "Manage user-plugin secrets",
            discussion: nil,
            signature: CommandSignature(),
            subcommands: [
                CommandDescriptor(
                    name: "secret",
                    abstract: "Set or remove a declared plugin secret",
                    discussion: nil,
                    signature: CommandSignature(),
                    subcommands: [
                        self.commandDescriptor("set", "Read a secret from piped stdin", options: PluginSecretOptions()),
                        self.commandDescriptor("unset", "Remove a saved secret", options: PluginSecretOptions()),
                    ]),
            ])
    }

    static func readPluginSecret(isTerminal: Bool, read: () throws -> Data) throws -> String {
        guard !isTerminal else {
            throw CLIArgumentError("Pipe the secret into stdin; interactive secret entry is not supported.")
        }
        guard var input = try String(data: read(), encoding: .utf8),
              !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw CLIArgumentError("Stdin must contain a non-empty UTF-8 secret.") }
        while input.last?.isNewline == true {
            input.removeLast()
        }
        return input
    }

    static func runPluginSecret(path: [String], values: ParsedValues) {
        let output = CLIOutputPreferences.from(values: values)
        do {
            guard path == ["plugin", "secret", "set"] || path == ["plugin", "secret", "unset"],
                  values.positional.count == 2
            else { throw CLIArgumentError("Use codexbar plugin secret set|unset <plugin> <key>.") }
            guard let id = ProviderInstanceID(rawValue: values.positional[0]),
                  let plugin = UserProviderPluginRegistry.plugin(for: id)
            else { throw CLIArgumentError("Plugin was not found. Use codexbar plugins list.") }
            let key = values.positional[1]
            guard plugin.manifest.settings.contains(where: { $0.key == key && $0.kind == .secure }) else {
                throw CLIArgumentError("The plugin does not declare that key as a secure setting.")
            }
            let store = CodexBarConfigStore()
            let baseline = try store.loadSnapshot()
            if let data = baseline.data, baseline.config != nil {
                let original = try CodexBarConfig.decode(from: data)
                guard original.version == CodexBarConfig.currentVersion else {
                    throw CLIArgumentError("Cannot update plugin secrets in an unsupported config schema.")
                }
                let matches = original.providers.count(where: { $0.id == id })
                    + original.unavailableProviders.count(where: { ProviderInstanceID(rawValue: $0.id) == id })
                guard matches <= 1 else {
                    throw CLIArgumentError("Cannot update a config with duplicate records for this plugin.")
                }
            }
            var config = baseline.config ?? CodexBarConfig.makeDefault()
            guard !config.unavailableProviders.contains(where: { ProviderInstanceID(rawValue: $0.id) == id }) else {
                throw CLIArgumentError("Cannot update this plugin's config schema without losing fields.")
            }
            var entry = config.providerConfig(for: id) ?? ProviderConfig(id: id)
            let value: String? = if path.last == "set" {
                try self.readPluginSecret(isTerminal: isatty(STDIN_FILENO) == 1) {
                    try FileHandle.standardInput.readToEnd() ?? Data()
                }
            } else {
                nil
            }
            var secrets = entry.pluginSecrets ?? [:]
            secrets[key] = value
            entry.pluginSecrets = secrets.isEmpty ? nil : secrets
            config.setProviderConfig(entry)
            let data = if let original = baseline.data, baseline.config != nil {
                try CodexBarConfig.replacingPluginConfig(entry, in: original)
            } else {
                try store.encodedData(for: config)
            }
            try store.saveEncodedData(data, ifUnchanged: baseline.data)
            if output.format == .json {
                Self.printJSON(["status": "ok"], pretty: output.pretty)
            } else {
                print(value == nil ? "Plugin secret removed." : "Plugin secret saved.")
            }
        } catch let error as CLIArgumentError {
            Self.exit(code: .failure, message: error.localizedDescription, output: output, kind: .args)
        } catch CodexBarConfigStoreError.configChanged {
            Self.exit(code: .failure, message: "config changed, retry", output: output, kind: .config)
        } catch {
            // Decoder and filesystem diagnostics must never include stdin or config contents.
            Self.exit(
                code: .failure,
                message: "Could not update plugin secret; check the config file and permissions.",
                output: output,
                kind: .config)
        }
    }
}
