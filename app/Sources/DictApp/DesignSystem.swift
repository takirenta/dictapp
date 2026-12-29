import SwiftUI
import Foundation

func highlighted(_ text: String, query: String, base: Color, highlight: Color) -> AttributedString {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else {
        var plain = AttributedString(text)
        plain.foregroundColor = base
        return plain
    }
    var out = AttributedString()
    var cursor = text.startIndex
    while cursor < text.endIndex,
          let match = text.range(
              of: q,
              options: [.caseInsensitive, .diacriticInsensitive],
              range: cursor..<text.endIndex,
              locale: .current
          ) {
        if cursor < match.lowerBound {
            var piece = AttributedString(String(text[cursor..<match.lowerBound]))
            piece.foregroundColor = base
            out.append(piece)
        }
        var hit = AttributedString(String(text[match]))
        hit.foregroundColor = highlight
        hit.backgroundColor = highlight.opacity(0.18)
        out.append(hit)
        cursor = match.upperBound
    }
    if cursor < text.endIndex {
        var piece = AttributedString(String(text[cursor...]))
        piece.foregroundColor = base
        out.append(piece)
    }
    return out
}

// MARK: - Design tokens (Apple HIG / Reader First)

enum DS {
    // Spacing scale: 4, 8, 12, 16, 24, 32, 40
    static let sp4: CGFloat = 4
    static let sp8: CGFloat = 8
    static let sp12: CGFloat = 12
    static let sp16: CGFloat = 16
    static let sp24: CGFloat = 24
    static let sp32: CGFloat = 32
    static let sp40: CGFloat = 40

    // Type scale
    static let caption: CGFloat = 11
    static let body: CGFloat = 13
    static let read: CGFloat = 15
    static let title: CGFloat = 22
    static let large: CGFloat = 20

    // Metrics
    static let controlH: CGFloat = 30
    static let hitMinH: CGFloat = 44
    static let toolbarH: CGFloat = 52

    // Radius
    static let rSmall: CGFloat = 7
    static let rMedium: CGFloat = 10
    static let rWindow: CGFloat = 12

    static func font(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    static func palette(scheme: ColorScheme, paper: String) -> DSPalette {
        if paper == "sepia" { return .sepia }
        return .system   // dynamic system colours follow the effective appearance
    }
}

extension Color {
    init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
}

struct DSPalette {
    var bg: Color
    var surface: Color
    var surface2: Color
    var text: Color
    var text2: Color
    var text3: Color
    var accent: Color
    var accentSoft: Color
    var onAccent: Color
    var hairline: Color
    var rowHover: Color

    /// Apple dynamic system colours (macOS HIG "System colors"):
    /// label / secondaryLabel / tertiaryLabel, separatorColor, controlAccentColor …
    /// They follow Light/Dark, Increase Contrast and the user's accent colour automatically.
    static let system = DSPalette(
        bg: Color(nsColor: .windowBackgroundColor),
        surface: Color(nsColor: .textBackgroundColor),
        surface2: Color(nsColor: .windowBackgroundColor),
        text: Color(nsColor: .labelColor),
        // Apple's secondary/tertiary labels are meant for large type; opacities are
        // tuned so 11–13 pt text still clears WCAG AA on both appearances.
        text2: Color(nsColor: .labelColor).opacity(0.74),
        text3: Color(nsColor: .labelColor).opacity(0.65),
        accent: Color(nsColor: .controlAccentColor),
        accentSoft: Color(nsColor: .controlAccentColor).opacity(0.14),
        onAccent: Color.white,
        hairline: Color(nsColor: .separatorColor),
        rowHover: Color(nsColor: .unemphasizedSelectedContentBackgroundColor).opacity(0.55)
    )

    /// Paper-like sepia: deliberately warm/unlinked to the system appearance.
    static let sepia = DSPalette(
        bg: Color(hex: 0xEFE8D8),
        surface: Color(hex: 0xF8F2E5),
        surface2: Color(hex: 0xF3ECDB),
        text: Color(hex: 0x2B2118),
        text2: Color(hex: 0x5F4E38),
        text3: Color(hex: 0x776349),
        accent: Color(hex: 0x2F5E8C),
        accentSoft: Color(hex: 0x2F5E8C).opacity(0.12),
        onAccent: Color(hex: 0xFFFFFF),
        hairline: Color(hex: 0x2B2118).opacity(0.12),
        rowHover: Color(hex: 0x2B2118).opacity(0.05)
    )
}
