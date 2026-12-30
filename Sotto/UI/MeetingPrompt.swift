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
        let size = Self.size(folded: false)
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: MeetingPromptView(watcher: watcher))
        // The panel says how large it is, not the words in it.
        host.sizingOptions = []
        panel.contentView = host

        subscription = watcher.$offer.combineLatest(watcher.$isFolded)
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] offer, isFolded in
                if offer == nil { self?.panel.orderOut(nil) } else { self?.show(folded: isFolded) }
            }
    }

    static func size(folded: Bool) -> NSSize { folded ? NSSize(width: 260, height: 44) : NSSize(width: 380, height: 132) }

    private func show(folded: Bool) {
        // One that is there already stays on its display.
        let mouse = NSEvent.mouseLocation
        let screen = (panel.isVisible ? panel.screen : nil) ?? NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let size = Self.size(folded: folded)
        if let frame = screen?.visibleFrame {
            panel.setFrame(NSRect(x: frame.maxX - size.width - 12, y: frame.maxY - size.height - 8, width: size.width, height: size.height), display: true)
        }
        panel.orderFrontRegardless()
    }
}

struct MeetingPromptView: View {
    @ObservedObject var watcher: MeetingWatcher

    var body: some View {
        Group {
            if let offer = watcher.offer {
                if watcher.isFolded { line(offer) } else { card(offer) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(watcher.isFolded ? 4 : 8)
    }

    /// A question nobody answered, out of the way until it is clicked.
    private func line(_ offer: MeetingWatcher.Offer) -> some View {
        Button { watcher.unfold() } label: {
            HStack(spacing: 8) {
                Image(systemName: "person.2.wave.2").foregroundStyle(.white.opacity(0.85)).accessibilityHidden(true)
                Text(offer.line).font(.callout.weight(.semibold)).lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.black.opacity(0.88), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .colorScheme(.dark)
        .help("Show")
        .accessibilityHint("Shows the question")
    }

    private func card(_ offer: MeetingWatcher.Offer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: offer.kind == .upcoming ? "calendar" : "person.2.wave.2")
                    .font(.title2)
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
                if case .call(let app) = offer.kind {
                    Button("Never for \(app)") { watcher.mute() }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                Button(offer.answers.no) { watcher.dismiss() }
                    .buttonStyle(.bordered)
                Button(offer.answers.yes) { watcher.accept() }
                    .buttonStyle(.borderedProminent)
                    .tint(records(offer) ? Theme.recording : Theme.accent)
            }
            .controlSize(.regular)
        }
        .padding(16)
        .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .foregroundStyle(.white)
        .colorScheme(.dark)
    }

    /// Whether yes begins a recording.
    private func records(_ offer: MeetingWatcher.Offer) -> Bool {
        switch offer.kind {
        case .call, .upcoming, .next, .over: return true
        case .ended, .silent, .started, .trouble, .quietCall: return false
        }
    }
}
