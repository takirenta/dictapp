import Foundation

enum NoteTemplate {
    static let `default` = """
---
reading: {{読み}}
tags: [辞書]
added: {{日付}}
---

# {{見出し}}

## {{辞書}}

{{引用}}
"""

    static let obsidianPreset = """
---
reading: {{読み}}
tags: [辞書]
added: {{日付}}
---

# {{見出し}}

関連: {{リンク}}

## {{辞書}}

{{引用}}
"""

    static let logseqPreset = """
- ## {{見出し}}（{{辞書}}）
  - {{本文}}
"""

    static func expand(_ template: String, hit: Hit) -> String {
        let values: [(String, String)] = [
            ("{{見出し}}", NoteWriter.normalizedHeading(hit.heading)),
            ("{{リンク}}", "[[\(NoteWriter.normalizedHeading(hit.heading))]]"),
            ("{{読み}}", NoteWriter.reading(for: hit)),
            ("{{辞書}}", hit.dictTitle),
            ("{{本文}}", NoteWriter.plainBody(for: hit)),
            ("{{引用}}", NoteWriter.quoteBlock(for: hit)),
            ("{{日付}}", NoteWriter.dateString())
        ]
        var output = ""
        var rest = template[...]
        while !rest.isEmpty {
            var bestRange: Range<String.Index>?
            var replacement = ""
            for (token, value) in values {
                if let range = rest.range(of: token) {
                    if bestRange == nil || range.lowerBound < bestRange!.lowerBound {
                        bestRange = range
                        replacement = value
                    }
                }
            }
            guard let range = bestRange else {
                output += rest
                break
            }
            output += rest[..<range.lowerBound]
            output += replacement
            rest = rest[range.upperBound...]
        }
        return output
    }
}

enum NoteWriter {
    static func normalizedHeading(_ h: String) -> String {
        var s = cleanHeading(h)
        if let a = s.firstIndex(of: "【"), let b = s.lastIndex(of: "】"), a < b {
            s = String(s[s.index(after: a)..<b])
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Display name for a heading: prefer the kanji form.
    /// `石母田正【いしもだしょう】` (kanji first, kana reading inside brackets) must yield 石母田正,
    /// while `いしもだ‐しょう【石母田正】` also yields 石母田正.
    static func displayHeading(_ h: String) -> String {
        let s = cleanHeading(h)
        guard let a = s.firstIndex(of: "【"), let b = s.lastIndex(of: "】"), a < b else { return s }
        let inside = String(s[s.index(after: a)..<b]).trimmingCharacters(in: .whitespacesAndNewlines)
        let before = String(s[..<a]).trimmingCharacters(in: .whitespacesAndNewlines)
        if isKanaOnly(inside), hasKanji(before) { return before }
        return inside
    }

    private static func isKanaOnly(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        for ch in s.unicodeScalars {
            switch ch.value {
            case 0x3041...0x309F, 0x30A0...0x30FF, 0x30FC, 0x3000...0x3003: continue   // hiragana, katakana, ー
            default: return false
            }
        }
        return true
    }

    private static func hasKanji(_ s: String) -> Bool {
        for ch in s.unicodeScalars {
            switch ch.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x3005: return true  // CJK, 々
            default: continue
            }
        }
        return false
    }

    static func cleanHeading(_ h: String) -> String {
        var s = h.trimmingCharacters(in: .whitespacesAndNewlines)
        let junk: Set<Character> = ["◆","◇","■","□","▲","△","▼","▽","●","○","◎","◯","★","☆",
                                    "※","＊","*","→","←","↑","↓","¶","§","＃","#","・","･"]
        while let f = s.first, junk.contains(f) || f == " " || f == "　" { s.removeFirst() }
        while let l = s.last, junk.contains(l) || l == " " || l == "　" { s.removeLast() }
        return s
    }

    static func reading(for hit: Hit) -> String {
        guard let idx = hit.heading.firstIndex(of: "【") else { return "" }
        return String(hit.heading[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func plainBody(for hit: Hit) -> String {
        let joined = hit.segments.compactMap { segment -> String? in
            switch segment {
            case .text(let value), .ref(let value): return value
            case .image: return nil
            }
        }.joined()
        return DictModel.stripGaijiMarkers(joined)
    }

    static func quoteBlock(for hit: Hit) -> String {
        let body = plainBody(for: hit)
        return body
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? ">" : "> \($0)" }
            .joined(separator: "\n")
    }

    static func dateString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    static func sanitizedFileName(for heading: String) -> String {
        let base = normalizedHeading(heading)
        let forbidden: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        var out = ""
        var inWhitespace = false
        for ch in base {
            if forbidden.contains(ch) || ch.isNewline {
                out.append("_")
                inWhitespace = false
            } else if ch.isWhitespace {
                if !inWhitespace {
                    out.append("_")
                    inWhitespace = true
                }
            } else {
                out.append(ch)
                inWhitespace = false
            }
        }
        let truncated = String(out.prefix(80))
        return truncated.isEmpty ? "無題" : truncated
    }

    static func mergedSection(existing: String, hit: Hit) -> String {
        let dictTitle = hit.dictTitle
        let headingLine = "## \(dictTitle)"
        let target = headingLine.trimmingCharacters(in: .whitespaces)
        let quoteLines = quoteBlock(for: hit)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        let blockLines = [headingLine, ""] + quoteLines
        let sectionBody = blockLines.joined(separator: "\n") + "\n"

        let hadTrailingNewline = existing.hasSuffix("\n")
        var lines = existing.components(separatedBy: "\n")
        if hadTrailingNewline, lines.last == "" {
            lines.removeLast()
        }
        if let start = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == target
        }) {
            var end = start + 1
            while end < lines.count && !lines[end].hasPrefix("## ") {
                end += 1
            }
            var newLines = Array(lines[..<start])
            newLines.append(contentsOf: blockLines)
            newLines.append(contentsOf: lines[end...])
            var result = newLines.joined(separator: "\n")
            if hadTrailingNewline || end == lines.count {
                result += "\n"
            }
            return result
        }

        if existing.isEmpty {
            return sectionBody
        }
        var updated = existing
        if updated.hasSuffix("\n\n") {
            updated += sectionBody
        } else if updated.hasSuffix("\n") {
            updated += "\n" + sectionBody
        } else {
            updated += "\n\n" + sectionBody
        }
        return updated
    }

    static func save(hit: Hit, to folder: URL, template: String) -> Result<URL, Error> {
        let fileName = sanitizedFileName(for: hit.heading) + ".md"
        let url = folder.appendingPathComponent(fileName)
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: url.path) {
                let existing = try String(contentsOf: url, encoding: .utf8)
                let updated = mergedSection(existing: existing, hit: hit)
                try updated.write(to: url, atomically: true, encoding: .utf8)
            } else {
                let text = NoteTemplate.expand(template, hit: hit)
                try text.write(to: url, atomically: true, encoding: .utf8)
            }
            return .success(url)
        } catch {
            return .failure(error)
        }
    }
}

enum FavoritesExport {
    static func markdown(_ items: [Favorite]) -> String {
        items.map { fav in
            let quoted = fav.body
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? ">" : "> \($0)" }
                .joined(separator: "\n")
            return "## \(fav.heading)\n\n> **\(fav.heading)**（\(fav.dict)）\n\n\(quoted)\n\n"
        }.joined()
    }

    static func ankiCSV(_ items: [Favorite]) -> String {
        items.map { fav in
            let normalized = fav.body
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let body = normalized.replacingOccurrences(of: "\n", with: "<br>")
            let front = csvField(fav.heading)
            let back = csvField(body + " — " + fav.dict)
            return "\(front),\(back)"
        }.joined(separator: "\n")
    }

    private static func csvField(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
