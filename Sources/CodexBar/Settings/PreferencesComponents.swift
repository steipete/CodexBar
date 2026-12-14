import AppKit
import KeyboardShortcuts
import SwiftUI

/// Colored rounded-square symbol used for app panes in the settings sidebar,
/// mirroring the System Settings sidebar style.
struct SettingsIconChip: View {
    static let side: CGFloat = 20

    let systemImage: String
    let color: Color

    var body: some View {
        Image(systemName: self.systemImage)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: Self.side, height: Self.side)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(LinearGradient(
                        colors: [self.color.opacity(0.85), self.color],
                        startPoint: .top,
                        endPoint: .bottom)))
            .accessibilityHidden(true)
    }
}

extension Form {
    func settingsFormStyle() -> some View {
        self.formStyle(.grouped)
            .toggleStyle(.switch)
            .scrollContentBackground(.hidden)
    }
}

/// Two-line label for grouped-form rows that genuinely need a supporting sentence.
struct SettingsRowLabel: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let subtitle: String?

    init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(self.title)
                .foregroundStyle(self.isEnabled ? .primary : .secondary)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension Toggle where Label == SettingsRowLabel {
    @MainActor
    init(_ title: String, subtitle: String, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { SettingsRowLabel(title, subtitle: subtitle) }
    }
}

/// Section footer for grouped forms. macOS renders bare footer text trailing-aligned
/// at body size, which reads badly for long captions; this pins it leading at footnote
/// size in secondary color, matching System Settings captions.
struct SettingsSectionFooter<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        self.content
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension SettingsSectionFooter where Content == Text {
    init(_ text: String) {
        self.init { Text(text) }
    }
}

@MainActor
struct GlobalShortcutRecorder: NSViewRepresentable {
    let name: KeyboardShortcuts.Name
    static let preferredWidth: CGFloat = 170

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> KeyboardShortcuts.RecorderCocoa {
        let recorder = KeyboardShortcuts.RecorderCocoa(for: self.name)
        context.coordinator.attach(to: recorder)
        return recorder
    }

    func updateNSView(_ nsView: KeyboardShortcuts.RecorderCocoa, context: Context) {
        nsView.shortcutName = self.name
        context.coordinator.attach(to: nsView)
    }

    func sizeThatFits(
        _: ProposedViewSize,
        nsView: KeyboardShortcuts.RecorderCocoa,
        context: Context)
        -> CGSize?
    {
        Self.fittedSize(intrinsicHeight: nsView.intrinsicContentSize.height)
    }

    static func fittedSize(intrinsicHeight: CGFloat) -> CGSize {
        CGSize(width: self.preferredWidth, height: intrinsicHeight)
    }

    @MainActor
    final class Coordinator: NSObject {
        private weak var recorder: KeyboardShortcuts.RecorderCocoa?
        private var placeholderObservation: NSKeyValueObservation?
        private var localizedPlaceholder = ""

        override init() {
            super.init()
            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(self.textDidBeginEditing(_:)),
                name: NSControl.textDidBeginEditingNotification,
                object: nil)
            center.addObserver(
                self,
                selector: #selector(self.textDidEndEditing(_:)),
                name: NSControl.textDidEndEditingNotification,
                object: nil)
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func attach(to recorder: KeyboardShortcuts.RecorderCocoa) {
            if self.recorder !== recorder {
                self.placeholderObservation = nil
                self.recorder = recorder
                self.placeholderObservation = recorder.observe(\.placeholderString) { [weak self] _, _ in
                    // AppKit properties change on the main actor, including deferred recorder cleanup.
                    MainActor.assumeIsolated {
                        self?.restorePlaceholder()
                    }
                }
            }
            self.updatePlaceholder(isRecording: recorder.currentEditor() != nil)
        }

        @objc private func textDidBeginEditing(_ notification: Notification) {
            guard notification.object as? KeyboardShortcuts.RecorderCocoa === self.recorder else { return }
            self.updatePlaceholder(isRecording: true)
        }

        @objc private func textDidEndEditing(_ notification: Notification) {
            guard notification.object as? KeyboardShortcuts.RecorderCocoa === self.recorder else { return }
            self.updatePlaceholder(isRecording: false)
        }

        private func updatePlaceholder(isRecording: Bool) {
            self.localizedPlaceholder = L(isRecording ? "press_shortcut" : "record_shortcut")
            self.restorePlaceholder()
        }

        private func restorePlaceholder() {
            guard let recorder = self.recorder,
                  recorder.placeholderString != self.localizedPlaceholder else { return }
            recorder.placeholderString = self.localizedPlaceholder
        }
    }
}

// MARK: - Legacy building blocks (Debug pane)

@MainActor
struct PreferenceToggleRow: View {
    let title: String
    let subtitle: String?
    @Binding var binding: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5.4) {
            Toggle(isOn: self.$binding) {
                Text(self.title)
                    .font(.body)
            }
            .toggleStyle(.checkbox)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

@MainActor
struct SettingsSection<Content: View>: View {
    let title: String?
    let caption: String?
    private let content: () -> Content

    init(
        title: String? = nil,
        caption: String? = nil,
        @ViewBuilder content: @escaping () -> Content)
    {
        self.title = title
        self.caption = caption
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            if let caption {
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 14) {
                self.content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
func copySettingsText(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
}
