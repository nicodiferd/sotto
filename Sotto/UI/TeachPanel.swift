import AppKit
import SwiftUI

/// The small panel for teaching a word. It takes the keyboard without bringing
/// Sotto forward, so the app underneath stays where it is.
@MainActor
final class TeachPanelController {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { close() }
    }

    private let teaching: Teaching
    private let settings: AppSettings
    private let onSaved: (String) -> Void
    private var panel: Panel?

    init(teaching: Teaching, settings: AppSettings, onSaved: @escaping (String) -> Void) {
        self.teaching = teaching
        self.settings = settings
        self.onSaved = onSaved
    }

    /// Waits for a text that is still on its way, which would land in the panel.
    var whenFree: (@escaping @MainActor () -> Void) -> Void = { $0() }

    func open() {
        guard settings.isOn(.teach) else { return }
        if let panel, panel.isVisible { return panel.close() }
        Task {
            let selected = await Teaching.selection()
            whenFree {
                self.teaching.begin(selected: selected)
                self.show()
            }
        }
    }

    private func show() {
        let panel = panel ?? make()
        self.panel = panel
        panel.contentView = NSHostingView(rootView: TeachView(teaching: teaching, onClose: { [weak self] in self?.panel?.close() }, onSave: { [weak self] in self?.save() }))
        panel.setContentSize(panel.contentView?.fittingSize ?? NSSize(width: 480, height: 240))
        let mouse = NSEvent.mouseLocation
        if let frame = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + frame.height * 0.62))
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func make() -> Panel {
        let panel = Panel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 240), styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: true)
        panel.title = "Teach Sotto"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    private func save() {
        guard let message = teaching.save() else { return }
        panel?.close()
        onSaved(message)
    }
}

struct TeachView: View {
    @ObservedObject var teaching: Teaching
    var onClose: () -> Void = {}
    var onSave: () -> Void = {}
    @FocusState private var focus: Field?
    private enum Field { case wrong, right }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Teach a word").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Sotto wrote").gridColumnAlignment(.trailing)
                    TextField("Sotto wrote", text: $teaching.wrong, prompt: Text("Optional"))
                        .focused($focus, equals: .wrong)
                }
                GridRow {
                    Text("It should be")
                    TextField("It should be", text: $teaching.right, prompt: Text("The right spelling"))
                        .focused($focus, equals: .right)
                }
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .onSubmit(onSave)
            if let last = teaching.last { sentence(last.deliveredText) }
            Text(consequence)
                .font(.callout)
                .foregroundStyle(Directory.quiet)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
                Button("Save", action: onSave).keyboardShortcut(.defaultAction).disabled(!teaching.canSave)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(.background)
        .tint(Theme.accent)
        .onAppear { focus = teaching.wrong.isEmpty ? .wrong : .right }
    }

    /// The last dictation. A click on a word takes it.
    private func sentence(_ text: String) -> some View {
        let words = text.split(whereSeparator: \.isWhitespace).prefix(40).map(String.init)
        return VStack(alignment: .leading, spacing: 4) {
            Text("In your last dictation").font(.callout).foregroundStyle(Directory.quiet)
            FlowRow(spacing: 2) {
                ForEach(Array(words.enumerated()), id: \.offset) { _, word in
                    let bare = word.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                    let isChosen = !bare.isEmpty && teaching.wrong.split(separator: " ").contains { $0.caseInsensitiveCompare(bare) == .orderedSame }
                    Button {
                        teaching.wrong = bare
                        focus = .right
                    } label: {
                        Text(word)
                            .padding(.horizontal, 2)
                            .background(isChosen ? Theme.match : .clear, in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Take \(bare)")
                }
            }
        }
    }

    private var consequence: String {
        if teaching.isOrdinary { return "\u{201C}\(teaching.wrong)\u{201D} is an everyday word, so it is only changed in this text. Sotto listens for the right one from now on." }
        let (wrong, right) = (teaching.wrong.trimmingCharacters(in: .whitespaces), teaching.right.trimmingCharacters(in: .whitespaces))
        if let owner = teaching.owner {
            return "\u{201C}\(wrong)\u{201D} belongs to \(owner) in your Directory, so it is only changed in this text. Sotto listens for the right one from now on."
        }
        if teaching.canSave, !wrong.isEmpty, teaching.isRule { return "From now on \u{201C}\(wrong)\u{201D} is written \u{201C}\(right)\u{201D} every time." }
        return "Sotto listens for the word from now on, and your last dictation in History is put right."
    }
}

/// Words that wrap like text.
struct FlowRow: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = rows(width, subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.reduce(0) { $0 + $1.height + spacing } - (rows.isEmpty ? 0 : spacing))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if var last = rows.last, last.width + spacing + size.width <= width {
                last.items.append(index)
                last.width += spacing + size.width
                last.height = max(last.height, size.height)
                rows[rows.count - 1] = last
            } else {
                rows.append(([index], size.width, size.height))
            }
        }
        return rows
    }
}
