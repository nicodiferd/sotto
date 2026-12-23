import AppKit
import SwiftUI

/// Role-named design tokens. Views use these, never raw colors or sizes.
enum Theme {
    static let accent = Color(red: 0.49, green: 0.37, blue: 0.96)
    static let accentDeep = Color(red: 0.22, green: 0.17, blue: 0.60)
    static let recording = Color(red: 0.95, green: 0.34, blue: 0.33)
    static let success = Color(red: 0.25, green: 0.72, blue: 0.45)
    static let warning = Color.orange
    /// Behind a word that matches a search, and behind the line being shown.
    static let match = accent.opacity(0.28)
    static let matchLine = accent.opacity(0.10)

    static let brandGradient = LinearGradient(
        colors: [accentDeep, accent], startPoint: .topLeading, endPoint: .bottomTrailing)

    static let cardRadius: CGFloat = 12
    static let cardPadding: CGFloat = 16
    static let sectionSpacing: CGFloat = 20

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
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(Theme.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
    }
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
