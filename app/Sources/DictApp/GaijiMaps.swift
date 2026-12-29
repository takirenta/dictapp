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
        41271: "o",
        41263: "e",
        41269: "i",
        41279: "u",
        41251: "ɒ",
        41283: "æ",
        41276: "ɔ",
        41274: "ɔ",
        41330: "y",
        41322: "A",
        41260: "ɜ",
        41325: "E",
        41303: "é",
        41326: "O",
        41334: "I",
        41323: "a",
        41313: "ç",
        41341: "U",
        41340: "ï",
        41512: "ê",
        41514: "ö",
        41508: "â",
    ]

    /// Narrow-font (narrow = phonetic / symbol) mapping for a dictionary title, if any.
    static func narrow(forTitle title: String) -> [Int: String]? {
        if title.contains("ジーニアス英和〈第３版〉") { return genius3 }
        return nil
    }
}
