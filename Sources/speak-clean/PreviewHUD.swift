import AppKit
import Observation
import SwiftUI

/// Observable state rendered by the floating HUD.
@Observable
@MainActor
final class PreviewHUDModel {
    var rawText: String = ""
    var previewText: String?
    var status: String = ""
}

/// Floating, non-activating HUD shown while recording and finalizing.
/// It never becomes key, never steals focus, and is click-through.
@MainActor
final class PreviewHUDController {
    private let model = PreviewHUDModel()
    private var panel: NSPanel?

    init() {}

    func show(raw: String, preview: String?, status: String) {
        model.rawText = raw
        model.previewText = preview
        model.status = status
        present()
    }

    func update(raw: String, preview: String?, status: String) {
        model.rawText = raw
        model.previewText = preview
        model.status = status
        if panel?.isVisible != true {
            present()
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func present() {
        let panel = panel ?? makePanel()
        self.panel = panel
        position(panel)
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let contentRect = NSRect(x: 0, y: 0, width: 580, height: 150)
        let panel = HUDWindow(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let hosting = NSHostingView(rootView: PreviewHUDView(model: model))
        hosting.frame = NSRect(origin: .zero, size: contentRect.size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        return panel
    }

    private func position(_ panel: NSPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let origin = NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.minY + 96
        )
        panel.setFrameOrigin(origin)
    }
}

private final class HUDWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct PreviewHUDView: View {
    let model: PreviewHUDModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 7, height: 7)
                Text(model.status)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            if !model.rawText.isEmpty {
                Text(model.rawText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let preview = model.previewText, !preview.isEmpty {
                Text(preview)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
        .frame(width: 564, height: 134, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .padding(8)
    }
}
