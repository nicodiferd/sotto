import AppKit
import SwiftUI

/// The colours of the captions, one set for dark and one for light. Every
/// word in them, dim ones included, is at least 7 to 1 on its ground: the
/// self test measures it.
struct CaptionInk: Equatable {
    var ground: UInt32
    /// Behind a line that is marked, and behind a word that was looked for.
    var marked: UInt32
    var found: UInt32
    var text: UInt32
    /// Words that may still change, and everything said about the captions.
    var quiet: UInt32
    var edge: UInt32
    /// The owner first, then the others.
    var names: [UInt32]
    var warning: UInt32
    var recording: UInt32
    var isDark: Bool

    static let dark = CaptionInk(
        ground: 0x1B1B1E, marked: 0x33304A, found: 0x5A4A00, text: 0xFFFFFF, quiet: 0xC4C4CA, edge: 0x4A4A50,
        names: [0xCFC4FF, 0x9AD8FF, 0xFFD494, 0xA6E8BB, 0xFFC2CE, 0x8FE6E2], warning: 0xFFC66B, recording: 0xFF6B66, isDark: true)
    static let light = CaptionInk(
        ground: 0xFFFFFF, marked: 0xE9E5FC, found: 0xFFE98A, text: 0x111114, quiet: 0x45454B, edge: 0xC9C9CF,
        names: [0x3D27A3, 0x0A466F, 0x5E3700, 0x0E4B26, 0x7D1534, 0x004B49], warning: 0x6B3D00, recording: 0xB5222A, isDark: false)

    static func of(_ look: CaptionLook, isMacDark: Bool) -> CaptionInk {
        switch look {
        case .dark: return dark
        case .light: return light
        case .auto: return isMacDark ? dark : light
        }
    }

    func name(_ index: Int) -> UInt32 { index < 0 ? quiet : index == 0 ? names[0] : names[1 + (index - 1) % (names.count - 1)] }

    static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// By the rule of WCAG.
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func light(_ hex: UInt32) -> Double {
            func part(_ shift: UInt32) -> Double {
                let value = Double((hex >> shift) & 0xFF) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * part(16) + 0.7152 * part(8) + 0.0722 * part(0)
        }
        let (x, y) = (light(a), light(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

extension Color {
    init(ink hex: UInt32) { self.init(nsColor: CaptionInk.color(hex)) }
}
