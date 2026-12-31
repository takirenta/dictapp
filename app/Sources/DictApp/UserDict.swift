import Foundation

/// User-authored dictionary: plain-text files placed in `~/Dictionaries/userdict`.
///
/// File format (`*.usrdict`, UTF-8):
/// ```
/// # title: マイ辞書
/// ## 見出し
/// 本文（複数行可）
/// ## 次の見出し
/// 本文…
/// ```
/// `# title:` は任意（なければファイル名を使う）。`## ` で始まる行が見出し。
enum UserDict {
    struct Entry: Sendable {
        let heading: String
        let body: String
    }

    struct Loaded: Sendable {
        let title: String
        let entries: [Entry]
    }

    static let fileExtension = "usrdict"

    static var folderPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Dictionaries/userdict", isDirectory: true).path
    }

    static func parse(text: String, fallbackTitle: String) -> Loaded {
        var title = fallbackTitle
        var entries: [Entry] = []
        var currentHeading: String?
        var bodyLines: [String] = []

        func flush() {
            if let h = currentHeading {
                let body = bodyLines.joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                entries.append(Entry(heading: h, body: body))
            }
            currentHeading = nil
            bodyLines = []
        }

        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw).replacingOccurrences(of: "\r", with: "")
            if currentHeading == nil, line.hasPrefix("# title:") || line.hasPrefix("#title:") {
                let rest = line.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
                let t = rest.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { title = t }
                continue
            }
            if line.hasPrefix("## ") || line.hasPrefix("##　") {
                flush()
                currentHeading = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "　 "))
                continue
            }
            if currentHeading != nil {
                bodyLines.append(line)
            }
        }
        flush()
        return Loaded(title: title, entries: entries)
    }

    static func load(path: String) -> Loaded? {
        guard let data = FileManager.default.contents(atPath: path),
              let text = String(data: data, encoding: .utf8) else { return nil }
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        return parse(text: text, fallbackTitle: name)
    }

    /// Returns (path, title) of every readable `*.usrdict` file in the folder.
    static func scan(folder: String) -> [(path: String, title: String)] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder) else { return [] }
        var out: [(String, String)] = []
        for name in names.sorted() where name.lowercased().hasSuffix("." + fileExtension.lowercased()) {
            let path = (folder as NSString).appendingPathComponent(name)
            guard let loaded = load(path: path), !loaded.entries.isEmpty else { continue }
            out.append((path, loaded.title))
        }
        return out
    }

    /// Headings must stay on one line.
    nonisolated static func sanitizeHeading(_ heading: String) -> String {
        heading.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Body lines that would be parsed as a new entry ("## …") or the file title
    /// ("# title: …") get a leading space so appended text can never break the format.
    nonisolated static func sanitizeBody(_ body: String) -> String {
        body.split(separator: "\n", omittingEmptySubsequences: false).map { raw -> String in
            let line = String(raw).replacingOccurrences(of: "\r", with: "")
            if line.hasPrefix("## ") || line.hasPrefix("##　")
                || line.hasPrefix("# title:") || line.hasPrefix("#title:") {
                return " " + line
            }
            return line
        }.joined(separator: "\n")
    }

    /// Append one entry to `mine.usrdict` (creating it with a default title if needed).
    static func append(heading: String, body: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: folderPath, withIntermediateDirectories: true)
        try append(heading: heading, body: body, toFile: minePath)
    }

    /// Append one entry to an explicit user dictionary file.
    /// A missing file starts from the default header; an existing file that cannot
    /// be decoded as UTF-8 throws so the unreadable contents are never overwritten.
    static func append(heading: String, body: String, toFile file: String) throws {
        let fm = FileManager.default
        var text: String
        if fm.fileExists(atPath: file) {
            do {
                text = try String(contentsOfFile: file, encoding: .utf8)
            } catch {
                throw NSError(
                    domain: "DictApp.UserDict",
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "既存の辞書ファイルを UTF-8 として読み込めませんでした: \(file): \(error.localizedDescription)"
                    ]
                )
            }
        } else {
            text = "# title: マイ辞書\n"
        }
        if !text.hasSuffix("\n") { text += "\n" }
        text += "\n## \(sanitizeHeading(heading))\n\(sanitizeBody(body))\n"
        try text.write(toFile: file, atomically: true, encoding: .utf8)
    }

    static var minePath: String {
        (folderPath as NSString).appendingPathComponent("mine.usrdict")
    }

    nonisolated static func matches(heading: String, query: String, method: Int32) -> Bool {
        let normalized = NoteWriter.normalizedHeading(heading)
        switch method {
        case 2:
            return heading == query || normalized == query
        case 1:
            return heading.hasSuffix(query) || normalized.hasSuffix(query)
        default:
            return heading.hasPrefix(query) || normalized.hasPrefix(query)
        }
    }

    nonisolated static func search(path: String, query: String, method: Int32, limit: Int, title: String) -> [Hit] {
        let primary = searchOnce(path: path, query: query, method: method, limit: limit, title: title)
        if !primary.isEmpty { return primary }
        for v in DictModel.queryVariants(query).dropFirst() {
            let r = searchOnce(path: path, query: v, method: method, limit: limit, title: title)
            if !r.isEmpty { return r }
        }
        return primary
    }

    nonisolated private static func searchOnce(path: String, query: String, method: Int32, limit: Int, title: String) -> [Hit] {
        guard let loaded = load(path: path) else { return [] }
        var out: [Hit] = []
        for e in loaded.entries {
            if out.count >= limit { break }
            let ok: Bool
            var bodyOnly = false
            switch method {
            case 3:
                ok = e.heading.contains(query) || NoteWriter.normalizedHeading(e.heading).contains(query)
            case 4:
                ok = e.body.contains(query)
                bodyOnly = ok
            case 5:
                let inHeading = matches(heading: e.heading, query: query, method: 0)
                    || matches(heading: e.heading, query: query, method: 1)
                    || e.heading.contains(query)
                let inBody = e.body.contains(query)
                ok = inHeading || inBody
                bodyOnly = ok && !inHeading
            default:
                ok = matches(heading: e.heading, query: query, method: method)
            }
            if ok {
                out.append(Hit(heading: e.heading, segments: [.text(e.body)], dictTitle: title, fromBody: bodyOnly))
            }
        }
        return out
    }
}
