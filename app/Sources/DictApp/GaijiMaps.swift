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
        41329: "y",
        41505: "ü",
        41511: "ñ",
        41328: "ô",
        41335: "E",
        41333: "ë",
        41338: "ä",
        41332: "Z",
        41336: "U",
        41337: "I",
        41537: "T",
        41538: "V",
        41518: "~",
        41510: "ã",
        41301: "á",
        41339: "ř",
        41546: "n",
        41540: "Z",
        41528: "Č",
        41305: "í",
        41520: "˘",
        41550: "t",
        41280: "ə",
        41534: "p",
        41535: "q",
        41533: "Î",
        41307: "ó",
        41516: "¯",
        41519: "þ",
        41327: "I",
        41515: "h",
        41542: "θ",
    ]

    /// 研究社　新英和（第７版）・和英（第５版）中辞典
    static let kenkyusha7: [Int: String] = [
        41586: "ɪ",
        41583: "ə",
        41537: "ɪ",
        41588: "ʊ",
        41296: "ʌ",
        41290: "a",
        41293: "o",
        41591: "ʃ",
        41592: "ʒ",
        41593: "ŋ",
        41589: "θ",
        41539: "ʊ",
        41555: "ɪ",
        41590: "ð",
        41319: "a",
        41557: "ʊ",
        41322: "o",
        41587: "ɔ",
    ]

    /// 研究社　新英和大辞典　第６版
    static let kenkyusha6: [Int: String] = [
        41586: "ɪ",
        41583: "ə",
        41546: "ɪ",
        41545: "ɛ",
        41312: "ʌ",
        41305: "a",
        41306: "e",
        42068: "l",
        41591: "ʃ",
        41592: "ʒ",
        41593: "ŋ",
        42787: "əl",
        41588: "ʊ",
        41589: "θ",
        41548: "ʊ",
        41819: "ən",
        41585: "ɛ",
        41332: "a",
        41338: "ʌ",
        41555: "ɪ",
        41590: "ð",
        41554: "ɛ",
        41333: "e",
        41581: "ʌ",
        41557: "ʊ",
        42791: "əm",
        41587: "ɔ",
        41556: "ɔ",
    ]

    /// 研究社　リーダーズ英和辞典　第３版
    static let readers3: [Int: String] = [
        41586: "ɪ",
        41546: "ɪ",
        41588: "ʊ",
        41278: "a",
        41545: "ɛ",
        41279: "e",
        41312: "ʌ",
        41281: "o",
        41591: "ʃ",
        41589: "θ",
        41593: "ŋ",
        41590: "ð",
        41554: "ɛ",
        41338: "ʌ",
    ]

    /// 研究社リーダーズ＋プラスＶ２
    static let readersplus: [Int: String] = [
        41583: "ə",
        41586: "ɪ",
        41536: "ɛ",
        41537: "ɪ",
        41588: "ʊ",
        41278: "a",
        41279: "e",
        41296: "ʌ",
        41281: "o",
        41591: "ʃ",
        41592: "ʒ",
        41593: "ŋ",
        41589: "θ",
        41554: "ɛ",
        41555: "ɪ",
        41333: "e",
        41590: "ð",
        41332: "a",
        41335: "o",
        41557: "ʊ",
        41545: "ɛ",
        41269: "k",
    ]

    /// Narrow-font (narrow = phonetic / symbol) mapping for a dictionary title, if any.
    // MARK: - Bundled tables (EBMac-style per-dictionary maps, narrow+wide)

    private struct TableJSON: Decodable {
        let h: [String: String]
        let z: [String: String]
    }
    private struct RuleJSON: Decodable {
        let match: String
        let table: String
    }
    private struct BundleJSON: Decodable {
        let dicts: [RuleJSON]
        let tables: [String: TableJSON]
        let generic: TableJSON
    }
    private struct Loaded {
        let rules: [RuleJSON]
        let tables: [String: (narrow: [Int: String], wide: [Int: String])]
        let generic: (narrow: [Int: String], wide: [Int: String])
    }

    private static func intKeys(_ d: [String: String]) -> [Int: String] {
        var out: [Int: String] = [:]
        out.reserveCapacity(d.count)
        for (k, v) in d { if let c = Int(k) { out[c] = v } }
        return out
    }

    private static let bundled: Loaded? = {
        guard let url = Bundle.main.url(forResource: "GaijiTables", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let b = try? JSONDecoder().decode(BundleJSON.self, from: data) else { return nil }
        var tables: [String: (narrow: [Int: String], wide: [Int: String])] = [:]
        for (name, t) in b.tables {
            tables[name] = (intKeys(t.h), intKeys(t.z))
        }
        return Loaded(rules: b.dicts, tables: tables,
                      generic: (intKeys(b.generic.h), intKeys(b.generic.z)))
    }()

    private static func bundledTable(forTitle title: String) -> (narrow: [Int: String], wide: [Int: String])? {
        guard let b = bundled else { return nil }
        for rule in b.rules {
            let matched = rule.match.hasPrefix("=")
                ? title == String(rule.match.dropFirst())
                : title.contains(rule.match)
            if matched, let t = b.tables[rule.table] { return t }
        }
        return b.generic
    }

    private static func curated(forTitle title: String) -> [Int: String]? {
        if title.contains("ジーニアス英和〈第３版〉") { return genius3 }
        if title.contains("新英和（第７版）") { return kenkyusha7 }
        if title.contains("新英和大辞典") && (title.contains("第６版") || title.contains("第6版")) { return kenkyusha6 }
        if title.contains("リーダーズ英和辞典") && (title.contains("第３版") || title.contains("第3版")) { return readers3 }
        if title.contains("リーダーズ＋プラス") { return readersplus }
        return nil
    }

    static func narrow(forTitle title: String) -> [Int: String]? {
        var map: [Int: String] = [:]
        if let t = bundledTable(forTitle: title), !t.narrow.isEmpty {
            map = t.narrow
        } else if let b = bundled, !b.generic.narrow.isEmpty {
            map = b.generic.narrow       // dictionary without its own table → shared academic glyphs
        }
        for (k, v) in curated(forTitle: title) ?? [:] where map[k] == nil { map[k] = v }
        return map.isEmpty ? nil : map
    }

    static func wide(forTitle title: String) -> [Int: String]? {
        guard let b = bundled else { return nil }
        if let t = bundledTable(forTitle: title), !t.wide.isEmpty { return t.wide }
        return b.generic.wide.isEmpty ? nil : b.generic.wide
    }
}
