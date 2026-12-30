import SwiftUI

/// Colours of the pill. It is dark over any background, so these do not
/// follow light and dark mode: each is checked for contrast on the pill itself.
enum PillInk {
    /// Red, green, blue and opacity, so that the self test can work out the contrast.
    struct Ink {
        let red, green, blue, opacity: Double
        var color: Color { Color(red: red, green: green, blue: blue).opacity(opacity) }
    }

    static let groundInk = Ink(red: 0.09, green: 0.09, blue: 0.10, opacity: 0.94)
    static let textInk = Ink(red: 1, green: 1, blue: 1, opacity: 1)
    static let quietInk = Ink(red: 1, green: 1, blue: 1, opacity: 0.66)
    static let dimInk = Ink(red: 1, green: 1, blue: 1, opacity: 0.42)
    static let warningInk = Ink(red: 1.0, green: 0.72, blue: 0.26, opacity: 1)
    static let recordingInk = Ink(red: 1.0, green: 0.40, blue: 0.38, opacity: 1)
    static let successInk = Ink(red: 0.36, green: 0.82, blue: 0.54, opacity: 1)
    static let violetInk = Ink(red: 0.66, green: 0.58, blue: 1.0, opacity: 1)

    static let ground = groundInk.color
    static let edge = Color.white.opacity(0.16)
    static let text = textInk.color
    /// For second lines. Still text: at least 4.5 to 1 on the ground.
    static let quiet = quietInk.color
    /// For what is not ready yet. Never the only carrier of a word that matters.
    static let dim = dimInk.color
    static let warning = warningInk.color
    static let recording = recordingInk.color
    static let success = successInk.color
    static let button = Color.white.opacity(0.14)
    static let violet = violetInk.color

    /// Contrast of an ink on the pill, when the pill lies on a page of the given grey (0 black, 1 white).
    static func contrast(_ ink: Ink, page: Double) -> Double {
        func mix(_ top: Double, _ under: Double, _ opacity: Double) -> Double { top * opacity + under * (1 - opacity) }
        let ground = [groundInk.red, groundInk.green, groundInk.blue].map { mix($0, page, groundInk.opacity) }
        let top = zip([ink.red, ink.green, ink.blue], ground).map { mix($0, $1, ink.opacity) }
        func luminance(_ rgb: [Double]) -> Double {
            let linear = rgb.map { $0 <= 0.039_28 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.212_6 * linear[0] + 0.715_2 * linear[1] + 0.072_2 * linear[2]
        }
        let (a, b) = (luminance(top), luminance(ground))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// The pill and, above it, the words heard so far. Draws a `PillFace` and
/// nothing else.
struct PillView: View {
    let face: PillFace
    var look: PillLook = .classic
    var size: PillSize = .regular
    /// The mouse is over it: the buttons show.
    var isPointedAt = false
    /// Words go under the pill when it sits at the top of the screen.
    var wordsBelow = false
    var act: (PillAction) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The corners of the pill, for whoever has to know whether a point is on it.
    static func corner(_ look: PillLook, height: CGFloat) -> CGFloat { look == .classic ? min(height / 2, 20) : 14 }

    /// Room for the shadow, so it is not cut by the panel's edge.
    static let margin: CGFloat = 14

    var body: some View {
        VStack(spacing: 6) {
            if !wordsBelow { words }
            pill
            if wordsBelow { words }
        }
        .padding(Self.margin)
        .fixedSize()
        .environment(\.pillAct, act)
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: face.state)
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: isPointedAt)
    }

    @ViewBuilder private var words: some View {
        if !face.live.isEmpty, face.state == .recording || face.state == .transcribing || face.state == .cleaning {
            LiveWordsView(words: face.live, width: size == .small ? 280 : 340)
        }
    }

    @ViewBuilder private var pill: some View {
        switch look {
        case .classic: ClassicPill(face: face.drawn(with: buttons), size: size, buttons: buttons)
        case .bold: BoldPill(face: face.drawn(with: buttons), size: size, buttons: buttons)
        }
    }

    /// Buttons that belong to a question are always there. The others wait for the mouse.
    private var buttons: [PillAction] {
        switch face.state {
        case .asking, .notice, .problem: return face.actions
        default: return isPointedAt ? face.actions : []
        }
    }

    /// A message: on one line when it is short, on up to three of a fixed width when it is long.
    @ViewBuilder fileprivate static func wrapped(_ text: Text, isLong: Bool, width: CGFloat) -> some View {
        if isLong {
            text.lineLimit(3).multilineTextAlignment(.leading).frame(width: width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            text.lineLimit(1).fixedSize()
        }
    }

    fileprivate static func button(_ action: PillAction, small: Bool, act: @escaping (PillAction) -> Void) -> some View {
        Button { act(action) } label: {
            Group {
                if let symbol = action.symbol {
                    Image(systemName: symbol).font(.system(size: small ? 9 : 10, weight: .bold))
                        .frame(width: small ? 20 : 24, height: small ? 20 : 24)
                } else {
                    Text(action.title).font(.system(size: small ? 11 : 12, weight: .medium)).lineLimit(1).fixedSize()
                        .padding(.horizontal, 9).frame(height: small ? 20 : 24)
                }
            }
            .foregroundStyle(PillInk.text)
            .background(PillInk.button, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(action.help)
        .accessibilityLabel(action.symbol == nil ? action.title : action.help)
    }
}

// MARK: Classic

/// As in 3.0: one dark capsule with a dot, the level and a clock. It now
/// also says what it is waiting for and how it ended.
private struct ClassicPill: View {
    let face: PillFace
    let size: PillSize
    let buttons: [PillAction]
    @Environment(\.pillAct) private var act

    private var small: Bool { size == .small }
    private var height: CGFloat { small ? 30 : 40 }

    var body: some View {
        HStack(spacing: small ? 7 : 10) {
            content
            if !buttons.isEmpty {
                HStack(spacing: 5) { ForEach(buttons, id: \.self) { PillView.button($0, small: small, act: act) } }
                    .padding(.leading, 2)
            }
        }
        .padding(.horizontal, small ? 11 : 16)
        .frame(minHeight: height)
        .padding(.vertical, twoLines ? 6 : 0)
        .background(PillInk.ground, in: shape)
        .overlay(shape.strokeBorder(edge, lineWidth: face.hearing == .silent ? 1.5 : 0.5))
        .shadow(color: .black.opacity(0.28), radius: 9, y: 3)
        .foregroundStyle(PillInk.text)
        .accessibilityElement(children: buttons.isEmpty ? .ignore : .contain)
        .accessibilityLabel(face.spoken)
    }

    private var shape: some InsettableShape {
        RoundedRectangle(cornerRadius: twoLines ? 16 : height / 2, style: .continuous)
    }

    private var edge: Color {
        face.state == .recording && face.hearing == .silent ? PillInk.warning : PillInk.edge
    }

    private var twoLines: Bool {
        switch face.state {
        case .notice(let text), .problem(let text): return text.count > 44
        case .recording: return face.hearing != .fine && face.underSilence != nil
        default: return false
        }
    }

    private var font: Font { .system(size: small ? 12 : 13, weight: .medium) }
    private var caption: Font { .system(size: small ? 10.5 : 11.5, weight: .medium) }

    @ViewBuilder private var content: some View {
        switch face.state {
        case .hidden:
            EmptyView()
        case .arming:
            Circle().strokeBorder(PillInk.dim, lineWidth: 1.5).frame(width: 8, height: 8)
            PillBars(levels: face.levels, count: small ? 14 : 26, height: small ? 16 : 24).opacity(0.35)
            // The clock's room is there from the start, so the pill does not jump when it comes in.
            Text("0:00")
                .font(.system(size: small ? 12 : 14, weight: .regular, design: .rounded).monospacedDigit())
                .foregroundStyle(PillInk.dim)
                .accessibilityHidden(true)
            chip
        case .recording:
            if face.hearing == .fine {
                Circle().fill(PillInk.recording).frame(width: 8, height: 8)
                PillBars(levels: face.levels, count: small ? 14 : 26, height: small ? 16 : 24)
            } else {
                Image(systemName: "mic.slash.fill").font(.system(size: small ? 11 : 12, weight: .semibold))
                    .foregroundStyle(PillInk.warning)
                VStack(alignment: .leading, spacing: 0) {
                    Text(face.hearing == .silent ? PillWords.noSound(nil) : PillWords.notHearing(nil)).font(font)
                    if let microphone = face.underSilence {
                        Text(microphone).font(caption).foregroundStyle(PillInk.quiet).truncationMode(.middle)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: small ? 230 : 280, alignment: .leading)
                .fixedSize()
            }
            if let started = face.started {
                Text(started, style: .timer)
                    .font(.system(size: small ? 12 : 14, weight: .regular, design: .rounded).monospacedDigit())
                    .foregroundStyle(PillInk.quiet)
            }
            if face.handsFree, buttons.isEmpty, face.hearing == .fine {
                Text("Tap to finish").font(caption).foregroundStyle(PillInk.quiet)
            }
            chip
            if face.finishing > 0 { finishing }
            if let note = face.note, face.hearing == .fine { Text(note).font(caption).foregroundStyle(PillInk.quiet).lineLimit(1) }
        case .transcribing:
            working("Transcribing")
        case .cleaning:
            working(face.oldWords ? "Polishing" : "Cleaning up")
        case .ended(let text):
            Image(systemName: "checkmark.circle.fill").font(.system(size: small ? 13 : 15))
                .symbolRenderingMode(.palette).foregroundStyle(Color.black.opacity(0.85), PillInk.success)
            Text(text).font(font).lineLimit(1)
            if let note = face.note { Text(note).font(caption).foregroundStyle(PillInk.quiet).lineLimit(1) }
        case .notice(let text):
            Image(systemName: "info.circle.fill").font(.system(size: small ? 13 : 15)).foregroundStyle(PillInk.quiet)
            message(text)
        case .problem(let text):
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: small ? 12 : 14)).foregroundStyle(PillInk.warning)
            message(text)
        case .asking(let text):
            Text(text).font(font).lineLimit(1)
        }
    }

    private func message(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            PillView.wrapped(Text(text).font(font), isLong: text.count > 44, width: small ? 250 : 300)
            if let note = face.note { Text(note).font(caption).foregroundStyle(PillInk.quiet).lineLimit(1) }
        }
    }

    @ViewBuilder private var chip: some View {
        if let chip = face.chip {
            Text(chip).font(caption).foregroundStyle(PillInk.text)
                .padding(.horizontal, 7).frame(height: small ? 18 : 20)
                .background(PillInk.violet.opacity(0.32), in: Capsule())
        }
    }

    private var finishing: some View {
        Text(PillWords.finishing(face.finishing)).font(caption).foregroundStyle(PillInk.quiet)
            .padding(.leading, 8)
            .overlay(alignment: .leading) { Rectangle().fill(PillInk.edge).frame(width: 1, height: 14) }
    }

    private func working(_ title: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).colorScheme(.dark)
            Text(title).font(font)
            if let note = face.note { Text(note).font(caption).foregroundStyle(PillInk.quiet).lineLimit(1) }
            if face.finishing > 0 { finishing }
        }
    }
}

// MARK: Bold

/// The bolder one: a tile with a lamp that carries the state by colour and
/// symbol, the clock as the headline, and the level as one moving shape.
private struct BoldPill: View {
    let face: PillFace
    let size: PillSize
    let buttons: [PillAction]
    @Environment(\.pillAct) private var act

    private var small: Bool { size == .small }
    private var lampSize: CGFloat { small ? 24 : 32 }

    var body: some View {
        HStack(spacing: small ? 8 : 11) {
            lamp
            VStack(alignment: .leading, spacing: 1) {
                headline
                if let line = second {
                    Text(line).font(.system(size: small ? 10.5 : 11.5, weight: .medium)).foregroundStyle(PillInk.quiet)
                        .lineLimit(1)
                }
            }
            if showsWave {
                Wave(levels: face.levels).fill(tint.opacity(face.state == .arming ? 0.3 : 0.9))
                    .frame(width: small ? 54 : 84, height: small ? 20 : 28)
            }
            if let chip = face.chip {
                Text(chip).font(.system(size: small ? 10.5 : 11.5, weight: .semibold)).foregroundStyle(PillInk.text)
                    .padding(.horizontal, 7).frame(height: small ? 18 : 21)
                    .background(PillInk.violet.opacity(0.32), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            if !buttons.isEmpty {
                HStack(spacing: 5) { ForEach(buttons, id: \.self) { PillView.button($0, small: small, act: act) } }
            }
        }
        .padding(.leading, small ? 7 : 9)
        .padding(.trailing, small ? 11 : 15)
        .padding(.vertical, small ? 6 : 8)
        .background(PillInk.ground, in: shape)
        .overlay(shape.strokeBorder(tint.opacity(face.state == .arming ? 0.25 : 0.6), lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .foregroundStyle(PillInk.text)
        .accessibilityElement(children: buttons.isEmpty ? .ignore : .contain)
        .accessibilityLabel(face.spoken)
    }

    private var shape: some InsettableShape { RoundedRectangle(cornerRadius: small ? 11 : 14, style: .continuous) }

    private var showsWave: Bool {
        (face.state == .recording && face.hearing == .fine) || face.state == .arming
    }

    private var tint: Color {
        switch face.state {
        case .hidden, .arming: return PillInk.dim
        case .recording: return face.hearing == .fine ? PillInk.recording : PillInk.warning
        case .transcribing, .cleaning: return PillInk.violet
        case .ended: return PillInk.success
        case .notice, .asking: return PillInk.quiet
        case .problem: return PillInk.warning
        }
    }

    private var symbol: String {
        switch face.state {
        case .hidden, .arming: return "mic"
        case .recording: return face.hearing == .fine ? "mic.fill" : "mic.slash.fill"
        case .transcribing: return "waveform"
        case .cleaning: return "sparkles"
        case .ended: return "checkmark"
        case .notice: return "info"
        case .problem: return "exclamationmark"
        case .asking: return "questionmark"
        }
    }

    private var lamp: some View {
        ZStack {
            RoundedRectangle(cornerRadius: small ? 7 : 9, style: .continuous).fill(tint.opacity(face.state == .arming ? 0.18 : 0.26))
            if face.state == .transcribing || face.state == .cleaning {
                ProgressView().controlSize(.small).colorScheme(.dark)
            } else {
                Image(systemName: symbol).font(.system(size: small ? 11 : 14, weight: .bold)).foregroundStyle(tint)
            }
        }
        .frame(width: lampSize, height: lampSize)
    }

    private var headlineFont: Font { .system(size: small ? 13 : 15, weight: .semibold, design: .rounded) }

    @ViewBuilder private var headline: some View {
        switch face.state {
        case .hidden: EmptyView()
        case .arming: Text("0:00").font(headlineFont.monospacedDigit()).foregroundStyle(PillInk.dim)
        case .recording:
            if face.hearing != .fine {
                Text(face.hearing == .silent ? PillWords.noSound(nil) : PillWords.notHearing(nil)).font(headlineFont).lineLimit(1)
            } else if let started = face.started {
                Text(started, style: .timer).font(headlineFont.monospacedDigit())
            } else {
                Text("0:00").font(headlineFont.monospacedDigit())
            }
        case .transcribing: Text("Transcribing").font(headlineFont)
        case .cleaning: Text(face.oldWords ? "Polishing" : "Cleaning up").font(headlineFont)
        case .ended(let text), .asking(let text): Text(text).font(headlineFont).lineLimit(1)
        case .notice(let text), .problem(let text):
            PillView.wrapped(
                Text(text).font(.system(size: small ? 12 : 13, weight: .semibold)), isLong: text.count > 40, width: small ? 240 : 290)
        }
    }

    /// The smaller line under the headline.
    private var second: String? {
        switch face.state {
        case .recording:
            if face.hearing != .fine { return face.underSilence }
            var parts: [String] = []
            if face.handsFree, buttons.isEmpty { parts.append("Tap to finish") }
            if face.finishing > 0 { parts.append(PillWords.finishing(face.finishing)) }
            if let note = face.note { parts.append(note) }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        case .transcribing, .cleaning:
            var parts: [String] = []
            if let note = face.note { parts.append(note) }
            if face.finishing > 0 { parts.append(PillWords.finishing(face.finishing)) }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        default:
            return face.note
        }
    }
}

// MARK: Parts

private struct PillActKey: EnvironmentKey {
    static let defaultValue: (PillAction) -> Void = { _ in }
}

extension EnvironmentValues {
    var pillAct: (PillAction) -> Void {
        get { self[PillActKey.self] }
        set { self[PillActKey.self] = newValue }
    }
}

/// Scrolling bars driven by microphone loudness.
struct PillBars: View {
    let levels: [Float]
    var count = 26
    var height: CGFloat = 24
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = Array(levels.suffix(count))
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<count, id: \.self) { index in
                let level = index < count - shown.count ? 0 : shown[index - (count - shown.count)]
                Capsule().fill(.white).frame(width: 2.5, height: max(3, CGFloat(level) * height))
            }
        }
        .frame(height: height)
        .animation(reduceMotion ? nil : .linear(duration: 0.08), value: levels)
    }
}

/// The level as one closed shape, mirrored around the middle line.
struct Wave: Shape {
    var levels: [Float]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let values = levels.isEmpty ? [0, 0] : levels
        let step = rect.width / CGFloat(max(1, values.count - 1))
        func y(_ index: Int, _ sign: CGFloat) -> CGFloat {
            rect.midY + sign * max(1, CGFloat(values[index]) * rect.height / 2)
        }
        path.move(to: CGPoint(x: rect.minX, y: y(0, -1)))
        for index in 1..<values.count {
            let x = rect.minX + CGFloat(index) * step
            path.addQuadCurve(
                to: CGPoint(x: x, y: y(index, -1)), control: CGPoint(x: x - step / 2, y: y(index - 1, -1)))
        }
        for index in stride(from: values.count - 1, through: 0, by: -1) {
            let x = rect.minX + CGFloat(index) * step
            path.addLine(to: CGPoint(x: x, y: y(index, 1)))
        }
        path.closeSubpath()
        return path
    }
}

/// The last two lines of what was heard so far. Words that may still change are dimmer.
struct LiveWordsView: View {
    let words: [LiveWord]
    var width: CGFloat = 340

    var body: some View {
        text
            .font(.system(size: Self.fontSize))
            // Always the room of two, so that the pill stays where it is when the second one begins.
            .lineLimit(2, reservesSpace: true)
            // Only a net: the words are cut to fit before they are drawn. Should the two ever
            // measure differently, the newest words are the ones that stay.
            .truncationMode(.head)
            .multilineTextAlignment(.leading)
            .frame(width: width - 24, alignment: .bottomLeading)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(PillInk.ground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(PillInk.edge, lineWidth: 0.5))
            .accessibilityHidden(true)
    }

    static let fontSize: CGFloat = 13

    private var text: Text {
        LiveWords.tail(words, fitting: width - 24, font: .systemFont(ofSize: Self.fontSize)).enumerated().reduce(Text("")) { result, entry in
            let (index, word) = entry
            return result + Text((index == 0 ? "" : " ") + word.text).foregroundColor(word.isSure ? PillInk.text : PillInk.quiet)
        }
    }
}

extension LiveWords {
    /// The newest words that fit the given number of lines at this width,
    /// beginning with a whole word: a line never starts inside one.
    nonisolated static func tail(_ words: [LiveWord], fitting width: CGFloat, font: NSFont, lines: Int = 2) -> [LiveWord] {
        let room = NSLayoutManager().defaultLineHeight(for: font) * CGFloat(lines) + 0.5
        func fits(_ count: Int) -> Bool {
            let text = words.suffix(count).map(\.text).joined(separator: " ")
            let size = NSAttributedString(string: text, attributes: [.font: font])
                .boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
            return size.height <= room
        }
        guard !fits(words.count) else { return words }
        // The more words, the more room they take: look for the most that fit.
        var (low, high) = (1, words.count - 1)
        while low < high {
            let middle = (low + high + 1) / 2
            if fits(middle) { low = middle } else { high = middle - 1 }
        }
        return Array(words.suffix(low))
    }
}
