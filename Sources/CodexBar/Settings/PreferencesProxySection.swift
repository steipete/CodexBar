import CodexBarCore
import SwiftUI

extension SettingsStore {
    var networkProxy: String {
        get {
            _ = self.configRevision
            return self.userDefaults.string(forKey: "networkProxy") ?? ""
        }
        set {
            self.userDefaults.set(newValue, forKey: "networkProxy")
            self.configRevision &+= 1
        }
    }
}

struct ProxySettingsSection: View {
    @Binding var proxy: String
    @State private var draft = ""
    @State private var error: String?

    var body: some View {
        Section {
            TextField(L("Proxy (optional)"), text: self.$draft, prompt: Text(verbatim: "http://127.0.0.1:8080"))
                .onSubmit { self.save() }
            HStack {
                Text(L("Leave empty to use the system proxy. Restart CodexBar to apply changes."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("Save")) { self.save() }
                    .disabled(self.draft == self.proxy)
            }
            Text(
                L(
                    "HTTP, HTTPS or SOCKS5 host:port. No proxy authentication. "
                        + "Remote requests fail if the proxy is unavailable. "
                        + "Localhost, loopback, link-local and .local destinations connect directly."))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
        } header: {
            Text(L("Network proxy"))
        }
        .onAppear { self.draft = self.proxy }
    }

    private func save() {
        let value = self.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if !value.isEmpty { _ = try ProviderProxyEndpoint(value) }
            self.proxy = value
            self.draft = value
            self.error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
