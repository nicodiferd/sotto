import AppKit
import Combine
import SwiftUI

/// The floating pill that shows recording and progress. It never takes focus,
/// so the app being dictated into stays frontmost.
@MainActor
final class HUDController {
    private let panel: NSPanel
    private var subscription: AnyCancellable?

    init(controller: DictationController) {
        let size = NSSize(width: 360, height: 64)
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: HUDView(controller: controller))

        subscription = controller.$phase
            .removeDuplicates()
            .sink { [weak self] phase in
                if phase == .idle { self?.hide() } else { self?.show() }
            }
    }

    private func show() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let origin = NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + 72)
            panel.setFrameOrigin(origin)
        }
        panel.orderFrontRegardless()
    }

    private func hide() {
        panel.orderOut(nil)
    }
}

struct HUDView: View {
    @ObservedObject var controller: DictationController

    var body: some View {
        pill
            .padding(.horizontal, 16)
            .frame(height: 40)
            .background(.black.opacity(0.86), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.snappy(duration: 0.2), value: controller.phase)
    }

    @ViewBuilder private var pill: some View {
        switch controller.phase {
        case .idle:
            EmptyView()
        case .recording:
            HStack(spacing: 10) {
                Circle().fill(Theme.recording).frame(width: 8, height: 8)
                LevelMeter(levels: controller.levels)
                if let started = controller.recordingStarted {
                    Text(started, style: .timer)
                        .font(.system(.callout, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.8))
                }
                if controller.handsFree {
                    Text("Tap to finish")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(controller.handsFree ? "Recording hands-free. Tap the shortcut to finish." : "Recording")
        case .transcribing:
            working("Transcribing")
        case .polishing:
            working("Polishing")
        case .done(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .font(.callout.weight(.medium))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Theme.success)
        case .notice(let message):
            Label(message, systemImage: "info.circle.fill")
                .font(.callout.weight(.medium))
                .lineLimit(1)
        }
    }

    private func working(_ title: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .colorScheme(.dark)
            Text(title).font(.callout.weight(.medium))
        }
    }
}

/// Scrolling bars driven by microphone loudness.
struct LevelMeter: View {
    let levels: [Float]

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(.white)
                    .frame(width: 2.5, height: max(3, CGFloat(level) * 24))
            }
        }
        .frame(height: 24)
        .animation(.linear(duration: 0.08), value: levels)
    }
}
