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
        let isDark = scheme == .dark || paper == "dark"
        var p = isDark ? DSPalette.dark : DSPalette.light
        if paper == "sepia" {
            p.surface = Color(hex: 0xF7F1E3)
            p.text = Color(hex: 0x2B2118)
            p.text2 = Color(hex: 0x6B5B45)
        }
        return p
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
    var hairline: Color
    var rowHover: Color

    static let light = DSPalette(
        bg: Color(hex: 0xF2F2F7),
        surface: Color(hex: 0xFFFFFF),
        surface2: Color(hex: 0xFAFAFC),
        text: Color(hex: 0x1D1D1F),
        text2: Color(hex: 0x6E6E73),
        text3: Color(hex: 0x8E8E93),
        accent: Color(hex: 0x007AFF),
        accentSoft: Color(hex: 0x007AFF).opacity(0.10),
        hairline: Color.black.opacity(0.08),
        rowHover: Color.black.opacity(0.035)
    )

    static let dark = DSPalette(
        bg: Color(hex: 0x141416),
        surface: Color(hex: 0x1D1D1F),
        surface2: Color(hex: 0x232326),
        text: Color(hex: 0xF5F5F7),
        text2: Color(hex: 0xA1A1A6),
        text3: Color(hex: 0x6E6E73),
        accent: Color(hex: 0x0A84FF),
        accentSoft: Color(hex: 0x0A84FF).opacity(0.10),
        hairline: Color.white.opacity(0.10),
        rowHover: Color.white.opacity(0.05)
    )
}
