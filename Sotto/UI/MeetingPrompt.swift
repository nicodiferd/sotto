import AppKit
import Combine
import SwiftUI

/// The small panel that offers to record a call. It floats in the top right
/// corner and never takes focus from the call.
@MainActor
final class MeetingPromptController {
    private let panel: NSPanel
    private var subscription: AnyCancellable?

    init(watcher: MeetingWatcher) {
        let size = NSSize(width: 380, height: 132)
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: MeetingPromptView(watcher: watcher))

        subscription = watcher.$offer
            .removeDuplicates()
            .sink { [weak self] offer in
                if offer == nil { self?.panel.orderOut(nil) } else { self?.show() }
            }
    }

    private func show() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.maxX - panel.frame.width - 12, y: frame.maxY - panel.frame.height - 8))
        }
        panel.orderFrontRegardless()
    }
}

struct MeetingPromptView: View {
    @ObservedObject var watcher: MeetingWatcher

    var body: some View {
        Group {
            if let offer = watcher.offer {
                card(offer)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(8)
    }

    private func card(_ offer: MeetingWatcher.Offer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: offer.kind == .upcoming ? "calendar" : "person.2.wave.2")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(offer.headline)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Text(offer.detail)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                if case .call = offer.kind {
                    Button("Never for This App") { watcher.mute() }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                Button(isEnded(offer) ? "Keep Recording" : "Not Now") { watcher.dismiss() }
                    .buttonStyle(.bordered)
                Button(isEnded(offer) ? "Stop Meeting" : "Record") { watcher.accept() }
                    .buttonStyle(.borderedProminent)
                    .tint(isEnded(offer) ? Theme.accent : Theme.recording)
            }
            .controlSize(.regular)
        }
        .padding(14)
        .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .foregroundStyle(.white)
        .colorScheme(.dark)
    }

    private func isEnded(_ offer: MeetingWatcher.Offer) -> Bool {
        if case .ended = offer.kind { return true }
        return false
    }
}
