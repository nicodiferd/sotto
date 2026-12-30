import AppKit
import SwiftUI

/// The words themselves. A text view of AppKit, because text that is only
/// ever changed at its end keeps everything above it exactly where it was,
/// also while somebody reads there and an hour of words is above.
struct CaptionText: NSViewRepresentable {
    var rows: [CaptionsController.Row]
    var ink: CaptionInk
    var size: CGFloat
    /// The end stays in sight. Turned off by scrolling up.
    @Binding var isFollowing: Bool
    /// Words looked for, and the line to bring into sight.
    var query = ""
    var focus: Int?
    /// Marks a line. Nil when there is nothing to mark.
    var mark: ((Int) -> Void)?

    func makeNSView(context: Context) -> CaptionScroll { CaptionScroll() }

    func updateNSView(_ view: CaptionScroll, context: Context) {
        view.onFollow = { follows in DispatchQueue.main.async { if isFollowing != follows { isFollowing = follows } } }
        view.text.onMark = mark
        view.show(rows, ink: ink, size: size, query: query, focus: focus, follows: isFollowing)
    }
}

final class CaptionScroll: NSScrollView {
    let text: CaptionTextView
    var onFollow: ((Bool) -> Void)?
    private var rows: [CaptionsController.Row] = []
    private var lengths: [Int] = []
    private var ink = CaptionInk.dark
    private var size: CGFloat = 0
    private var query = ""
    private var focus: Int?
    private var follows = true
    /// The view moves by itself right now, nobody is scrolling.
    private var isMoving = false
    private let cover = NSView()

    init() {
        let storage = NSTextStorage(), layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.allowsNonContiguousLayout = false
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        text = CaptionTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)
        text.isEditable = false
        text.isSelectable = false
        text.drawsBackground = false
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainerInset = NSSize(width: 18, height: 6)
        text.setAccessibilityLabel("Captions")
        documentView = text
        cover.wantsLayer = true
        cover.isHidden = true
        addSubview(cover, positioned: .above, relativeTo: contentView)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var toEnd: CGFloat { text.frame.height - contentView.bounds.maxY }

    @objc private func moved() {
        guard !isMoving else { return }
        cover.isHidden = true
        let atEnd = toEnd <= 12
        guard atEnd != follows else { return }
        follows = atEnd
        onFollow?(atEnd)
    }

    override func layout() {
        isMoving = true
        super.layout()
        fitText()
        if follows, focus == nil { goToEnd() }
        isMoving = false
    }

    /// As wide as the window and as high as its words.
    private func fitText() {
        guard contentSize.width > 1, let layout = text.layoutManager, let container = text.textContainer else { return }
        if text.frame.width != contentSize.width { text.setFrameSize(NSSize(width: contentSize.width, height: text.frame.height)) }
        layout.ensureLayout(for: container)
        // The empty line behind the last break is no line.
        let height = layout.usedRect(for: container).height - layout.extraLineFragmentUsedRect.height + 2 * text.textContainerInset.height
        if abs(text.frame.height - height) > 0.5 { text.setFrameSize(NSSize(width: contentSize.width, height: height)) }
    }

    private func goToEnd() {
        contentView.scroll(to: NSPoint(x: 0, y: max(0, text.frame.height - contentView.bounds.height)))
        reflectScrolledClipView(contentView)
        coverHalfLine()
    }

    /// Half a line at the upper edge reads as clutter: it is covered while the captions run.
    private func coverHalfLine() {
        let top = contentView.bounds.minY - text.textContainerOrigin.y
        var height: CGFloat = 0
        if follows, focus == nil, top > 0, let layout = text.layoutManager, let container = text.textContainer, layout.numberOfGlyphs > 0 {
            let line = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndex(for: NSPoint(x: 1, y: top), in: container), effectiveRange: nil)
            // Never all there is in a very low window.
            if line.minY < top - 1, line.maxY > top, line.maxY - top < contentSize.height - line.height { height = line.maxY - top }
        }
        cover.layer?.backgroundColor = CaptionInk.color(ink.ground).cgColor
        cover.frame = NSRect(x: 0, y: 0, width: contentSize.width, height: height)
        cover.isHidden = height == 0
    }

    func show(_ new: [CaptionsController.Row], ink: CaptionInk, size: CGFloat, query: String, focus: Int?, follows: Bool) {
        isMoving = true
        defer { isMoving = false }
        let isNewLook = ink != self.ink || size != self.size || query != self.query
        let isNewFocus = focus != self.focus
        (self.ink, self.size, self.query, self.focus) = (ink, size, query, focus)
        self.follows = follows
        scrollerKnobStyle = ink.isDark ? .light : .dark
        // Only what is different is replaced: nearly always the last lines.
        var first = 0
        if !isNewLook { while first < min(rows.count, new.count), rows[first] == new[first] { first += 1 } }
        var last = 0
        if !isNewLook { while last < min(rows.count, new.count) - first, rows[rows.count - 1 - last] == new[new.count - 1 - last] { last += 1 } }
        if first < rows.count - last || first < new.count - last, let storage = text.textStorage {
            // Names and cuts come above the words somebody reads: those stay where they are.
            let top = contentView.bounds.minY
            let held = follows || focus != nil ? nil : firstWord().map { ($0, height(of: $0) - top) }
            let from = lengths[..<first].reduce(0, +), length = lengths[first..<(rows.count - last)].reduce(0, +)
            let pieces = new[first..<(new.count - last)].map(line)
            let joined = NSMutableAttributedString()
            pieces.forEach(joined.append)
            storage.beginEditing()
            storage.replaceCharacters(in: NSRange(location: from, length: length), with: joined)
            storage.endEditing()
            lengths.replaceSubrange(first..<(rows.count - last), with: pieces.map(\.length))
            rows = new
            var place = 0
            text.lines = zip(new, lengths).map { row, length in
                defer { place += length }
                return (row.id, NSRange(location: place, length: length), row.line.isMarked)
            }
            text.markColor = CaptionInk.color(ink.marked)
            fitText()
            if let (word, distance) = held {
                let place = height(of: word) - distance
                if abs(place - top) > 0.5 {
                    contentView.scroll(to: NSPoint(x: 0, y: max(0, min(place, text.frame.height - contentView.bounds.height))))
                    reflectScrolledClipView(contentView)
                }
            }
            text.needsDisplay = true
        }
        if let focus, isNewFocus, let range = text.lines.first(where: { $0.id == focus })?.range {
            let rect = text.rect(of: range)
            contentView.scroll(to: NSPoint(x: 0, y: max(0, min(rect.midY - contentView.bounds.height / 2, text.frame.height - contentView.bounds.height))))
            reflectScrolledClipView(contentView)
            coverHalfLine()
        } else if follows, focus == nil {
            goToEnd()
        } else {
            coverHalfLine()
        }
    }

    /// Where a word stands in the text of its row.
    private static func offset(of index: Int, in row: CaptionsController.Row) -> Int {
        let name = row.showsName ? (row.speaker.map { $0.name.utf16.count + 1 } ?? 0) : 0
        return name + row.line.words[..<index].reduce(0) { $0 + $1.text.utf16.count + 1 }
    }

    /// The first word in sight, by its side and time: its line may get another number.
    func firstWord() -> (track: MeetingSegment.Track, start: Double)? {
        guard let layout = text.layoutManager, let container = text.textContainer, layout.numberOfGlyphs > 0 else { return nil }
        let y = contentView.bounds.minY - text.textContainerOrigin.y + size * 0.6
        let place = layout.characterIndexForGlyph(at: layout.glyphIndex(for: NSPoint(x: 1, y: y), in: container))
        guard let index = text.lines.firstIndex(where: { NSMaxRange($0.range) > place }) else { return nil }
        let row = rows[index], within = place - text.lines[index].range.location
        let word = row.line.words.indices.last { Self.offset(of: $0, in: row) <= within } ?? 0
        return row.line.words.isEmpty ? nil : (row.line.track, row.line.words[word].start)
    }

    /// The upper edge of the line of text a word stands in.
    func height(of word: (track: MeetingSegment.Track, start: Double)) -> CGFloat {
        for (index, row) in rows.enumerated() where row.line.track == word.track {
            guard let place = row.line.words.firstIndex(where: { $0.start == word.start }), let layout = text.layoutManager else { continue }
            let glyph = layout.glyphIndexForCharacter(at: text.lines[index].range.location + Self.offset(of: place, in: row))
            return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + text.textContainerOrigin.y
        }
        return contentView.bounds.minY
    }

    private func line(_ row: CaptionsController.Row) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = (size * 0.18).rounded()
        paragraph.paragraphSpacing = (size * 0.3).rounded()
        if row.showsName, let speaker = row.speaker {
            let name = NSMutableParagraphStyle()
            name.paragraphSpacingBefore = (size * 0.25).rounded()
            name.lineBreakMode = .byTruncatingTail
            out.append(NSAttributedString(string: speaker.name + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: max(12, (size * 0.68).rounded()), weight: .semibold),
                .foregroundColor: CaptionInk.color(ink.name(speaker.color)), .paragraphStyle: name,
            ]))
        }
        // The same weight for sure and unsure: a word that settles does not move the next one.
        let font = NSFont.systemFont(ofSize: size, weight: .medium)
        for (index, word) in row.line.words.enumerated() {
            out.append(NSAttributedString(string: (index == 0 ? "" : " ") + word.text, attributes: [
                .font: font, .foregroundColor: CaptionInk.color(word.isSure ? ink.text : ink.quiet), .paragraphStyle: paragraph,
            ]))
        }
        out.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: paragraph]))
        if !query.isEmpty {
            let whole = out.string as NSString
            var from = 0
            while from < whole.length {
                let found = whole.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: from, length: whole.length - from))
                guard found.location != NSNotFound, found.length > 0 else { break }
                out.addAttributes([.backgroundColor: CaptionInk.color(ink.found), .foregroundColor: CaptionInk.color(ink.text)], range: found)
                from = found.location + found.length
            }
        }
        return out
    }
}

/// A click marks a line, a drag moves the window.
final class CaptionTextView: NSTextView {
    var lines: [(id: Int, range: NSRange, isMarked: Bool)] = []
    var markColor = NSColor.clear
    var onMark: ((Int) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func rect(of range: NSRange) -> NSRect {
        guard let layoutManager, let textContainer else { return .zero }
        // Without the line break at its end, which reaches into the space below.
        let range = NSRange(location: range.location, length: max(0, range.length - 1))
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    override func draw(_ dirtyRect: NSRect) {
        for line in lines where line.isMarked {
            let box = rect(of: line.range)
            let area = NSRect(x: 6, y: box.minY - 3, width: bounds.width - 12, height: box.height + 6)
            guard area.intersects(dirtyRect) else { continue }
            markColor.setFill()
            NSBezierPath(roundedRect: area, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }

    private func line(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        return lines.first { rect(of: $0.range).insetBy(dx: -18, dy: -2).contains(point) }?.id
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let start = NSEvent.mouseLocation
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                if let id = line(at: event) { onMark?(id) }
                return
            }
            let now = NSEvent.mouseLocation
            if hypot(now.x - start.x, now.y - start.y) > 4 { return window.performDrag(with: event) }
        }
    }

    /// A click for whoever cannot use the mouse.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let onMark, let last = lines.last?.id else { return nil }
        return [NSAccessibilityCustomAction(name: "Mark the newest line") { onMark(last); return true }]
    }
}
