import Foundation

/// Per-dictionary gaiji maps: EPWING narrow-font (外字) code → Unicode text.
/// Built offline from the dictionary's own pronunciation strings
/// (see `core/src/bin/gaijidump.rs` + CMUdict alignment). Unmapped codes stay bitmaps.
enum GaijiMaps {
    /// ジーニアス英和〈第３版〉・和英〈第２版〉辞典 (大修館 Genius)
    static let genius3: [Int: String] = [
        41525: "/",
        41541: "ˈ",
        41521: "ˌ",
        41300: "ː",
        41258: "ə",
        41261: "ə",
        41262: "e",
        41268: "ɪ",
        41252: "ɑ",
        41284: "æ",
        41256: "ʌ",
        41257: "ʌ",
        41255: "ʌ",
        41249: "a",
        41250: "a",
        41285: "a",
        41270: "o",
        41275: "ɔ",
        41278: "u",
        41290: "ŋ",
        41291: "θ",
        41292: "ð",
        41293: "ʃ",
        41294: "tʃ",
        41298: "ʒ",
        41299: "dʒ",
        41289: "ɡ",
        41253: "ɒ",
        41259: "ɜ",
        41254: "ã",
        41304: "è",
        41302: "à",
    ]

    /// Narrow-font (narrow = phonetic / symbol) mapping for a dictionary title, if any.
    static func narrow(forTitle title: String) -> [Int: String]? {
        if title.contains("ジーニアス英和〈第３版〉") { return genius3 }
        return nil
    }
}
