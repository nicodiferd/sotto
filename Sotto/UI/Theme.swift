import AppKit
import SwiftUI

/// Role-named design tokens. Views use these, never raw colors or sizes.
enum Theme {
    /// The colours of 3.0 were one value for light and dark, and most of them
    /// too faint as text. With the switch off they are back.
    static var isStrong = true

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// A colour with a value for light, one for dark, and the one 3.0 had.
    private static func color(light: UInt32, dark: UInt32, old: NSColor) -> Color {
        let (light, dark) = (rgb(light), rgb(dark))
        return Color(nsColor: NSColor(name: nil) { appearance in
            guard isStrong else { return old }
            return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    /// Fills, selection and the tint of controls. For words in this colour use `accentText`.
    static let accent = color(light: 0x5F43DB, dark: 0x5F43DB, old: rgb(0x7D5EF5))
    static let accentText = color(light: 0x5438CC, dark: 0xB3A3FF, old: rgb(0x7D5EF5))
    static let accentDeep = Color(red: 0.22, green: 0.17, blue: 0.60)
    /// The bars of a chart and the sign on a number's card: in dark the lighter purple 3.0 had, which the fill is too dim for.
    static let chart = color(light: 0x5F43DB, dark: 0x7D5EF5, old: rgb(0x7D5EF5))
    /// The fill of a stop button and the recording dot. For words use `recordingText`.
    static let recording = color(light: 0xB5222A, dark: 0xF25754, old: rgb(0xF25754))
    static let recordingText = color(light: 0xB5222A, dark: 0xFF8A85, old: rgb(0xF25754))
    static let success = color(light: 0x166B35, dark: 0x5BD08B, old: rgb(0x40B873))
    /// Icons, and the few words that have to be in this colour. A warning in
    /// a sentence is `WarningLabel`: plain words with the icon in colour.
    static let warning = color(light: 0x854C00, dark: 0xFFB84D, old: .systemOrange)
    /// Captions and times that are not in a list row: darker than the
    /// system's secondary, which is under 4.5 to 1 on a light card.
    static let quiet = color(light: 0x595959, dark: 0xC2C2C2, old: .secondaryLabelColor)
    /// Behind a word that matches a search, and behind the line being shown.
    static let match = Color(red: 0.49, green: 0.37, blue: 0.96).opacity(0.28)
    static let matchLine = Color(red: 0.49, green: 0.37, blue: 0.96).opacity(0.10)

    static let brandGradient = LinearGradient(
        colors: [accentDeep, accent], startPoint: .topLeading, endPoint: .bottomTrailing)

    static let cardRadius: CGFloat = 12
    static let cardPadding: CGFloat = 16
    static let sectionSpacing: CGFloat = 20

    /// Every gap and padding on a screen is one of these six.
    /// 20: page margin, between sections or cards, sheet padding. 16: inside a
    /// card, floating panels, bars in a list column. 12: between blocks in a
    /// card, popovers, a row's text to its controls. 8: heading to its card,
    /// between buttons, icon to its words, above and below a row. 4: chevron
    /// or help glyph to its title, lines of a list. 2: a title to its caption.
    enum Space {
        static let s2: CGFloat = 2
        static let s4: CGFloat = 4
        static let s8: CGFloat = 8
        static let s12: CGFloat = 12
        static let s16: CGFloat = 16
        static let s20: CGFloat = 20
    }

    /// The widest a single column gets: what a grouped Form caps itself at, so
    /// a card's edge is at the same place on every tab.
    static let pageWidth: CGFloat = 704
    /// A field or a well.
    static let fieldRadius: CGFloat = 8
    /// A chip, a key, a tab or the highlight of a row.
    static let chipRadius: CGFloat = 6
    /// A marked word.
    static let markRadius: CGFloat = 4

    static func shortDate(_ date: Date, now: Date = Date()) -> String { Sotto.shortDate(date, now: now) }
    static func formatLength(_ seconds: Double) -> String { Sotto.formatLength(seconds) }

    /// Relative heights of the five logo bars.
    static let logoBars: [CGFloat] = [0.38, 0.68, 1.0, 0.68, 0.38]
}

/// The Sotto mark: five rounded bars forming a calm waveform.
struct LogoMark: View {
    var color: Color = .white

    var body: some View {
        GeometryReader { proxy in
            let barWidth = proxy.size.width / 9
            HStack(alignment: .center, spacing: barWidth) {
                ForEach(Array(Theme.logoBars.enumerated()), id: \.offset) { _, height in
                    Capsule()
                        .fill(color)
                        .frame(width: barWidth, height: proxy.size.height * height)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityHidden(true)
    }
}

/// The mark on its gradient tile, used in the dashboard header.
struct LogoTile: View {
    var size: CGFloat = 44

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(Theme.brandGradient)
            .frame(width: size, height: size)
            .overlay(LogoMark().frame(width: size * 0.56, height: size * 0.5))
            .accessibilityHidden(true)
    }
}

struct Card<Content: View>: View {
    /// Above and below. A list of rows that bring their own 8 takes 8 here.
    var vertical = Theme.cardPadding
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, Theme.cardPadding)
            .padding(.vertical, vertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
    }
}

/// Something is wrong, in words anybody can read: the colour is in the icon.
struct WarningLabel: View {
    let text: String
    var symbol = "exclamationmark.triangle.fill"
    init(_ text: String, symbol: String = "exclamationmark.triangle.fill") {
        self.text = text
        self.symbol = symbol
    }

    var body: some View {
        Label {
            Text(text).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(Theme.warning)
        }
    }
}

/// "3 dictations", "1 dictation".
func counted(_ count: Int, _ one: String, _ many: String? = nil) -> String {
    "\(count.formatted()) \(count == 1 ? one : many ?? one + "s")"
}

/// A link in words: the accent as a colour for text, which the tint of
/// controls is too dark for on a dark window.
struct WordLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Theme.accentText)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == WordLinkStyle {
    static var wordLink: WordLinkStyle { WordLinkStyle() }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The title of a block inside a card, with what acts on it at the right.
struct BlockTitle<Actions: View>: View {
    let title: String
    let caption: String?
    let actions: Actions

    init(_ title: String, caption: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.caption = caption
        self.actions = actions()
    }

    var body: some View {
        // The gap is the spacer's alone: 12 at least, not 12 on each side of it.
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.s2) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                if let caption {
                    Text(caption).font(.caption).foregroundStyle(Theme.quiet).lineLimit(2)
                }
            }
            // Before the spacer: or a caption wraps while half the row is empty.
            .layoutPriority(1)
            Spacer(minLength: Theme.Space.s12)
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) { actions }
        }
    }
}

extension BlockTitle where Actions == EmptyView {
    init(_ title: String, caption: String? = nil) {
        self.init(title, caption: caption) { EmptyView() }
    }
}

/// Copies a text and says so for a moment. The first text card of a pane
/// shows the word, the cards below it the icon only.
struct CopyButton: View {
    let what: String
    var showsWord = true
    let text: () -> String
    @State private var copied = false

    init(what: String, showsWord: Bool = true, text: @escaping () -> String) {
        self.what = what
        self.showsWord = showsWord
        self.text = text
    }

    var body: some View {
        if showsWord {
            button
        } else {
            button.labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary).help("Copy")
        }
    }

    private var button: some View {
        Button {
            OutputService.copy(text())
            copied = true
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                copied = false
            }
        } label: {
            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .accessibilityLabel("Copy \(what)")
    }
}

/// The one menu of a pane for what does not fit beside its title. Delete is
/// its last item, after a Divider.
struct MoreMenu<Content: View>: View {
    let what: String
    let content: Content

    init(_ what: String, @ViewBuilder content: () -> Content) {
        self.what = what
        self.content = content()
    }

    var body: some View {
        Menu {
            content
        } label: {
            Label("More", systemImage: "ellipsis.circle").labelStyle(.iconOnly).foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        // Grey like every row icon: inside the window a borderless menu takes the accent.
        .tint(.secondary)
        .help("More")
        .accessibilityLabel("More for \(what)")
    }
}

/// A heading that opens and folds what is below it. Its title stands on the
/// text edge of the cards around it; what it opens sits 8 below.
struct FoldRow: View {
    let title: String
    let detail: String?
    @Binding var isOpen: Bool

    init(_ title: String, detail: String? = nil, isOpen: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOpen = isOpen
    }

    var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s4) {
                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: Theme.Space.s8)
                Text(title).font(.headline)
                if let detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(Theme.quiet)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, Theme.Space.s4)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, Theme.Space.s4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(detail.map { "\(title), \($0)" } ?? title)
        .accessibilityValue(isOpen ? "open" : "folded")
    }
}

/// The one bar a page may have above it: 38 high, with a rule below. A bar
/// with two rows passes them in a VStack, 8 apart.
struct PaneBar<Content: View>: View {
    let inList: Bool
    let content: Content

    init(inList: Bool = false, @ViewBuilder content: () -> Content) {
        self.inList = inList
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.Space.s8) { content }
                .padding(.horizontal, inList ? Theme.Space.s16 : Theme.Space.s20)
                .padding(.vertical, Theme.Space.s8)
                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            Divider()
        }
    }
}

enum MenuBarIcon {
    /// Template image of the five bars, so macOS tints it for light and dark menu bars.
    static let idle: NSImage = {
        let size = NSSize(width: 18, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            let barWidth: CGFloat = 2
            let gap: CGFloat = 1.6
            let total = CGFloat(Theme.logoBars.count) * barWidth + CGFloat(Theme.logoBars.count - 1) * gap
            var x = (rect.width - total) / 2
            NSColor.black.setFill()
            for height in Theme.logoBars {
                let barHeight = max(3, (rect.height - 2) * height)
                let bar = NSRect(x: x, y: (rect.height - barHeight) / 2, width: barWidth, height: barHeight)
                NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
                x += barWidth + gap
            }
            return true
        }
        image.isTemplate = true
        return image
    }()
}

extension Date {
    var relativeDescription: String {
        // The formatter says "in 0 seconds" for something that just happened.
        if abs(timeIntervalSinceNow) < 5 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: self, relativeTo: Date())
    }
}

func formatDuration(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    if total < 60 { return "\(total)s" }
    if total < 3600 { return "\(total / 60)m \(total % 60)s" }
    return "\(total / 3600)h \(total % 3600 / 60)m"
}

/// "Dec 28", or "Dec 28, 2025" in another year.
func shortDate(_ date: Date, now: Date = Date()) -> String {
    let calendar = Calendar.current
    let isThisYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    return date.formatted(isThisYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
}

/// "36 sec", "29 min", "1 h 05 min".
func formatLength(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    if total < 60 { return "\(total) sec" }
    let minutes = max(1, Int((Double(total) / 60).rounded()))
    if minutes < 60 { return "\(minutes) min" }
    return "\(minutes / 60) h \(String(format: "%02d", minutes % 60)) min"
}
