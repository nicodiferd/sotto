import AppKit
import ApplicationServices

/// Where the text cursor is on screen, for a pill that sits near it. Reads
/// geometry only: no text, no titles. Runs off the main thread and gives up
/// quickly, because some apps answer slowly or not at all.
enum CaretFinder {
    struct Found: Equatable {
        /// The text cursor, in screen points with the origin at the bottom left.
        var caret: NSRect
        /// The field it is in.
        var field: NSRect?
    }

    static func find(app: pid_t) -> Found? {
        guard AXIsProcessTrusted() else { return nil }
        let application = AXUIElementCreateApplication(app)
        AXUIElementSetMessagingTimeout(application, 0.15)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
            let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.15)
        let field = frame(of: element)

        var range: CFTypeRef?
        var bounds: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success, let range,
            AXUIElementCopyParameterizedAttributeValue(
                element, kAXBoundsForRangeParameterizedAttribute as CFString, range, &bounds) == .success,
            let bounds, CFGetTypeID(bounds) == AXValueGetTypeID()
        {
            var rect = CGRect.zero
            if AXValueGetValue(bounds as! AXValue, .cgRect, &rect), rect.height > 0, let caret = flipped(rect) {
                return Found(caret: caret, field: field)
            }
        }
        // No caret, but a field: its left end stands in for it.
        guard let field else { return nil }
        return Found(caret: NSRect(x: field.minX, y: field.minY, width: 1, height: field.height), field: field)
    }

    private static func frame(of element: AXUIElement) -> NSRect? {
        var position: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
            AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
            let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent),
            extent.width > 0, extent.height > 0
        else { return nil }
        return flipped(CGRect(origin: origin, size: extent))
    }

    /// Accessibility counts from the top of the first display, AppKit from its bottom.
    static func flipped(_ rect: CGRect, height: CGFloat? = nil) -> NSRect? {
        guard let height = height ?? NSScreen.screens.first?.frame.height else { return nil }
        return NSRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }
}
