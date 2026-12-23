import AppKit
import SwiftUI

@MainActor
final class ShareStatsPresenter {
    static let shared = ShareStatsPresenter()

    private lazy var windowController = ShareStatsWindowController()

    func present(payload: ShareStatsPayload) {
        self.windowController.update(payload: payload)
        self.windowController.present()
    }
}

@MainActor
final class ShareStatsWindowController: NSWindowController, NSWindowDelegate {
    private(set) var payload: ShareStatsPayload?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 565),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false)
        window.title = L("Share AI Usage")
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        self.showWindow(nil)
        self.window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window else { return }
        self.payload = nil
        let frame = window.frame
        // Clearing the controller resizes the window; keep its reusable geometry with an empty view.
        window.contentViewController = nil
        window.contentView = NSView()
        window.setFrame(frame, display: false)
    }

    func update(payload: ShareStatsPayload) {
        self.payload = payload
        self.window?.contentViewController = NSHostingController(rootView: ShareStatsPreviewView(
            payload: payload,
            copyImage: { [weak self] in
                guard let payload = self?.payload else { return false }
                return ShareStatsExporter.copyImage(payload)
            },
            copyText: { [weak self] in
                if let payload = self?.payload { ShareStatsExporter.copyText(payload) }
            },
            saveImage: { [weak self] in
                guard let payload = self?.payload else { return false }
                return ShareStatsExporter.saveImage(payload)
            }).codexBarLocalized())
    }
}

enum ShareStatsImageCopyFeedback: Equatable {
    case idle
    case copied
    case failed

    var title: String {
        switch self {
        case .idle: L("Copy Image")
        case .copied: L("Image copied")
        case .failed: L("Could not copy image")
        }
    }

    var systemImage: String {
        self == .copied ? "checkmark" : "photo.on.rectangle"
    }
}

private struct ShareStatsPreviewView: View {
    let payload: ShareStatsPayload
    let copyImage: @MainActor () -> Bool
    let copyText: @MainActor () -> Void
    let saveImage: @MainActor () -> Bool

    @State private var statusMessage: String?
    @State private var imageCopyFeedback: ShareStatsImageCopyFeedback = .idle
    @State private var imageCopyResetTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 20) {
            ShareStatsScaledPreview(payload: self.payload)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.18), radius: 18, y: 8)

            HStack(spacing: 12) {
                Button {
                    self.copyImageToPasteboard()
                } label: {
                    Label(
                        self.imageCopyFeedback.title,
                        systemImage: self.imageCopyFeedback.systemImage)
                        .contentTransition(self.reduceMotion ? .identity : .symbolEffect(.replace))
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel(self.imageCopyFeedback.title)

                Button {
                    self.copyText()
                    self.statusMessage = L("Stats copied")
                } label: {
                    Label(L("Copy Stats"), systemImage: "doc.on.doc")
                }

                Button {
                    if self.saveImage() {
                        self.statusMessage = L("Image saved")
                    }
                } label: {
                    Label(L("Save..."), systemImage: "square.and.arrow.down")
                }

                Spacer()

                let message = self.statusMessage ?? L("Nothing is uploaded. This image is created on your Mac.")
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(message)
            }
        }
        .padding(24)
        .frame(minWidth: 780, minHeight: 525)
        .onDisappear {
            self.imageCopyResetTask?.cancel()
        }
    }

    private func copyImageToPasteboard() {
        self.imageCopyResetTask?.cancel()
        let copied = self.copyImage()
        self.setFeedback(copied ? .copied : .failed)
        self.statusMessage = self.imageCopyFeedback.title
        // Reset failures too, so the accessibility label recovers after a failed copy.
        self.imageCopyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.9))
            guard !Task.isCancelled else { return }
            self.setFeedback(.idle)
        }
    }

    private func setFeedback(_ feedback: ShareStatsImageCopyFeedback) {
        if self.reduceMotion || feedback == .failed {
            self.imageCopyFeedback = feedback
        } else {
            withAnimation(.easeOut(duration: 0.12)) {
                self.imageCopyFeedback = feedback
            }
        }
    }
}

private struct ShareStatsScaledPreview: View {
    let payload: ShareStatsPayload

    var body: some View {
        GeometryReader { proxy in
            let scale = min(
                proxy.size.width / ShareStatsCardView.size.width,
                proxy.size.height / ShareStatsCardView.size.height)
            ShareStatsCardView(payload: self.payload)
                .scaleEffect(scale, anchor: .topLeading)
        }
        .aspectRatio(ShareStatsCardView.size.width / ShareStatsCardView.size.height, contentMode: .fit)
    }
}
