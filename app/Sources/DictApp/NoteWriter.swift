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

enum NoteWriterError: Error, Equatable {
    case headingMismatch(existing: String, expected: String)
}

enum NoteWriter {
    private static let pathLocksGuard = NSLock()
    private static var pathLocks: [String: NSLock] = [:]

    private static func lock(for url: URL) -> NSLock {
        let key = url.standardizedFileURL.path
        pathLocksGuard.lock()
        defer { pathLocksGuard.unlock() }
        if let existing = pathLocks[key] {
            return existing
        }
        let lock = NSLock()
        pathLocks[key] = lock
        return lock
    }

    private static let bracketPairs: [(Character, Character)] = [
        ("【", "】"), ("［", "］"), ("[", "]"), ("（", "）"), ("(", ")"),
        ("〔", "〕"), ("《", "》"), ("〈", "〉"), ("＜", "＞"), ("<", ">"),
        ("｛", "｝"), ("{", "}")
    ]

    private static func isKanjiChar(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x3005: return true
            default: continue
            }
        }
        return false
    }

    /// Characters allowed in a leading reading prefix that gets stripped (e.g. `shazetsu謝絶`).
    /// Kana is deliberately NOT included: 「お土産」「お茶」「ご飯」 start with a kana prefix that is
    /// part of the word, and stripping it once turned お土産 into 土産（候補から消える）.
    private static func isReadingPrefixChar(_ ch: Character) -> Bool {
        if ch.isASCII {
            return ch.isLetter || ch.isNumber || ch == " " || ch == "-"
        }
        return ch == "　" || ch == " " || ch == "・" || ch == "-" || ch == "‐" || ch == "—"
    }

    private static func coreWord(_ s: String) -> String {
        var result = s.trimmingCharacters(in: .whitespacesAndNewlines)

        // Bracket step: first bracket pair whose open precedes its close.
        var chosenOpen: String.Index?
        var chosenClose: Character?
        for (open, close) in bracketPairs {
            guard let o = result.firstIndex(of: open) else { continue }
            let afterOpen = result.index(after: o)
            guard result[afterOpen...].contains(close) else { continue }
            if chosenOpen == nil || o < chosenOpen! {
                chosenOpen = o
                chosenClose = close
            }
        }
        if let o = chosenOpen, let close = chosenClose {
            let afterOpen = result.index(after: o)
            let c = result[afterOpen...].firstIndex(of: close)!
            let inside = String(result[afterOpen..<c]).trimmingCharacters(in: .whitespacesAndNewlines)
            let outside = (String(result[..<o]) + String(result[result.index(after: c)...]))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if hasKanji(inside) && !hasKanji(outside) {
                result = inside
            } else if !hasKanji(inside) && hasKanji(outside) {
                result = outside
            } else {
                // Both sides have kanji: 「民主主義［制］」→ keep the longer main word,
                // 「集積回路【IC】」→ IC: the longer side is the headword either way.
                result = inside.count >= outside.count ? inside : outside
            }
        }

        // Drop a leading reading run glued before the first kanji, e.g. `shazetsu謝絶`.
        if hasKanji(result), let k = result.firstIndex(where: { isKanjiChar($0) }) {
            if k != result.startIndex {
                let prefix = result[..<k]
                if prefix.allSatisfy({ isReadingPrefixChar($0) }) {
                    result = String(result[k...])
                }
            }
        }

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizedHeading(_ h: String) -> String {
        coreWord(cleanHeading(h))
    }

    /// Display name for a heading: prefer the kanji form.
    /// `石母田正【いしもだしょう】` (kanji first, kana reading inside brackets) must yield 石母田正,
    /// while `いしもだ‐しょう【石母田正】` also yields 石母田正.
    static func displayHeading(_ h: String) -> String {
        coreWord(cleanHeading(h))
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

    /// Normalise a cross-reference target: strip bracket wrappers and arrow/decoration
    /// markers (e.g. 大辞林 和英 subbook's 「→英和」 must resolve to 「英和」, not 「→英和」).
    static func refTerm(_ raw: String) -> String {
        let pieces = raw.components(separatedBy: CharacterSet(charactersIn: "／/・,"))
        let decorations = Set<Character>(["→", "←", "↑", "↓", "⇒", "⇐", "⇔", "➡", "⇨", "▸", "▶", "►", "▷", "◀", "◁",
                                          "・", "･", "…", "‥", "-", "‐", "—", "–", " ", "　", "\t"])
        for piece in pieces {
            var term = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if let a = term.range(of: "【"),
               let b = term.range(of: "】", range: a.upperBound..<term.endIndex) {
                term = String(term[a.upperBound..<b.lowerBound])
            }
            term = term.trimmingCharacters(in: .whitespacesAndNewlines)
            while let f = term.first, decorations.contains(f) { term.removeFirst() }
            while let l = term.last, decorations.contains(l) { term.removeLast() }
            if !term.isEmpty { return term }
        }
        return ""
    }

    /// Reading for a heading: the kana inside a bracketed group when one is kana-only
    /// (`石母田正【いしもだしょう】` → いしもだしょう). Otherwise keep the part before `【`
    /// (`集積回路【IC】` → 集積回路, `いしもだ‐しょう【石母田正】` → いしもだ‐しょう).
    static func reading(for hit: Hit) -> String {
        let heading = hit.heading
        let kanaBrackets: [(Character, Character)] = [("【", "】"), ("［", "］"), ("[", "]")]
        for (open, close) in kanaBrackets {
            var searchStart = heading.startIndex
            while let o = heading[searchStart...].firstIndex(of: open) {
                let afterOpen = heading.index(after: o)
                guard let c = heading[afterOpen...].firstIndex(of: close) else { break }
                let inside = String(heading[afterOpen..<c])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if isKanaOnly(inside) {
                    return inside
                }
                searchStart = heading.index(after: c)
            }
        }
        guard let idx = heading.firstIndex(of: "【") else { return "" }
        return String(heading[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// ponytail: dictionary titles are display strings and practically never contain
    /// newlines; collapse them to spaces so a marker comment always stays on its own line.
    /// A title containing "--" would make an invalid HTML comment, so break hyphen runs
    /// (`--` -> `- -`) too.
    private static func markerTitle(_ dictTitle: String) -> String {
        let flattened = dictTitle
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        var out = ""
        for ch in flattened {
            if ch == "-", out.last == "-" {
                out.append(" ")
            }
            out.append(ch)
        }
        return out
    }

    private static func beginMarker(for dictTitle: String) -> String {
        "<!-- quirel:begin \(markerTitle(dictTitle)) -->"
    }

    private static func endMarker(for dictTitle: String) -> String {
        "<!-- quirel:end \(markerTitle(dictTitle)) -->"
    }

    private static let markerBeginPrefix = "<!-- quirel:begin "
    private static let markerEndPrefix = "<!-- quirel:end "
    private static let markerSuffix = " -->"

    private static func isBeginMarkerLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix(markerBeginPrefix) && trimmed.hasSuffix(markerSuffix)
    }

    /// True only when the file has BOTH exact marker lines for this dictionary title.
    /// A stray handwritten line that merely starts with the prefix must not flip a legacy
    /// note into marker mode, and another dictionary's markers must not affect this one.
    private static func containsQuirelMarkerPair(_ text: String, dictTitle: String) -> Bool {
        let begin = beginMarker(for: dictTitle)
        let end = endMarker(for: dictTitle)
        var hasBegin = false
        var hasEnd = false
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == begin { hasBegin = true }
            if trimmed == end { hasEnd = true }
        }
        return hasBegin && hasEnd
    }

    /// File-level check used only when adding a brand-new dictionary section:
    /// an exact matching begin/end pair for some dictionary marks the note as marker-managed.
    private static func containsAnyQuirelMarkerPair(_ text: String) -> Bool {
        let lines = text.components(separatedBy: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        var beginTitles = Set<String>()
        for line in lines where line.hasPrefix(markerBeginPrefix) && line.hasSuffix(markerSuffix) {
            let title = String(line.dropFirst(markerBeginPrefix.count).dropLast(markerSuffix.count))
            beginTitles.insert(title)
        }
        guard !beginTitles.isEmpty else { return false }
        for line in lines where line.hasPrefix(markerEndPrefix) && line.hasSuffix(markerSuffix) {
            let title = String(line.dropFirst(markerEndPrefix.count).dropLast(markerSuffix.count))
            if beginTitles.contains(title) { return true }
        }
        return false
    }

    private static func sectionBlockLines(for hit: Hit) -> [String] {
        let dictTitle = hit.dictTitle
        let headingLine = "## \(dictTitle)"
        let quoteLines = quoteBlock(for: hit)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        return [headingLine, ""] + quoteLines
    }

    private static func sectionTarget(for hit: Hit) -> String {
        "## \(hit.dictTitle)".trimmingCharacters(in: .whitespaces)
    }

    /// Returns the start line of the dictionary section only when the template yields
    /// exactly one `## `-style section (the single-section case). Logseq templates
    /// (`- ## ...`) and multi-section templates deliberately keep legacy behavior.
    private static func singleDictionarySectionStart(in lines: [String], hit: Hit) -> Int? {
        let sectionStarts = lines.indices.filter { lines[$0].hasPrefix("## ") }
        guard sectionStarts.count == 1 else { return nil }
        let start = sectionStarts[0]
        return lines[start].trimmingCharacters(in: .whitespaces) == sectionTarget(for: hit) ? start : nil
    }

    private static func templateHasSingleDictionarySection(_ template: String, hit: Hit) -> Bool {
        let expanded = NoteTemplate.expand(template, hit: hit)
        var lines = expanded.components(separatedBy: "\n")
        if expanded.hasSuffix("\n"), lines.last == "" {
            lines.removeLast()
        }
        return singleDictionarySectionStart(in: lines, hit: hit) != nil
    }

    /// Fence the generated dictionary section of a freshly expanded new note.
    /// Only wraps the section when the expanded template has exactly one `## ` section.
    static func fencedInitialNote(_ expanded: String, hit: Hit) -> String {
        let hadTrailingNewline = expanded.hasSuffix("\n")
        var lines = expanded.components(separatedBy: "\n")
        if hadTrailingNewline, lines.last == "" {
            lines.removeLast()
        }
        guard let start = singleDictionarySectionStart(in: lines, hit: hit) else {
            return expanded
        }
        var end = start + 1
        while end < lines.count && !lines[end].hasPrefix("## ") {
            end += 1
        }
        var newLines = Array(lines[..<start])
        newLines.append(beginMarker(for: hit.dictTitle))
        newLines.append(contentsOf: lines[start..<end])
        newLines.append(endMarker(for: hit.dictTitle))
        newLines.append(contentsOf: lines[end...])
        var result = newLines.joined(separator: "\n")
        if hadTrailingNewline {
            result += "\n"
        }
        return result
    }

    private static func fencedSectionReplacement(existing: String, hit: Hit) -> String? {
        let begin = beginMarker(for: hit.dictTitle)
        let end = endMarker(for: hit.dictTitle)
        let hadTrailingNewline = existing.hasSuffix("\n")
        var lines = existing.components(separatedBy: "\n")
        if hadTrailingNewline, lines.last == "" {
            lines.removeLast()
        }
        guard let start = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == begin
        }) else { return nil }
        guard let finish = lines[(start + 1)...].firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == end
        }) else { return nil }

        var newLines = Array(lines[..<(start + 1)])
        newLines.append(contentsOf: sectionBlockLines(for: hit))
        newLines.append(contentsOf: lines[finish...])
        var result = newLines.joined(separator: "\n")
        if hadTrailingNewline || finish == lines.count - 1 {
            result += "\n"
        }
        return result
    }

    static func mergedSection(
        existing: String,
        hit: Hit,
        template: String = NoteTemplate.default
    ) -> String {
        let fencingAllowed = templateHasSingleDictionarySection(template, hit: hit)
        if fencingAllowed, let updated = fencedSectionReplacement(existing: existing, hit: hit) {
            return updated
        }

        let dictTitle = hit.dictTitle
        let target = sectionTarget(for: hit)
        let blockLines = sectionBlockLines(for: hit)

        let hadTrailingNewline = existing.hasSuffix("\n")
        var lines = existing.components(separatedBy: "\n")
        if hadTrailingNewline, lines.last == "" {
            lines.removeLast()
        }
        if let start = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == target
        }) {
            let usesMarkers = fencingAllowed
                && containsQuirelMarkerPair(existing, dictTitle: dictTitle)
            let replacementLines = usesMarkers
                ? [beginMarker(for: dictTitle)] + blockLines + [endMarker(for: dictTitle)]
                : blockLines
            var end = start + 1
            while end < lines.count
                && !lines[end].hasPrefix("## ")
                && !isBeginMarkerLine(lines[end]) {
                end += 1
            }
            var newLines = Array(lines[..<start])
            newLines.append(contentsOf: replacementLines)
            newLines.append(contentsOf: lines[end...])
            var result = newLines.joined(separator: "\n")
            if hadTrailingNewline || end == lines.count {
                result += "\n"
            }
            return result
        }

        let usesMarkers = fencingAllowed && containsAnyQuirelMarkerPair(existing)
        let replacementLines = usesMarkers
            ? [beginMarker(for: dictTitle)] + blockLines + [endMarker(for: dictTitle)]
            : blockLines
        let sectionBody = replacementLines.joined(separator: "\n") + "\n"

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

    /// Extract the note's top heading line (`# 見出し`, or the logseq preset's `- ## 見出し（辞書）`).
    private static func storedHeading(in text: String) -> String? {
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") {
                return String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            if trimmed.hasPrefix("- ## ") {
                let rest = trimmed.dropFirst("- ## ".count)
                if let paren = rest.firstIndex(where: { $0 == "（" || $0 == "(" }) {
                    return String(rest[..<paren]).trimmingCharacters(in: .whitespaces)
                }
                return String(rest).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func headingsMatch(_ a: String, _ b: String) -> Bool {
        func canonical(_ s: String) -> String {
            String(normalizedHeading(s).lowercased().filter { !$0.isWhitespace })
        }
        return canonical(a) == canonical(b)
    }

    static func save(hit: Hit, to folder: URL, template: String) -> Result<URL, Error> {
        let fileName = sanitizedFileName(for: hit.heading) + ".md"
        let url = folder.appendingPathComponent(fileName)
        let fileLock = lock(for: url)
        fileLock.lock()
        defer { fileLock.unlock() }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: url.path) {
                let existing = try String(contentsOf: url, encoding: .utf8)
                let expected = normalizedHeading(hit.heading)
                let existingHeading = storedHeading(in: existing)
                if let existingHeading, !headingsMatch(existingHeading, expected) {
                    return .failure(NoteWriterError.headingMismatch(
                        existing: existingHeading,
                        expected: expected
                    ))
                }
                let updated = mergedSection(existing: existing, hit: hit, template: template)
                try updated.write(to: url, atomically: true, encoding: .utf8)
            } else {
                let expanded = NoteTemplate.expand(template, hit: hit)
                let text = fencedInitialNote(expanded, hit: hit)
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
