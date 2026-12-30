// Adapted from two MIT licensed projects:
//
// anarlog, crates/dictation-ui-macos/swift-lib/src (TextInsertion.swift, ClipboardSnapshot.swift)
// Copyright (c) 2023-present Fastrepl, Inc.
//
// Handy, src-tauri/src/paste_tx (the rules for when a read counts and when to put the clipboard back)
// Copyright (c) 2025 CJ Pais
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import AppKit

/// Everything that was on the clipboard, in every form it came in.
struct ClipboardSnapshot: @unchecked Sendable {
    /// What was on it then, to notice a newer copy.
    let count: Int
    private let items: [[(NSPasteboard.PasteboardType, Data)]]
    var isEmpty: Bool { items.isEmpty }

    /// Forms that promise a file or another app's work cannot be kept.
    private static let promises = ["com.apple.pasteboard.promised", "com.apple.NSFilePromise", "Apple files promise"]
    /// An app may take its time to hand over a large picture. The dictation does not wait for that.
    static let patience = 0.25
    static let mostBytes = 64_000_000

    /// Nil when macOS would ask the owner first, or when it cannot be kept as a whole.
    init?(_ pasteboard: NSPasteboard) {
        guard Self.mayRead(pasteboard) else { return nil }
        let count = pasteboard.changeCount
        let deadline = Date().addingTimeInterval(Self.patience)
        var items: [[(NSPasteboard.PasteboardType, Data)]] = []
        var bytes = 0
        for item in pasteboard.pasteboardItems ?? [] {
            var forms: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                if Self.promises.contains(where: type.rawValue.hasPrefix) { return nil }
                // A form nobody can deliver any more. The others are enough.
                guard let data = item.data(forType: type) else { continue }
                bytes += data.count
                guard bytes <= Self.mostBytes, Date() < deadline else { return nil }
                forms.append((type, data))
            }
            if !forms.isEmpty { items.append(forms) }
        }
        guard pasteboard.changeCount == count else { return nil }
        self.count = count
        self.items = items
    }

    private static let lock = NSLock()
    private static var stuck = 0

    /// Reads it on a thread of its own and waits no longer than `patience`: the
    /// app that copied something has to hand it over, and it may be busy or
    /// stopped for good. Nil then, and the dictation stays on the clipboard.
    static func take(_ pasteboard: NSPasteboard) async -> ClipboardSnapshot? {
        // Threads that never came back are not joined by more of them.
        guard lock.withLock({ stuck < 3 }) else { return nil }
        let (results, reply) = AsyncStream<ClipboardSnapshot?>.makeStream()
        lock.withLock { stuck += 1 }
        nonisolated(unsafe) let pasteboard = pasteboard
        Thread.detachNewThread {
            let snapshot = ClipboardSnapshot(pasteboard)
            lock.withLock { stuck -= 1 }
            reply.yield(snapshot)
        }
        let clock = Task {
            try? await Task.sleep(nanoseconds: UInt64(patience * 1e9))
            reply.yield(nil)
        }
        defer {
            clock.cancel()
            reply.finish()
        }
        for await snapshot in results { return snapshot }
        return nil
    }

    /// Since macOS 15.4 an app that reads the clipboard by itself may bring up
    /// a question. Sotto never causes one: it leaves the clipboard alone then.
    static func mayRead(_ pasteboard: NSPasteboard) -> Bool {
        guard pasteboard.name == .general, #available(macOS 15.4, *) else { return true }
        return pasteboard.accessBehavior == .alwaysAllow
    }

    func write(to pasteboard: NSPasteboard) {
        // Not offered to other devices again: that happened when it was copied.
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let copies = items.map { forms in
            let copy = NSPasteboardItem()
            forms.forEach { copy.setData($0.1, forType: $0.0) }
            return copy
        }
        if !copies.isEmpty { pasteboard.writeObjects(copies) }
    }
}

/// One text on the clipboard, as a promise: macOS asks for it when an app
/// reads it, and that is how Sotto knows. Only the first read can be seen,
/// after that macOS has the text and hands it out by itself.
@MainActor
final class PasteTransaction {
    /// Hands over the text and notes when.
    private final class Provider: NSObject, NSPasteboardItemDataProvider {
        let text: String
        private let lock = NSLock()
        private var first: Date?
        var readAt: Date? { lock.withLock { first } }

        init(_ text: String) { self.text = text }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            lock.withLock { if first == nil { first = Date() } }
            item.setString(text, forType: type)
        }
    }

    /// Clipboard history apps leave out what is marked like this (nspasteboard.org).
    static let marks = ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType", "org.nspasteboard.AutoGeneratedType"]
        .map { NSPasteboard.PasteboardType($0) }

    /// Some apps read more than once per paste, and only the first time can be
    /// seen, so the text stays a little longer than Handy's 0.2 s.
    static let quiet = 0.3
    /// When nobody saw the text arrive in the field, the read may have been a
    /// clipboard history app's. The app itself gets this long after the keystroke.
    static let quietUnseen = 1.2

    let pasteboard: NSPasteboard
    let text: String
    private let provider: Provider
    private var saved: ClipboardSnapshot?
    private var count = 0
    /// When the keystroke was sent. Reads before that were somebody else's.
    private(set) var pressedAt: Date?
    private(set) var isSettled = false
    /// The owner was told that the text is on the clipboard.
    var staysForOwner = false
    /// The field showed the text.
    var isSeen = false

    init(_ text: String, on pasteboard: NSPasteboard, keeping saved: ClipboardSnapshot?) {
        self.text = text
        self.pasteboard = pasteboard
        self.saved = saved
        provider = Provider(text)
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.string])
        Self.marks.forEach { item.setString("", forType: $0) }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.writeObjects([item])
        count = pasteboard.changeCount
    }

    func pressed() { pressedAt = Date() }

    /// An app read the text after the keystroke.
    var isRead: Bool { readAfterPress != nil }
    private var readAfterPress: Date? {
        guard let read = provider.readAt, let pressedAt, read >= pressedAt else { return nil }
        return read
    }
    /// Somebody read it before the keystroke, so the real read cannot be seen any more.
    var wasReadEarly: Bool { provider.readAt != nil && readAfterPress == nil }
    /// Somebody copied something newer. That stays.
    var isReplaced: Bool { pasteboard.changeCount != count }

    /// Puts back what was there, some time after the text was read.
    func finish(_ after: AfterPaste) async {
        while let pressedAt, let read = provider.readAt,
            Date().timeIntervalSince(max(read, pressedAt)) < (isSeen ? Self.quiet : Self.quietUnseen) {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        settle(after)
    }

    func settle(_ after: AfterPaste) {
        guard !isSettled else { return }
        isSettled = true
        defer { saved = nil }
        guard !isReplaced else { return }
        if after == .putBack, !staysForOwner, let saved { return saved.write(to: pasteboard) }
        leave()
    }

    /// The text stays, as a plain copy the owner can paste where they want it.
    func leave() {
        isSettled = true
        saved = nil
        guard !isReplaced else { return }
        Self.put(text, on: pasteboard)
        count = pasteboard.changeCount
    }

    /// For this Mac only, and nothing for clipboard history apps to keep.
    static func put(_ text: String, on pasteboard: NSPasteboard) {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        marks.forEach { item.setString("", forType: $0) }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.writeObjects([item])
    }
}
