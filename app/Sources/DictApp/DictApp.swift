import SwiftUI
import AppKit
import Carbon
import ApplicationServices
import UniformTypeIdentifiers
import CEBP

enum SelectionReader {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Read the focused UI element's selected text via the Accessibility API.
    /// Returns nil when not trusted, unsupported, or there is no selection.
    /// Never prompts for Accessibility permission.
    static func frontmostSelectedText() -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        let focusedResult = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focused
        )
        guard focusedResult == .success,
              let focused,
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        var selected: CFTypeRef?
        let selectedResult = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            &selected
        )
        guard selectedResult == .success, let raw = selected as? String else { return nil }

        let line: String
        if raw.contains(where: { $0.isNewline }) {
            line = raw.split(whereSeparator: { $0.isNewline })
                .map(String.init)
                .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
        } else {
            line = raw
        }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(60))
    }
}

enum Segment: Sendable {
    case text(String)
    case ref(String)
    case image(Data)
}

struct Hit: Identifiable, Sendable {
    let id = UUID()
    let heading: String
    let segments: [Segment]
    let dictTitle: String
}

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

    static let obsidianPreset = `default`

    static let logseqPreset = """
- ## {{見出し}}（{{辞書}}）
  - {{本文}}
"""

    static func expand(_ template: String, hit: Hit) -> String {
        let values: [(String, String)] = [
            ("{{見出し}}", NoteWriter.normalizedHeading(hit.heading)),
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

struct Candidate: Identifiable {
    let heading: String
    let hits: [Hit]

    var id: String { heading }
}

struct DictInfo: Identifiable, Hashable, Sendable {
    let id = UUID()
    let path: String
    let title: String

    var isMDict: Bool { path.hasSuffix(".mdx") }
}

struct AllSearchResult: Sendable {
    let hits: [Hit]
    let booksWithHits: Int
}

enum FullTextBuildResult: Sendable {
    case success(Int)
    case failure(String)
}

struct HistoryItem: Codable, Identifiable, Equatable {
    var id: String { query }
    let query: String
    var date: Date?
    var count: Int?
}

@MainActor
final class SearchHistoryStore: ObservableObject {
    static let shared = SearchHistoryStore()

    @Published private(set) var items: [HistoryItem] = []

    private let storageKey = "searchHistory"
    private let maxCount = 50

    init() {
        load()
    }

    func record(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if items.first?.query == q { return }
        items.removeAll { $0.query == q }
        items.insert(HistoryItem(query: q, date: Date(), count: nil), at: 0)
        if items.count > maxCount {
            items.removeLast(items.count - maxCount)
        }
        save()
    }

    func setCount(_ n: Int, for query: String) {
        guard let index = items.firstIndex(where: { $0.query == query }) else { return }
        guard items[index].count != n else { return }
        items[index].count = n
        save()
    }

    func remove(_ query: String) {
        guard items.contains(where: { $0.query == query }) else { return }
        items.removeAll { $0.query == query }
        save()
    }

    func clear() {
        guard !items.isEmpty else { return }
        items = []
        save()
    }

    private func load() {
        guard let json = UserDefaults.standard.string(forKey: storageKey),
              let data = json.data(using: .utf8) else {
            items = []
            return
        }
        if let decoded = try? JSONDecoder().decode([HistoryItem].self, from: data) {
            items = Array(decoded.filter { !$0.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.prefix(maxCount))
            return
        }
        if let legacy = try? JSONDecoder().decode([String].self, from: data) {
            let converted = legacy
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .prefix(maxCount)
                .map { HistoryItem(query: $0, date: nil, count: nil) }
            items = Array(converted)
            save()
        } else {
            items = []
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items),
           let json = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(json, forKey: storageKey)
        }
    }
}

struct Favorite: Codable, Identifiable, Equatable {
    var id: String { dict + "|" + heading }
    let heading: String
    let dict: String
    let body: String
    let added: Date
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

@MainActor
final class FavoritesStore: ObservableObject {
    static let shared = FavoritesStore()

    @Published private(set) var items: [Favorite] = []

    private let storageKey = "favorites"

    init() {
        load()
    }

    func contains(dict: String, heading: String) -> Bool {
        items.contains { $0.dict == dict && $0.heading == heading }
    }

    func toggle(_ fav: Favorite) {
        if items.contains(where: { $0.id == fav.id }) {
            items.removeAll { $0.id == fav.id }
        } else {
            items.insert(fav, at: 0)
        }
        save()
    }

    func remove(id: String) {
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        save()
    }

    func clear() {
        guard !items.isEmpty else { return }
        items = []
        save()
    }

    private func load() {
        guard let json = UserDefaults.standard.string(forKey: storageKey),
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([Favorite].self, from: data) else {
            items = []
            return
        }
        items = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items),
           let json = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(json, forKey: storageKey)
        }
    }
}

@MainActor
final class DictModel: ObservableObject {
    @Published var query = "民主主義" {
        didSet { scheduleSearch() }
    }
    @Published var method = 0 {
        didSet { scheduleSearch() }
    }
    @Published var searchAll = true {
        didSet { scheduleSearch() }
    }
    @Published var fullText = false {
        didSet { scheduleSearch() }
    }
    @Published var dicts: [DictInfo] = []
    @Published var selected: String? = nil {
        didSet {
            subbookIndex = 0
            reloadSubbooks()
        }
    }
    @Published var subbookIndex = 0
    @Published var subbookTitles: [String] = []
    @Published var hits: [Hit] = []
    @Published var status = ""
    @Published var isIndexing = false
    @Published var folder = NSHomeDirectory() + "/Dictionaries/epwing"

    private var initialized = false
    private var searchTask: Task<Void, Never>?

    /// libeb is not safe for concurrent use across books; serialize every libeb call.
    nonisolated static let ebLock = NSLock()
    private var searchGeneration = 0

    func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.search()
        }
    }

    func scan() {
        if !initialized {
            _ = dict_init()
            initialized = true
        }
        var buf = [CChar](repeating: 0, count: 1 << 20)
        let n = buf.withUnsafeMutableBufferPointer { p in
            scan_books_c(folder, p.baseAddress, Int32(p.count))
        }
        var out: [DictInfo] = []
        if n >= 0 {
            let text = String(cString: buf)
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    out.append(DictInfo(path: parts[0], title: parts[1]))
                }
            }
        }
        let mdictRoot = NSHomeDirectory() + "/Dictionaries/mdict_extracted"
        if FileManager.default.fileExists(atPath: mdictRoot) {
            var mdictBuf = [CChar](repeating: 0, count: 1 << 20)
            let mn = mdictBuf.withUnsafeMutableBufferPointer { p in
                mdict_scan_c(mdictRoot, p.baseAddress, Int32(p.count))
            }
            if mn >= 0 {
                let text = String(cString: mdictBuf)
                for line in text.split(separator: "\n") {
                    let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
                    if parts.count == 2 {
                        out.append(DictInfo(path: parts[0], title: parts[1] + "（MDict）"))
                    }
                }
            }
        }
        out.sort { $0.title < $1.title }
        dicts = out
        if selected == nil || !out.contains(where: { $0.path == selected }) {
            let prefs = ["広辞苑", "大辞林", "大辞泉", "明鏡"]
            let pick = prefs.compactMap { key in out.first { $0.title.contains(key) } }.first
            selected = (pick ?? out.first)?.path
        }
        status = "\(out.count) 冊を読み込み"
    }

    func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: folder)
        if panel.runModal() == .OK, let url = panel.url {
            folder = url.path
            scan()
        }
    }

    func reloadSubbooks() {
        guard let path = selected else {
            subbookTitles = []
            return
        }
        if path.hasSuffix(".mdx") {
            subbookTitles = []
            subbookIndex = 0
            return
        }
        Self.ebLock.lock()
        defer { Self.ebLock.unlock() }
        guard let h = book_open(path) else {
            subbookTitles = []
            return
        }
        defer { book_close(h) }
        let count = Int(book_subbook_count(h))
        var titles: [String] = []
        if count > 0 {
            for i in 0..<count {
                var buf = [CChar](repeating: 0, count: 512)
                let rc = buf.withUnsafeMutableBufferPointer { p in
                    book_subbook_title(h, Int32(i), p.baseAddress, Int32(p.count))
                }
                if rc == 0 {
                    titles.append(String(cString: buf))
                }
            }
        }
        subbookTitles = titles
    }

    func searchNow() {
        searchTask?.cancel()
        search()
    }

    func setQueryAndSearch(_ q: String) {
        searchTask?.cancel()
        query = q
        searchTask?.cancel()
        search()
    }

    func search() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchGeneration &+= 1
        let gen = searchGeneration
        guard !q.isEmpty else { hits = []; status = ""; return }
        SearchHistoryStore.shared.record(q)
        let t0 = Date()
        if fullText {
            guard let path = selected else { hits = []; status = ""; SearchHistoryStore.shared.setCount(0, for: q); return }
            if path.hasSuffix(".mdx") {
                hits = []
                status = "全文検索は EPWING 辞書のみ対応です"
                SearchHistoryStore.shared.setCount(0, for: q)
                return
            }
            let title = dicts.first(where: { $0.path == path })?.title ?? ""
            let dbURL = Self.fullTextIndexURL(for: path)
            if !FileManager.default.fileExists(atPath: dbURL.path) {
                hits = []
                status = "全文索引は未作成（ツールバーから作成）"
                SearchHistoryStore.shared.setCount(0, for: q)
                return
            }
            let dbPath = dbURL.path
            let work = Task.detached(priority: .userInitiated) {
                Self.searchFullText(dbPath: dbPath, query: q, limit: 100, title: title)
            }
            Task { @MainActor [weak self] in
                let result = await work.value
                guard let self, self.searchGeneration == gen else { return }
                self.hits = result
                SearchHistoryStore.shared.setCount(result.count, for: q)
                let suffix = self.subbookIndex != 0 ? "全文・先頭サブブック" : "全文"
                self.status = "\(result.count) 件 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒 / \(title)（\(suffix)）"
            }
            return
        }
        if searchAll {
            let list = dicts
            guard !list.isEmpty else { hits = []; status = ""; SearchHistoryStore.shared.setCount(0, for: q); return }
            let meth = Int32(method)
            let work = Task.detached(priority: .userInitiated) {
                Self.searchAllBooks(dicts: list, query: q, method: meth)
            }
            Task { @MainActor [weak self] in
                let result = await work.value
                guard let self, self.searchGeneration == gen else { return }
                self.hits = result.hits
                SearchHistoryStore.shared.setCount(result.hits.count, for: q)
                self.status = "\(result.hits.count) 件 / \(result.booksWithHits) 冊 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒"
            }
            return
        }
        guard let path = selected else { hits = []; status = ""; SearchHistoryStore.shared.setCount(0, for: q); return }
        let title = dicts.first(where: { $0.path == path })?.title ?? ""
        if path.hasSuffix(".mdx") {
            if fullText {
                hits = []
                status = "全文検索は EPWING 辞書のみ対応です"
                SearchHistoryStore.shared.setCount(0, for: q)
                return
            }
            let meth = Int32(method)
            let work = Task.detached(priority: .userInitiated) {
                Self.searchMDictFile(path: path, query: q, method: meth, limit: 30, title: title)
            }
            Task { @MainActor [weak self] in
                let result = await work.value
                guard let self, self.searchGeneration == gen else { return }
                self.hits = result
                SearchHistoryStore.shared.setCount(result.count, for: q)
                self.status = "\(result.count) 件 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒 / \(title)"
            }
            return
        }
        Self.ebLock.lock()
        defer { Self.ebLock.unlock() }
        guard let h = book_open(path) else { hits = []; status = "開けません: \(path)"; SearchHistoryStore.shared.setCount(0, for: q); return }
        defer { book_close(h) }
        guard book_select(h, Int32(subbookIndex)) == 0 else { hits = []; SearchHistoryStore.shared.setCount(0, for: q); return }
        let n = book_search(h, Int32(method), q, 30)
        var out: [Hit] = []
        if n > 0 {
            for i in 0..<Int(n) {
                var hb = [CChar](repeating: 0, count: 2048)
                hb.withUnsafeMutableBufferPointer { p in
                    _ = book_hit_heading(h, Int32(i), p.baseAddress, Int32(p.count))
                }
                var tb = [CChar](repeating: 0, count: 65536)
                tb.withUnsafeMutableBufferPointer { p in
                    _ = book_hit_text(h, Int32(i), p.baseAddress, Int32(p.count))
                }
                let heading = Self.stripGaijiMarkers(String(cString: hb))
                let body = Self.stripLeadingHeading(String(cString: tb), heading: heading)
                out.append(Hit(heading: heading,
                               segments: Self.segments(from: body, book: h),
                               dictTitle: title))
            }
        }
        hits = out
        SearchHistoryStore.shared.setCount(out.count, for: q)
        let subbookSuffix: String
        if subbookIndex != 0, subbookTitles.indices.contains(subbookIndex) {
            subbookSuffix = "（\(subbookTitles[subbookIndex])）"
        } else {
            subbookSuffix = ""
        }
        status = "\(out.count) 件 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒 / \(title)\(subbookSuffix)"
    }

    /// Build the selected dictionary's full-text index off the main thread.
    func buildFullTextIndex() {
        guard !isIndexing, let path = selected else { return }
        if path.hasSuffix(".mdx") {
            status = "全文索引は EPWING 辞書のみ"
            return
        }
        let dbURL = Self.fullTextIndexURL(for: path)
        do {
            try FileManager.default.createDirectory(
                at: dbURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            status = "索引の作成に失敗: \(error.localizedDescription)"
            return
        }
        isIndexing = true
        status = "索引を作成中…"
        let dbPath = dbURL.path
        let bookPath = path
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Self.buildFullTextIndexSync(bookPath: bookPath, dbPath: dbPath)
            }.value
            guard let self else { return }
            self.isIndexing = false
            switch result {
            case .success(let count):
                self.status = "索引を作成しました: \(count) 項目"
                self.fullText = true
                self.searchNow()
            case .failure(let message):
                self.status = "索引の作成に失敗: \(message)"
            }
        }
    }

    /// FNV-1a (64-bit) over the UTF-8 bytes of the book path.
    nonisolated static func fnv1a64(_ s: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in s.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }

    /// ~/Library/Application Support/DictApp/ft/<16-hex FNV-1a hash>.sqlite
    nonisolated static func fullTextIndexURL(for bookPath: String) -> URL {
        let fm = FileManager.default
        let base: URL
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            base = appSupport
        } else {
            base = URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        }
        let dir = base
            .appendingPathComponent("DictApp", isDirectory: true)
            .appendingPathComponent("ft", isDirectory: true)
        let name = String(format: "%016llx", fnv1a64(bookPath)) + ".sqlite"
        return dir.appendingPathComponent(name)
    }

    nonisolated static func buildFullTextIndexSync(bookPath: String, dbPath: String) -> FullTextBuildResult {
        ebLock.lock()
        defer { ebLock.unlock() }
        var errBuf = [CChar](repeating: 0, count: 4096)
        let n = errBuf.withUnsafeMutableBufferPointer { p in
            ft_build_c(bookPath, dbPath, p.baseAddress, Int32(p.count))
        }
        if n < 0 {
            let msg = String(cString: errBuf)
            return .failure(msg.isEmpty ? "unknown error" : msg)
        }
        return .success(Int(n))
    }

    /// Strip [[G:<wide>:<code>]] gaiji markers and [[R:...]] wrappers from body text.
    nonisolated static func stripGaijiMarkers(_ text: String) -> String {
        plainFromMarkers(text)
    }

    /// Index of the `]]` that closes a marker opened just before `from`, honoring nested `[[...]]`.
    nonisolated static func markerClose(_ s: Substring, from: Substring.Index) -> Substring.Index? {
        var idx = from
        var depth = 1
        while idx < s.endIndex {
            if s[idx...].hasPrefix("[[") { depth += 1; idx = s.index(idx, offsetBy: 2); continue }
            if s[idx...].hasPrefix("]]") {
                depth -= 1
                if depth == 0 { return idx }
                idx = s.index(idx, offsetBy: 2); continue
            }
            idx = s.index(after: idx)
        }
        return nil
    }

    /// Drop `[[G:...]]` markers and unwrap `[[R:...]]` (recursively), keeping only text.
    nonisolated static func plainFromMarkers(_ text: String) -> String {
        var out = ""
        var rest = text[...]
        while true {
            let g = rest.range(of: "[[G:")
            let r = rest.range(of: "[[R:")
            let next: (Range<String.Index>, Bool)?
            switch (g, r) {
            case (let g?, let r?): next = g.lowerBound <= r.lowerBound ? (g, true) : (r, false)
            case (let g?, nil): next = (g, true)
            case (nil, let r?): next = (r, false)
            case (nil, nil): next = nil
            }
            guard let (start, isGaiji) = next,
                  let closeStart = markerClose(rest, from: start.upperBound) else {
                out += rest
                break
            }
            out += rest[rest.startIndex..<start.lowerBound]
            if !isGaiji {
                out += plainFromMarkers(String(rest[start.upperBound..<closeStart]))
            }
            rest = rest[rest.index(closeStart, offsetBy: 2)...]
        }
        return out
    }

    nonisolated static func searchFullText(dbPath: String, query: String, limit: Int32, title: String) -> [Hit] {
        var buf = [CChar](repeating: 0, count: 4 << 20)
        let n = buf.withUnsafeMutableBufferPointer { p in
            ft_search_c(dbPath, query, limit, p.baseAddress, Int32(p.count))
        }
        guard n > 0 else { return [] }
        let text = String(cString: buf)
        var out: [Hit] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { continue }
            let heading = stripGaijiMarkers(parts[0])
            let body = stripLeadingHeading(stripGaijiMarkers(parts[1]), heading: heading)
            out.append(Hit(
                heading: heading,
                segments: [.text(body)],
                dictTitle: title
            ))
        }
        return out
    }

    nonisolated static func searchMDictFile(path: String, query: String, method: Int32, limit: Int32, title: String) -> [Hit] {
        var buf = [CChar](repeating: 0, count: 4 << 20)
        let n = buf.withUnsafeMutableBufferPointer { p in
            mdict_search_c(path, query, method, limit, p.baseAddress, Int32(p.count))
        }
        guard n > 0 else { return [] }
        let text = String(cString: buf)
        var out: [Hit] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { continue }
            out.append(Hit(heading: parts[0], segments: [.text(parts[1])], dictTitle: title))
        }
        return out
    }

    nonisolated static func searchAllBooks(dicts: [DictInfo], query q: String, method: Int32) -> AllSearchResult {
        let maxTotal = 300
        let perBook = 30
        var out: [Hit] = []
        var booksWithHits = 0
        for d in dicts {
            if out.count >= maxTotal { break }
            if d.path.hasSuffix(".mdx") {
                let limit = min(perBook, maxTotal - out.count)
                let hits = Self.searchMDictFile(path: d.path, query: q, method: method, limit: Int32(limit), title: d.title)
                if !hits.isEmpty {
                    out.append(contentsOf: hits.prefix(maxTotal - out.count))
                    booksWithHits += 1
                }
                continue
            }
            var added = 0
            do {
                ebLock.lock()
                defer { ebLock.unlock() }
                guard let h = book_open(d.path) else { continue }
                defer { book_close(h) }
                guard book_select(h, 0) == 0 else { continue }
                let limit = min(perBook, maxTotal - out.count)
                let n = book_search(h, method, q, Int32(limit))
                guard n > 0 else { continue }
                for i in 0..<Int(n) {
                    if out.count >= maxTotal { break }
                    var hb = [CChar](repeating: 0, count: 2048)
                    hb.withUnsafeMutableBufferPointer { p in
                        _ = book_hit_heading(h, Int32(i), p.baseAddress, Int32(p.count))
                    }
                    var tb = [CChar](repeating: 0, count: 65536)
                    tb.withUnsafeMutableBufferPointer { p in
                        _ = book_hit_text(h, Int32(i), p.baseAddress, Int32(p.count))
                    }
                    let heading = Self.stripGaijiMarkers(String(cString: hb))
                    let body = Self.stripLeadingHeading(String(cString: tb), heading: heading)
                    out.append(Hit(heading: heading,
                                   segments: Self.segments(from: body, book: h),
                                   dictTitle: d.title))
                    added += 1
                }
            }
            if added > 0 { booksWithHits += 1 }
        }
        return AllSearchResult(hits: out, booksWithHits: booksWithHits)
    }

    /// Levenshtein edit distance between two strings (Character-based).
    nonisolated static func levenshtein(_ a: String, _ b: String) -> Int {
        let aa = Array(a)
        let bb = Array(b)
        if aa.isEmpty { return bb.count }
        if bb.isEmpty { return aa.count }
        var prev = Array(0...bb.count)
        var cur = [Int](repeating: 0, count: bb.count + 1)
        for i in 1...aa.count {
            cur[0] = i
            for j in 1...bb.count {
                let cost = aa[i - 1] == bb[j - 1] ? 0 : 1
                let a = prev[j] + 1
                let b = cur[j - 1] + 1
                let c = prev[j - 1] + cost
                cur[j] = min(min(a, b), c)
            }
            swap(&prev, &cur)
        }
        return prev[bb.count]
    }

    /// Prefix-search suggestions for a no-hit query (2-char prefix, falling back to 1 char).
    nonisolated static func suggestions(dicts: [DictInfo], query: String, limit: Int = 5) -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2, !dicts.isEmpty else { return [] }
        let prefixes = [String(q.prefix(2)), String(q.prefix(1))]
        var seen = Set<String>()
        var out: [String] = []
        for prefix in prefixes {
            if Task.isCancelled { break }
            let result = searchAllBooks(dicts: dicts, query: prefix, method: 0)
            for hit in result.hits.prefix(200) {
                let h = hit.heading
                if h == q || seen.contains(h) { continue }
                seen.insert(h)
                let distance = levenshtein(h, q)
                if distance >= 1 && distance <= 2 {
                    out.append(h)
                    if out.count >= limit { return out }
                }
            }
            if !out.isEmpty { break }
        }
        return out
    }

    /// Remove a leading duplicate of the heading line from the entry body.
    nonisolated static func stripLeadingHeading(_ body: String, heading: String) -> String {
        let h = heading.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else { return body }
        var s = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let nl = s.firstIndex(where: { $0 == "\n" }) {
            let first = String(s[s.startIndex..<nl]).trimmingCharacters(in: .whitespaces)
            if first == h || first.hasPrefix(h) || (h.hasPrefix(first) && first.count > 3) {
                s = String(s[s.index(after: nl)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else if s == h {
            s = ""
        }
        return s
    }

    /// Split libeb text into plain text, references, and gaiji images.
    /// Markers: [[G:<wide>:<code>]] and [[R:...]].
    nonisolated static func segments(from text: String, book: UnsafeMutableRawPointer) -> [Segment] {
        var out: [Segment] = []
        var rest = text[...]
        while true {
            let g = rest.range(of: "[[G:")
            let r = rest.range(of: "[[R:")
            let next: (Range<String.Index>, Bool)?
            switch (g, r) {
            case (let g?, let r?): next = g.lowerBound <= r.lowerBound ? (g, true) : (r, false)
            case (let g?, nil): next = (g, true)
            case (nil, let r?): next = (r, false)
            case (nil, nil): next = nil
            }
            guard let (start, isGaiji) = next,
                  let endStart = markerClose(rest, from: start.upperBound) else {
                if rest.startIndex < rest.endIndex {
                    out.append(.text(String(rest)))
                }
                break
            }
            if start.lowerBound > rest.startIndex {
                out.append(.text(String(rest[rest.startIndex..<start.lowerBound])))
            }
            let payload = rest[start.upperBound..<endStart]
            if isGaiji {
                let parts = payload.split(separator: ":")
                if parts.count == 2, let wide = Int32(parts[0]), let code = Int32(parts[1]) {
                    var buf = [CChar](repeating: 0, count: 32768)
                    let n = buf.withUnsafeMutableBufferPointer { p in
                        gaiji_png(book, wide, code, p.baseAddress, Int32(p.count))
                    }
                    if n > 0 {
                        out.append(.image(Data(bytes: buf, count: Int(n))))
                    }
                }
            } else {
                out.append(.ref(plainFromMarkers(String(payload))))
            }
            rest = rest[rest.index(endStart, offsetBy: 2)...]
        }
        return out
    }
}

@main
struct DictApp: App {
    init() {
        HotKey.install()
    }

    var body: some Scene {
        WindowGroup("DictApp") {
            ContentView()
        }
        .defaultSize(width: 1040, height: 640)
        .commands {
            ReadingModeCommands()
        }

        Settings {
            SettingsView()
        }

        MenuBarExtra("DictApp", systemImage: "character.book.closed") {
            Button("検索パレットを開く　⌃⌥K") {
                PaletteController.shared.show()
            }
            Button("DictApp を開く") {
                NSApp.activate(ignoringOtherApps: true)
            }
            if SelectionReader.isTrusted {
                Text("選択テキストで引く: 有効")
            } else {
                Button("アクセシビリティ許可を開く（選択テキストで引く）") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            Divider()
            Button("終了") {
                NSApp.terminate(nil)
            }
        }
    }
}

struct ReadingModeCommands: Commands {
    @AppStorage("readingMode") private var readingMode = false

    var body: some Commands {
        CommandMenu("表示") {
            Button("読書モード") {
                readingMode.toggle()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
        }
    }
}

private func chooseFolder(startingAt path: String) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    if !path.isEmpty {
        panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
    }
    return panel.runModal() == .OK ? panel.url : nil
}

struct SettingsView: View {
    @AppStorage("fontSize") private var fontSize: Double = 13
    @AppStorage("lineHeight") private var lineHeight: Double = 1.65
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("paper") private var paper = "default"
    @AppStorage("readingMode") private var readingMode = false
    @AppStorage("citationFormat") private var citationFormat = "markdown"
    @AppStorage("notesFolder") private var notesFolder = ""
    @AppStorage("noteTemplate") private var noteTemplate = ""
    @State private var presetChoice = "default"
    @StateObject private var history = SearchHistoryStore.shared

    var body: some View {
        Form {
            Section("表示") {
                HStack(spacing: 12) {
                    Text("文字サイズ")
                    Slider(value: $fontSize, in: 12...24, step: 1)
                    Text("\(Int(fontSize)) pt")
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
                HStack(spacing: 12) {
                    Text("行間")
                    Slider(value: $lineHeight, in: 1.4...2.0, step: 0.05)
                    Text(String(format: "%.2f", lineHeight))
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
                Picker("外観", selection: $appearance) {
                    Text("システム").tag("system")
                    Text("ライト").tag("light")
                    Text("ダーク").tag("dark")
                }
                Picker("本文の配色", selection: $paper) {
                    Text("標準").tag("default")
                    Text("セピア").tag("sepia")
                    Text("ダーク").tag("dark")
                }
                Toggle("読書モード", isOn: $readingMode)
            }
            Section("コピー") {
                Picker("引用の形式", selection: $citationFormat) {
                    Text("Markdown（見出し＋出典）").tag("markdown")
                    Text("プレーン（本文＋――辞書名）").tag("plain")
                }
            }
            Section("ノート") {
                HStack(spacing: 12) {
                    Text("保存先")
                    Text(notesFolder.isEmpty ? "未設定" : notesFolder)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(notesFolder.isEmpty ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("選択…") {
                        if let url = chooseFolder(startingAt: notesFolder) {
                            notesFolder = url.path
                        }
                    }
                    Button("解除") {
                        notesFolder = ""
                    }
                }
                Picker("テンプレートのプリセット", selection: $presetChoice) {
                    Text("標準（このアプリ）").tag("default")
                    Text("Obsidian").tag("obsidian")
                    Text("Logseq").tag("logseq")
                }
                .onChange(of: presetChoice) { choice in
                    switch choice {
                    case "obsidian":
                        noteTemplate = NoteTemplate.obsidianPreset
                    case "logseq":
                        noteTemplate = NoteTemplate.logseqPreset
                    default:
                        noteTemplate = ""
                    }
                }
                TextEditor(text: $noteTemplate)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(height: 200)
                if noteTemplate.isEmpty {
                    Text(NoteTemplate.default)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("初期値に戻す") {
                        noteTemplate = ""
                    }
                    Spacer()
                }
                Text("プレースホルダ: {{見出し}} {{読み}} {{辞書}} {{本文}} {{引用}} {{日付}}")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("検索履歴") {
                if history.items.isEmpty {
                    Text("履歴はありません")
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(history.items) { item in
                                Text(item.query)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(minHeight: 80, maxHeight: 180)
                }
                Button("消去") {
                    history.clear()
                }
                .disabled(history.items.isEmpty)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440, height: 640)
    }
}

private func renderedText(_ segments: [Segment]) -> Text {
    var t = Text("")
    for s in segments {
        switch s {
        case .text(let str), .ref(let str):
            t = t + Text(str)
        case .image(let data):
            if let img = NSImage(data: data) {
                img.size = NSSize(width: 14, height: 14)
                t = t + Text(Image(nsImage: img))
            }
        }
    }
    return t
}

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

// MARK: - Reader First components

private struct PillButton: View {
    let title: String
    let primary: Bool
    let palette: DSPalette
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: DS.caption, weight: .medium))
                .foregroundStyle(primary ? Color.white : palette.text)
                .padding(.horizontal, DS.sp16)
                .frame(height: DS.controlH)
                .background(
                    Capsule().fill(primary ? palette.accent : (hovering ? palette.rowHover : palette.surface))
                )
                .overlay(
                    Capsule().stroke(primary ? Color.clear : palette.hairline, lineWidth: 1)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 && isEnabled }
        .opacity(isEnabled ? (primary && hovering ? 0.9 : 1) : 0.4)
    }
}

private struct ToolbarButton: View {
    let title: String
    let systemImage: String?
    let palette: DSPalette
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.sp4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: DS.caption, weight: .medium))
                }
                Text(title)
                    .font(.system(size: DS.caption, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(palette.text)
            .padding(.horizontal, DS.sp12)
            .frame(height: DS.controlH)
            .background(
                RoundedRectangle(cornerRadius: DS.rSmall, style: .continuous)
                    .fill(hovering ? palette.rowHover : palette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.rSmall, style: .continuous)
                    .stroke(palette.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.rSmall, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 && isEnabled }
        .opacity(isEnabled ? 1 : 0.4)
    }
}

private struct CandidateRowView: View {
    let candidate: Candidate
    let selected: Bool
    let palette: DSPalette
    let query: String
    let action: () -> Void
    @State private var hovering = false

    private var snippet: String {
        guard let hit = candidate.hits.first else { return "" }
        var raw = hit.segments.compactMap { segment -> String? in
            switch segment {
            case .text(let value), .ref(let value): return value
            case .image: return nil
            }
        }.joined()
        raw = DictModel.stripGaijiMarkers(raw)
        raw = raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.count > 80 {
            return String(raw.prefix(80)) + "…"
        }
        return raw
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: DS.sp4) {
                HStack(alignment: .firstTextBaseline, spacing: DS.sp8) {
                    Text(highlighted(candidate.heading, query: query, base: palette.text, highlight: palette.accent))
                        .font(.system(size: DS.body, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if candidate.hits.count > 1 {
                        Text("\(candidate.hits.count)冊")
                            .font(.system(size: DS.caption, weight: .medium))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(palette.accentSoft))
                    }
                }
                Text(highlighted(snippet, query: query, base: palette.text3, highlight: palette.accent))
                    .font(.system(size: DS.caption))
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
            }
            .padding(.vertical, DS.sp12)
            .padding(.horizontal, DS.sp16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: DS.hitMinH, alignment: .topLeading)
            .background(selected ? palette.accentSoft : (hovering ? palette.rowHover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }
}

private enum RowDateFormat {
    static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM/dd"
        return f
    }()

    static let dayTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()
}

private struct FavoriteRowView: View {
    let favorite: Favorite
    let palette: DSPalette
    let action: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: DS.sp8) {
                Text("★")
                    .font(.system(size: DS.body))
                    .foregroundStyle(Color(hex: 0xFFB800))
                VStack(alignment: .leading, spacing: 2) {
                    Text(favorite.heading)
                        .font(.system(size: DS.body, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    Text("\(favorite.dict) ・ \(RowDateFormat.day.string(from: favorite.added))")
                        .font(.system(size: DS.caption))
                        .foregroundStyle(palette.text2)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, DS.sp12)
            .padding(.horizontal, DS.sp16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? palette.rowHover : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("削除", action: onDelete)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }
}

private struct HistoryRowView: View {
    let item: HistoryItem
    let palette: DSPalette
    let action: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    private var subline: String? {
        var parts: [String] = []
        if let count = item.count {
            parts.append("\(count)件")
        }
        if let date = item.date {
            parts.append(RowDateFormat.dayTime.string(from: date))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ・ ")
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.query)
                    .font(.system(size: DS.body))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                if let subline {
                    Text(subline)
                        .font(.system(size: DS.caption))
                        .foregroundStyle(palette.text2)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, DS.sp12)
            .padding(.horizontal, DS.sp16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? palette.rowHover : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("削除", action: onDelete)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }
}

private struct DictChipView: View {
    let title: String
    let selected: Bool
    let palette: DSPalette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: DS.caption, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? palette.accent : palette.text2)
                .lineLimit(1)
                .padding(.horizontal, DS.sp12)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 999, style: .continuous)
                        .fill(selected ? palette.accentSoft : (hovering ? palette.rowHover : palette.surface))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 999, style: .continuous)
                        .stroke(selected ? palette.accent.opacity(0.6) : palette.hairline, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 999, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct RefChipView: View {
    let title: String
    let palette: DSPalette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: DS.caption, weight: .medium))
                .foregroundStyle(palette.accent)
                .lineLimit(1)
                .padding(.horizontal, DS.sp8)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 999, style: .continuous)
                        .fill(palette.accentSoft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 999, style: .continuous)
                        .stroke(palette.hairline, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 999, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct DictPickerRow: View {
    let title: String
    let selected: Bool
    let palette: DSPalette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.sp8) {
                Text(title)
                    .font(.system(size: DS.body, weight: selected ? .semibold : .regular))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: DS.caption, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
            }
            .padding(.horizontal, DS.sp16)
            .frame(maxWidth: .infinity, minHeight: DS.hitMinH, alignment: .leading)
            .background(selected ? palette.accentSoft : (hovering ? palette.rowHover : Color.clear))
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.hairline).frame(height: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct DictPickerFooter: View {
    let palette: DSPalette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.sp8) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: DS.body))
                Text("フォルダを追加")
                    .font(.system(size: DS.body))
                Spacer(minLength: 0)
            }
            .foregroundStyle(palette.text)
            .padding(.horizontal, DS.sp16)
            .frame(height: DS.hitMinH)
            .background(hovering ? palette.rowHover : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct DictionaryPickerView: View {
    @ObservedObject var model: DictModel
    @Binding var filter: String
    let palette: DSPalette
    let onSelect: (DictInfo) -> Void
    let onAddFolder: () -> Void

    private var filteredDicts: [DictInfo] {
        let q = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return model.dicts }
        return model.dicts.filter {
            $0.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) != nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.sp8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: DS.caption, weight: .medium))
                    .foregroundStyle(palette.text3)
                TextField("辞書を絞り込み", text: $filter)
                    .textFieldStyle(.plain)
                    .font(.system(size: DS.body))
                    .foregroundStyle(palette.text)
            }
            .padding(.horizontal, DS.sp12)
            .frame(height: DS.controlH)
            .background(Capsule().fill(palette.bg))
            .overlay(Capsule().stroke(palette.hairline, lineWidth: 1))
            .padding(DS.sp12)

            Rectangle().fill(palette.hairline).frame(height: 1)

            List {
                ForEach(filteredDicts, id: \.path) { d in
                    DictPickerRow(
                        title: d.title,
                        selected: model.selected == d.path,
                        palette: palette
                    ) {
                        onSelect(d)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(palette.surface)

            Rectangle().fill(palette.hairline).frame(height: 1)

            DictPickerFooter(palette: palette, action: onAddFolder)
        }
        .frame(width: 300, height: 360)
        .background(palette.surface)
    }
}

// MARK: - Content view

private struct KeyMonitorView: NSViewRepresentable {
    let onKeyDown: (NSEvent) -> Bool

    func makeNSView(context: Context) -> KeyMonitorNSView {
        let view = KeyMonitorNSView()
        view.onKeyDown = onKeyDown
        return view
    }

    func updateNSView(_ nsView: KeyMonitorNSView, context: Context) {
        nsView.onKeyDown = onKeyDown
    }
}

private final class KeyMonitorNSView: NSView {
    var onKeyDown: ((NSEvent) -> Bool)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitor()
        } else {
            removeMonitor()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { removeMonitor() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let onKeyDown = self.onKeyDown else { return event }
            return onKeyDown(event) ? nil : event
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

enum LeftTab {
    case candidates
    case favorites
    case history
}

private enum FavoritesExportKind {
    case markdown
    case csv
}

struct ContentView: View {
    @StateObject private var model = DictModel()
    @StateObject private var history = SearchHistoryStore.shared
    @StateObject private var favorites = FavoritesStore.shared
    @State private var leftTab: LeftTab = .candidates
    @State private var favoriteFilter = ""
    @State private var hoveredTab: LeftTab?
    @State private var filter = ""
    @State private var selectedHeading: String?
    @State private var selectedDict: String?
    @State private var suggestions: [String] = []
    @State private var showDictPicker = false
    @FocusState private var queryFocused: Bool
    @State private var dictHovering = false
    @State private var toastMessage: String?
    @State private var toastSerial = 0

    @AppStorage("fontSize") private var fontSize: Double = 13
    @AppStorage("lineHeight") private var lineHeight: Double = 1.65
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("paper") private var paper = "default"
    @AppStorage("readingMode") private var readingMode = false
    @AppStorage("citationFormat") private var citationFormat = "markdown"
    @AppStorage("notesFolder") private var notesFolder = ""
    @AppStorage("noteTemplate") private var noteTemplate = ""
    @Environment(\.colorScheme) private var colorScheme

    private var preferredScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    private var effectiveScheme: ColorScheme {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return colorScheme
        }
    }

    private var palette: DSPalette {
        DS.palette(scheme: effectiveScheme, paper: paper)
    }

    private var currentDictTitle: String {
        guard let path = model.selected else { return "辞書を選択" }
        return model.dicts.first(where: { $0.path == path })?.title ?? "辞書を選択"
    }

    private var candidates: [Candidate] {
        let trimmed = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var order: [String] = []
        var groups: [String: [Hit]] = [:]
        for hit in model.hits {
            let key = normalizedHeading(hit.heading)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(hit)
        }
        var indexed = order.enumerated().map { index, heading in
            (candidate: Candidate(heading: heading, hits: groups[heading] ?? []), index: index)
        }
        indexed.sort { lhs, rhs in
            let lhsExact = lhs.candidate.heading == trimmed
            let rhsExact = rhs.candidate.heading == trimmed
            if lhsExact != rhsExact { return lhsExact }
            if lhs.candidate.heading != rhs.candidate.heading {
                return lhs.candidate.heading < rhs.candidate.heading
            }
            return lhs.index < rhs.index
        }
        return indexed.map { entry in
            Candidate(heading: entry.candidate.heading,
                      hits: entry.candidate.hits.sorted { dictRank($0.dictTitle) < dictRank($1.dictTitle) })
        }
    }

    /// Collapse dictionary-specific heading shapes (e.g. `みんしゅ‐しゅぎ【民主主義】`) to the headword.
    private func normalizedHeading(_ h: String) -> String {
        NoteWriter.normalizedHeading(h)
    }

    /// Strip dictionary markup decoration (◆ → ¶ etc.) from a displayed heading.
    private func cleanHeading(_ h: String) -> String {
        NoteWriter.cleanHeading(h)
    }

    /// 0 = the dictionary chosen in the toolbar, then a short preference list, then the rest.
    private func dictRank(_ title: String) -> Int {
        if title == currentDictTitle { return 0 }
        let prefs = ["広辞苑", "大辞林", "大辞泉", "明鏡", "新辞林", "新明解"]
        for (i, key) in prefs.enumerated() where title.contains(key) { return i + 1 }
        return prefs.count + 1
    }

    private var currentCandidate: Candidate? {
        if let heading = selectedHeading,
           let match = candidates.first(where: { $0.heading == heading }) {
            return match
        }
        return candidates.first
    }

    private var currentHit: Hit? {
        guard let candidate = currentCandidate else { return nil }
        if let dict = selectedDict,
           let match = candidate.hits.first(where: { $0.dictTitle == dict }) {
            return match
        }
        return candidate.hits.first
    }

    private func syncSelection() {
        let list = candidates
        guard !list.isEmpty else {
            selectedHeading = nil
            selectedDict = nil
            return
        }
        if let heading = selectedHeading,
           let candidate = list.first(where: { $0.heading == heading }) {
            if let dict = selectedDict,
               candidate.hits.contains(where: { $0.dictTitle == dict }) {
                return
            }
            selectedDict = candidate.hits.first?.dictTitle
            return
        }
        let first = list[0]
        selectedHeading = first.heading
        selectedDict = first.hits.first?.dictTitle
    }

    private func moveCandidate(_ delta: Int) -> Bool {
        let list = candidates
        guard !list.isEmpty else { return false }
        let currentIndex = list.firstIndex(where: { $0.heading == selectedHeading }) ?? 0
        let newIndex = min(max(currentIndex + delta, 0), list.count - 1)
        if newIndex != currentIndex || selectedHeading == nil {
            let candidate = list[newIndex]
            selectedHeading = candidate.heading
            selectedDict = candidate.hits.first?.dictTitle
        }
        return true
    }

    private func moveDict(_ delta: Int) -> Bool {
        guard let candidate = currentCandidate, !candidate.hits.isEmpty else { return false }
        let currentIndex = candidate.hits.firstIndex(where: { $0.dictTitle == selectedDict }) ?? 0
        let newIndex = min(max(currentIndex + delta, 0), candidate.hits.count - 1)
        selectedDict = candidate.hits[newIndex].dictTitle
        return true
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        let editingText = NSApp.keyWindow?.firstResponder is NSTextView

        if flags == [.command, .shift] {
            if chars == "c" {
                guard let hit = currentHit else { return false }
                copyCitation(hit)
                return true
            }
            if chars == "n" {
                guard let hit = currentHit else { return false }
                saveNote(for: hit)
                return true
            }
        }

        if flags == [.command] {
            if chars == "c" {
                guard !editingText, let hit = currentHit else { return false }
                copyCitation(hit)
                return true
            }
            if chars == "d" {
                guard let hit = currentHit else { return false }
                toggleFavorite(hit)
                return true
            }
            if !editingText {
                if chars == "+" || chars == "=" {
                    fontSize = min(24, max(12, fontSize + 1))
                    return true
                }
                if chars == "-" {
                    fontSize = min(24, max(12, fontSize - 1))
                    return true
                }
                if chars == "0" {
                    fontSize = 13
                    return true
                }
            }
            if chars.count == 1, let digit = Int(chars), digit >= 1, digit <= 9 {
                guard let candidate = currentCandidate,
                      candidate.hits.indices.contains(digit - 1) else { return false }
                selectedDict = candidate.hits[digit - 1].dictTitle
                return true
            }
        }

        if flags.isEmpty && !editingText {
            switch event.keyCode {
            case 126:
                return moveCandidate(-1)
            case 125:
                return moveCandidate(1)
            case 123:
                return moveDict(-1)
            case 124:
                return moveDict(1)
            default:
                break
            }
        }
        return false
    }

    private func plainBody(for hit: Hit) -> String {
        NoteWriter.plainBody(for: hit)
    }

    private func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    private func isFavorite(_ hit: Hit) -> Bool {
        favorites.contains(dict: hit.dictTitle, heading: normalizedHeading(hit.heading))
    }

    private func toggleFavorite(_ hit: Hit) {
        let wasFavorite = isFavorite(hit)
        let fav = Favorite(
            heading: normalizedHeading(hit.heading),
            dict: hit.dictTitle,
            body: plainBody(for: hit),
            added: Date()
        )
        favorites.toggle(fav)
        showToast(wasFavorite ? "お気に入りから削除しました" : "お気に入りに追加しました")
    }

    private func showToast(_ message: String) {
        toastSerial &+= 1
        withAnimation(.easeOut(duration: 0.15)) {
            toastMessage = message
        }
    }

    private func copyCitation(_ hit: Hit, format: String? = nil) {
        let fmt = format ?? citationFormat
        let body = plainBody(for: hit)
        if fmt == "plain" {
            copyToPasteboard(body + "\n――" + hit.dictTitle)
        } else {
            let quoted = body
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? ">" : "> \($0)" }
                .joined(separator: "\n")
            let title = normalizedHeading(hit.heading)
            copyToPasteboard("> **\(title)**（\(hit.dictTitle)）\n>\n" + quoted)
        }
        showToast("コピーしました")
    }


    private func exportFavorites(kind: FavoritesExportKind) {
        let items = favorites.items
        guard !items.isEmpty else { return }
        let isCSV = kind == .csv
        let stamp = exportDateStamp()
        let filename = (isCSV ? "anki-" : "語彙-") + stamp + (isCSV ? ".csv" : ".md")
        let text = isCSV ? FavoritesExport.ankiCSV(items) : FavoritesExport.markdown(items)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename
        panel.allowedContentTypes = [isCSV ? UTType.commaSeparatedText : UTType.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let count = items.count
        let savedName = url.lastPathComponent
        let work = Task.detached(priority: .userInitiated) {
            Result { try text.write(to: url, atomically: true, encoding: .utf8) }
        }
        Task { @MainActor in
            switch await work.value {
            case .success:
                showToast("書き出しました: \(savedName)（\(count)語）")
            case .failure(let error):
                showToast("書き出せません: \(error.localizedDescription)")
            }
        }
    }

    private func exportDateStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: Date())
    }

    private func copyFavoritesMarkdown() {
        let items = favorites.items
        guard !items.isEmpty else { return }
        copyToPasteboard(FavoritesExport.markdown(items))
        showToast("Markdown をコピーしました（\(items.count)語）")
    }

    private func saveNote(for hit: Hit) {
        let folderPath: String
        if notesFolder.isEmpty {
            guard let url = chooseFolder(startingAt: notesFolder) else { return }
            notesFolder = url.path
            folderPath = url.path
        } else {
            folderPath = notesFolder
        }
        let folderURL = URL(fileURLWithPath: folderPath, isDirectory: true)
        let template = noteTemplate.isEmpty ? NoteTemplate.default : noteTemplate
        let work = Task.detached(priority: .userInitiated) {
            NoteWriter.save(hit: hit, to: folderURL, template: template)
        }
        Task { @MainActor in
            let result = await work.value
            switch result {
            case .success(let url):
                showToast("ノートに保存しました: \(url.lastPathComponent)")
            case .failure(let error):
                showToast("保存できません: \(error.localizedDescription)")
            }
        }
    }

    private func chipToggle(_ title: String, isOn: Binding<Bool>, disabled: Bool = false, palette p: DSPalette) -> some View {
        let on = isOn.wrappedValue
        return Button {
            if !disabled { isOn.wrappedValue.toggle() }
        } label: {
            HStack(spacing: DS.sp4) {
                if on {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                }
                Text(title)
                    .font(.system(size: DS.body, weight: on ? .semibold : .regular))
            }
            .foregroundStyle(on ? p.accent : p.text2)
            .padding(.horizontal, DS.sp12)
            .frame(height: DS.controlH)
            .background(
                RoundedRectangle(cornerRadius: DS.rSmall, style: .continuous)
                    .fill(on ? p.accentSoft : p.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.rSmall, style: .continuous)
                    .stroke(on ? p.accent.opacity(0.6) : p.hairline, lineWidth: 1)
            )
            .opacity(disabled ? 0.4 : 1)
            .contentShape(RoundedRectangle(cornerRadius: DS.rSmall, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(title)
        .accessibilityValue(on ? "オン" : "オフ")
    }

    private func searchField(_ p: DSPalette) -> some View {
        HStack(spacing: DS.sp8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: DS.caption, weight: .medium))
                .foregroundStyle(p.text3)
            TextField("辞書を検索", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: DS.body))
                .foregroundStyle(p.text)
                .focused($queryFocused)
                .onSubmit { model.searchNow() }
        }
        .padding(.horizontal, DS.sp12)
        .frame(minWidth: 200, maxWidth: 420)
        .frame(height: DS.controlH)
        .background(Capsule().fill(p.bg))
        .overlay(Capsule().stroke(queryFocused ? p.accent : p.hairline, lineWidth: 1))
        .overlay(
            Capsule()
                .stroke(p.accentSoft, lineWidth: 3)
                .padding(-1.5)
                .opacity(queryFocused ? 1 : 0)
        )
        .contentShape(Capsule())
    }

    private func dictChooserButton(_ p: DSPalette) -> some View {
        Button {
            showDictPicker.toggle()
        } label: {
            HStack(spacing: DS.sp4) {
                Text(currentDictTitle)
                    .font(.system(size: DS.body))
                    .foregroundStyle(p.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 180, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: DS.caption, weight: .semibold))
                    .foregroundStyle(p.text2)
            }
            .padding(.horizontal, DS.sp12)
            .frame(height: DS.controlH)
            .background(
                RoundedRectangle(cornerRadius: DS.rSmall, style: .continuous)
                    .fill(dictHovering ? p.rowHover : p.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.rSmall, style: .continuous)
                    .stroke(p.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.rSmall, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { dictHovering = $0 }
        .popover(isPresented: $showDictPicker, arrowEdge: .bottom) {
            DictionaryPickerView(
                model: model,
                filter: $filter,
                palette: p,
                onSelect: { d in
                    model.selected = d.path
                    showDictPicker = false
                    model.searchNow()
                },
                onAddFolder: {
                    showDictPicker = false
                    model.pickFolder()
                }
            )
        }
    }

    private func toolbar(_ p: DSPalette) -> some View {
        HStack(spacing: DS.sp12) {
            searchField(p)
            Picker("検索方法", selection: $model.method) {
                Text("前方一致").tag(0)
                Text("後方一致").tag(1)
                Text("完全一致").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 190)
            chipToggle("全辞書", isOn: $model.searchAll, disabled: model.fullText, palette: p)
                .fixedSize(horizontal: true, vertical: false)
            chipToggle("全文", isOn: $model.fullText, palette: p)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: DS.sp8)
            if model.fullText {
                ToolbarButton(
                    title: "全文索引を作成",
                    systemImage: "text.magnifyingglass",
                    palette: p
                ) {
                    if let path = model.selected, path.hasSuffix(".mdx") {
                        showToast("全文索引は EPWING 辞書のみ")
                    } else {
                        model.buildFullTextIndex()
                    }
                }
                .disabled(model.isIndexing)
            }
            dictChooserButton(p)
                .layoutPriority(1)
        }
        .padding(.horizontal, DS.sp16)
        .frame(height: DS.toolbarH)
        .background(p.surface2)
        .overlay(alignment: .bottom) {
            Rectangle().fill(p.hairline).frame(height: 1)
        }
    }

    private var filteredFavorites: [Favorite] {
        let q = favoriteFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return favorites.items }
        return favorites.items.filter {
            $0.heading.localizedCaseInsensitiveContains(q) || $0.dict.localizedCaseInsensitiveContains(q)
        }
    }

    private func tabButton(_ tab: LeftTab, label: String, palette p: DSPalette) -> some View {
        let selected = leftTab == tab
        return Button {
            leftTab = tab
        } label: {
            Text(label)
                .font(.system(size: DS.caption, weight: selected ? .bold : .regular))
                .foregroundStyle(selected ? p.accent : p.text2)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(selected ? p.accentSoft : (hoveredTab == tab ? p.rowHover : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredTab = tab
            } else if hoveredTab == tab {
                hoveredTab = nil
            }
        }
    }

    private func leftTabs(_ p: DSPalette) -> some View {
        let favCount = favorites.items.count
        let favLabel = favCount > 0 ? "★お気に入り \(favCount)" : "お気に入り \(favCount)"
        return HStack(spacing: 0) {
            tabButton(.candidates, label: "候補", palette: p)
            tabButton(.favorites, label: favLabel, palette: p)
            tabButton(.history, label: "履歴", palette: p)
        }
        .frame(height: 28)
        .background(p.surface2)
        .overlay(alignment: .bottom) {
            Rectangle().fill(p.hairline).frame(height: 1)
        }
    }

    private func candidatesContent(_ p: DSPalette) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.status)
                    .font(.system(size: DS.caption))
                    .foregroundStyle(p.text3)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("↑↓ 候補 ・ ←→ 辞書 ・ ⌘C コピー ・ ⌘D お気に入り")
                    .font(.system(size: 10))
                    .foregroundStyle(p.text3.opacity(0.8))
                    .lineLimit(1)
            }
            .padding(.horizontal, DS.sp16)
            .padding(.vertical, DS.sp12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                Rectangle().fill(p.hairline).frame(height: 1)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(candidates) { candidate in
                            CandidateRowView(
                                candidate: candidate,
                                selected: selectedHeading == candidate.heading,
                                palette: p,
                                query: model.query.trimmingCharacters(in: .whitespacesAndNewlines)
                            ) {
                                selectedHeading = candidate.heading
                                selectedDict = candidate.hits.first?.dictTitle
                            }
                            .id(candidate.heading)
                        }
                    }
                }
                .onChange(of: selectedHeading) { heading in
                    guard let heading else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(heading, anchor: .center)
                    }
                }
            }
        }
    }

    private func favoritesContent(_ p: DSPalette) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.sp8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: DS.caption, weight: .medium))
                    .foregroundStyle(p.text3)
                TextField("お気に入りを絞り込み", text: $favoriteFilter)
                    .textFieldStyle(.plain)
                    .font(.system(size: DS.body))
                    .foregroundStyle(p.text)
            }
            .padding(.horizontal, DS.sp12)
            .frame(height: DS.controlH)
            .background(Capsule().fill(p.bg))
            .overlay(Capsule().stroke(p.hairline, lineWidth: 1))
            .padding(.horizontal, DS.sp12)
            .padding(.top, DS.sp12)
            .padding(.bottom, DS.sp8)

            HStack(spacing: DS.sp8) {
                Text("お気に入り \(favorites.items.count)語")
                    .font(.system(size: DS.caption))
                    .foregroundStyle(p.text2)
                Spacer(minLength: 0)
                Menu {
                    Button("Markdown を書き出す…") {
                        exportFavorites(kind: .markdown)
                    }
                    Button("Anki CSV を書き出す…") {
                        exportFavorites(kind: .csv)
                    }
                    Divider()
                    Button("クリップボードにコピー（Markdown）") {
                        copyFavoritesMarkdown()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("書き出す")
                        Image(systemName: "chevron.down")
                    }
                    .font(.system(size: DS.caption, weight: .medium))
                    .foregroundStyle(p.accent)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(favorites.items.isEmpty)
                .opacity(favorites.items.isEmpty ? 0.4 : 1)
            }
            .padding(.horizontal, DS.sp16)
            .padding(.bottom, DS.sp8)
            .overlay(alignment: .bottom) {
                Rectangle().fill(p.hairline).frame(height: 1)
            }

            if filteredFavorites.isEmpty {
                emptyState(favorites.items.isEmpty ? "お気に入りはありません" : "該当するお気に入りはありません", palette: p)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredFavorites) { fav in
                            FavoriteRowView(
                                favorite: fav,
                                palette: p,
                                action: {
                                    leftTab = .candidates
                                    model.setQueryAndSearch(fav.heading)
                                },
                                onDelete: { favorites.remove(id: fav.id) }
                            )
                        }
                    }
                }
            }
        }
    }

    private func historyContent(_ p: DSPalette) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("履歴 \(history.items.count)件")
                    .font(.system(size: DS.caption))
                    .foregroundStyle(p.text2)
                Spacer(minLength: DS.sp8)
                Button("履歴を消去") {
                    history.clear()
                }
                .buttonStyle(.plain)
                .font(.system(size: DS.caption, weight: .medium))
                .foregroundStyle(p.accent)
                .disabled(history.items.isEmpty)
                .opacity(history.items.isEmpty ? 0.4 : 1)
            }
            .padding(.horizontal, DS.sp16)
            .frame(height: 36)
            .overlay(alignment: .bottom) {
                Rectangle().fill(p.hairline).frame(height: 1)
            }

            if history.items.isEmpty {
                emptyState("履歴はありません", palette: p)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(history.items) { item in
                            HistoryRowView(
                                item: item,
                                palette: p,
                                action: {
                                    leftTab = .candidates
                                    model.setQueryAndSearch(item.query)
                                },
                                onDelete: { history.remove(item.query) }
                            )
                        }
                    }
                }
            }
        }
    }

    private func resultsPane(_ p: DSPalette) -> some View {
        VStack(spacing: 0) {
            leftTabs(p)
            switch leftTab {
            case .candidates:
                candidatesContent(p)
            case .favorites:
                favoritesContent(p)
            case .history:
                historyContent(p)
            }
        }
        .background(p.surface)
        .overlay(alignment: .trailing) {
            Rectangle().fill(p.hairline).frame(width: 1)
        }
    }

    private func emptyState(_ text: String, palette p: DSPalette) -> some View {
        Text(text)
            .font(.system(size: DS.caption))
            .foregroundStyle(p.text2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func subbookRow(palette p: DSPalette) -> some View {
        let idx = model.subbookTitles.indices.contains(model.subbookIndex) ? model.subbookIndex : 0
        let current = model.subbookTitles[idx]
        return HStack(spacing: DS.sp8) {
            Text("サブブック:")
                .font(.system(size: 11))
                .foregroundStyle(p.text3)
            Menu {
                ForEach(Array(model.subbookTitles.enumerated()), id: \.offset) { i, title in
                    Button {
                        model.subbookIndex = i
                        model.searchNow()
                    } label: {
                        Text(title)
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(current)
                    Image(systemName: "chevron.down")
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(model.subbookIndex != 0 ? p.accent : p.text2)
                .padding(.horizontal, DS.sp8)
                .frame(height: 22)
                .background(Capsule().fill(p.surface))
                .overlay(Capsule().stroke(p.hairline, lineWidth: 1))
                .contentShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private func dictTabs(_ candidate: Candidate, palette p: DSPalette) -> some View {
        let chips = HStack(spacing: DS.sp8) {
            ForEach(candidate.hits) { hit in
                DictChipView(
                    title: hit.dictTitle,
                    selected: (selectedDict ?? candidate.hits.first?.dictTitle) == hit.dictTitle,
                    palette: p
                ) {
                    selectedDict = hit.dictTitle
                }
            }
        }
        return Group {
            if candidate.hits.count > 6 {
                ScrollView(.horizontal, showsIndicators: false) {
                    chips
                }
            } else {
                chips
            }
        }
    }

    private func referenceTerms(_ hit: Hit) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []
        for segment in hit.segments {
            guard case .ref(let raw) = segment else { continue }
            let pieces = raw.components(separatedBy: CharacterSet(charactersIn: "／/・,"))
            for piece in pieces {
                let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                var term = trimmed
                if let a = trimmed.range(of: "【"),
                   let b = trimmed.range(of: "】", range: a.upperBound..<trimmed.endIndex) {
                    term = String(trimmed[a.upperBound..<b.lowerBound])
                }
                term = term.trimmingCharacters(in: .whitespacesAndNewlines)
                if !term.isEmpty && seen.insert(term).inserted {
                    terms.append(term)
                }
            }
        }
        return terms
    }

    private func referenceRow(_ terms: [String], palette p: DSPalette) -> some View {
        HStack(spacing: DS.sp8) {
            Text("参照:")
                .font(.system(size: DS.caption))
                .foregroundStyle(p.text3)
                .lineLimit(1)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DS.sp8) {
                    ForEach(terms, id: \.self) { term in
                        RefChipView(title: term, palette: p) {
                            model.setQueryAndSearch(term)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func readerContent(_ candidate: Candidate, _ hit: Hit, palette p: DSPalette) -> some View {
        let refTerms = referenceTerms(hit)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: DS.sp8) {
                    dictTabs(candidate, palette: p)
                    if model.subbookTitles.count > 1 {
                        subbookRow(palette: p)
                    }
                }
                .padding(.bottom, DS.sp16)
                Text(hit.dictTitle.uppercased())
                    .font(.system(size: DS.caption, weight: .semibold))
                    .foregroundStyle(p.accent)
                    .tracking(DS.caption * 0.06)
                Text(highlighted(
                    cleanHeading(hit.heading),
                    query: model.query.trimmingCharacters(in: .whitespacesAndNewlines),
                    base: p.text,
                    highlight: p.accent
                ))
                    .font(.system(size: DS.large, weight: .bold))
                    .lineSpacing(DS.sp4)
                    .tracking(-DS.large * 0.015)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, DS.sp8)
                renderedText(hit.segments)
                    .font(.system(size: readingMode ? max(fontSize, 15) : fontSize))
                    .foregroundStyle(p.text)
                    .lineSpacing(fontSize * ((readingMode ? lineHeight + 0.2 : lineHeight) - 1.0))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, DS.sp24)
                if !refTerms.isEmpty {
                    referenceRow(refTerms, palette: p)
                        .padding(.top, DS.sp16)
                }
                actionRow(hit, palette: p)
            }
            .frame(maxWidth: 660, alignment: .leading)
            .padding(.top, DS.sp40)
            .padding(.horizontal, DS.sp32)
            .padding(.bottom, DS.sp32)
            .frame(maxWidth: .infinity)
        }
        .background(p.surface)
    }

    /// Split button: pill copies the citation; the chevron opens a small menu (plain citation / body only).
    private func citationControls(_ hit: Hit, palette p: DSPalette) -> some View {
        PillButton(title: "コピー", primary: true, palette: p) {
            copyCitation(hit)
        }
    }

    private func favoritePill(_ hit: Hit, palette p: DSPalette) -> some View {
        let favorited = isFavorite(hit)
        return Button {
            toggleFavorite(hit)
        } label: {
            Text(favorited ? "★ お気に入り済み" : "☆ お気に入り")
                .font(.system(size: DS.caption, weight: .medium))
                .foregroundStyle(favorited ? p.accent : p.text)
                .padding(.horizontal, DS.sp16)
                .frame(height: DS.controlH)
                .background(
                    Capsule().fill(favorited ? p.accentSoft : p.surface)
                )
                .overlay(
                    Capsule().stroke(favorited ? p.accent : p.hairline, lineWidth: 1)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func actionRow(_ hit: Hit, palette p: DSPalette) -> some View {
        HStack(spacing: DS.sp8) {
            citationControls(hit, palette: p)
            favoritePill(hit, palette: p)
            PillButton(title: "ノート", primary: false, palette: p) {
                saveNote(for: hit)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, DS.sp16)
        .overlay(alignment: .top) {
            Rectangle().fill(p.hairline).frame(height: 1)
        }
        .padding(.top, DS.sp32)
    }

    private var selectedFullTextIndexExists: Bool {
        guard let path = model.selected else { return false }
        return FileManager.default.fileExists(atPath: DictModel.fullTextIndexURL(for: path).path)
    }

    private func noHitPanel(_ p: DSPalette) -> some View {
        let trimmed = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasIndex = selectedFullTextIndexExists
        return VStack(spacing: DS.sp12) {
            Text("見つかりません")
                .font(.system(size: DS.title, weight: .semibold))
                .foregroundStyle(p.text)
            Text("「\(trimmed)」")
                .font(.system(size: DS.body))
                .foregroundStyle(p.text2)
                .lineLimit(1)
            VStack(spacing: DS.sp8) {
                if model.method != 0 {
                    PillButton(title: "前方一致で探す", primary: true, palette: p) {
                        model.method = 0
                        model.searchNow()
                    }
                }
                if hasIndex {
                    PillButton(title: "全文検索で探す", primary: model.method == 0, palette: p) {
                        model.fullText = true
                        model.searchNow()
                    }
                } else {
                    PillButton(title: "全文索引を作成して探す", primary: model.method == 0, palette: p) {
                        if let path = model.selected, path.hasSuffix(".mdx") {
                            showToast("全文索引は EPWING 辞書のみ")
                        } else {
                            model.buildFullTextIndex()
                        }
                    }
                    .disabled(model.isIndexing)
                }
            }
            .padding(.top, DS.sp4)

            if !suggestions.isEmpty {
                VStack(spacing: DS.sp8) {
                    Text("もしかして:")
                        .font(.system(size: DS.caption))
                        .foregroundStyle(p.text3)
                    HStack(spacing: DS.sp8) {
                        ForEach(suggestions, id: \.self) { suggestion in
                            Button {
                                model.setQueryAndSearch(suggestion)
                            } label: {
                                Text(suggestion)
                                    .font(.system(size: DS.caption, weight: .medium))
                                    .foregroundStyle(p.text)
                                    .lineLimit(1)
                                    .padding(.horizontal, DS.sp12)
                                    .frame(height: 26)
                                    .background(
                                        RoundedRectangle(cornerRadius: 999, style: .continuous)
                                            .fill(p.surface)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 999, style: .continuous)
                                            .stroke(p.hairline, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.top, DS.sp16)
            }
        }
        .padding(DS.sp32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(p.surface)
        .task(id: trimmed) {
            suggestions = []
            guard trimmed.count >= 2 else { return }
            let dicts = model.dicts
            guard !dicts.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            let found = await Task.detached(priority: .userInitiated) {
                DictModel.suggestions(dicts: dicts, query: trimmed)
            }.value
            guard !Task.isCancelled else { return }
            suggestions = found
        }
    }

    @ViewBuilder
    private func readerPane(_ p: DSPalette) -> some View {
        let trimmed = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            emptyState("語を入力して検索", palette: p)
        } else if model.hits.isEmpty {
            noHitPanel(p)
        } else if let candidate = currentCandidate, let hit = currentHit {
            readerContent(candidate, hit, palette: p)
        } else {
            emptyState("", palette: p)
        }
    }

    private func splitBody(_ p: DSPalette) -> some View {
        HStack(spacing: 0) {
            resultsPane(p)
                .frame(width: 300)
            readerPane(p)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(p.surface)
    }

    var body: some View {
        let p = palette
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                toolbar(p)
                splitBody(p)
            }
            .background(p.bg)

            if let message = toastMessage {
                Text(message)
                    .font(.system(size: DS.caption))
                    .foregroundStyle(p.text)
                    .padding(.horizontal, DS.sp16)
                    .padding(.vertical, DS.sp8)
                    .background(Capsule().fill(p.surface2))
                    .overlay(Capsule().stroke(p.hairline, lineWidth: 1))
                    .padding(.bottom, DS.sp24)
                    .id(toastSerial)
                    .task(id: toastSerial) {
                        try? await Task.sleep(nanoseconds: 1_600_000_000)
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeOut(duration: 0.2)) {
                            toastMessage = nil
                        }
                    }
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .background(p.bg)
        .background(
            KeyMonitorView(onKeyDown: { event in handleKey(event) })
                .allowsHitTesting(false)
        )
        .preferredColorScheme(preferredScheme)
        .task {
            leftTab = model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .history : .candidates
            model.scan()
            model.search()
            syncSelection()
        }
        .onChange(of: model.query) { newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                leftTab = .history
            } else {
                leftTab = .candidates
            }
        }
        .onChange(of: model.hits.map(\.id)) { _ in
            syncSelection()
        }
        .onOpenURL { url in
            handleOpenURL(url)
        }
    }

    private func handleOpenURL(_ url: URL) {
        guard url.scheme?.lowercased() == "dictapp" else { return }
        if let host = url.host, !host.isEmpty, host.lowercased() != "search" { return }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: { $0.name == "q" })?.value else { return }
        let q = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        model.setQueryAndSearch(q)
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.mainWindow
            ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) })
            ?? NSApp.windows.first {
            if !window.isKeyWindow {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }
}

// MARK: - Global hotkey + palette

enum HotKey {
    private static var hotKeyRef: EventHotKeyRef?
    private static var handlerRef: EventHandlerRef?
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ -> OSStatus in
                Task { @MainActor in
                    PaletteController.shared.show()
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &handlerRef
        )

        let hotKeyID = EventHotKeyID(signature: OSType(0x44494354), id: 1)
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_K),
            UInt32(controlKey | optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        if ProcessInfo.processInfo.environment["DICTAPP_DEBUG_HOTKEY"] != nil {
            let msg = "DictApp: RegisterEventHotKey status=\(status) handler=\(handlerStatus) noErr=\(noErr)\n"
            FileHandle.standardError.write(Data(msg.utf8))
        }
    }
}

struct PaletteCandidate: Identifiable {
    var id: String { heading }
    let heading: String
    let hits: [Hit]
}

@MainActor
final class PaletteModel: ObservableObject {
    static let shared = PaletteModel()

    @Published var query = "" {
        didSet { scheduleSearch() }
    }
    @Published var candidates: [PaletteCandidate] = []
    @Published var selectedCandidate = 0
    @Published var selectedDict = 0
    @Published var searching = false

    private static var cachedDicts: [DictInfo]?
    private var debounceTask: Task<Void, Never>?
    private var searchGeneration = 0

    private init() {}

    func reset() {
        debounceTask?.cancel()
        debounceTask = nil
        searchGeneration &+= 1
        query = ""
        candidates = []
        selectedCandidate = 0
        selectedDict = 0
        searching = false
    }

    private func scheduleSearch() {
        debounceTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            searchGeneration &+= 1
            debounceTask = nil
            candidates = []
            selectedCandidate = 0
            selectedDict = 0
            searching = false
            return
        }
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.search()
        }
    }

    private static func loadDictsIfNeeded() -> [DictInfo] {
        if let cached = cachedDicts { return cached }
        _ = dict_init()
        let root = ("~/Dictionaries/epwing" as NSString).expandingTildeInPath
        var buf = [CChar](repeating: 0, count: 1 << 20)
        let n = buf.withUnsafeMutableBufferPointer { p in
            scan_books_c(root, p.baseAddress, Int32(p.count))
        }
        var out: [DictInfo] = []
        if n >= 0 {
            let text = String(cString: buf)
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    out.append(DictInfo(path: parts[0], title: parts[1]))
                }
            }
        }
        out.sort { $0.title < $1.title }
        cachedDicts = out
        return out
    }

    private func search() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchGeneration &+= 1
        let gen = searchGeneration
        guard !q.isEmpty else {
            candidates = []
            selectedCandidate = 0
            selectedDict = 0
            searching = false
            return
        }
        let list = Self.loadDictsIfNeeded()
        guard !list.isEmpty else {
            candidates = []
            selectedCandidate = 0
            selectedDict = 0
            searching = false
            return
        }
        searching = true
        let work = Task.detached(priority: .userInitiated) {
            DictModel.searchAllBooks(dicts: list, query: q, method: 0)
        }
        Task { @MainActor [weak self] in
            let result = await work.value
            guard let self, self.searchGeneration == gen else { return }
            self.candidates = Self.makeCandidates(from: result.hits, query: q)
            self.selectedCandidate = 0
            self.selectedDict = 0
            self.searching = false
        }
    }

    private static func dictRank(_ title: String) -> Int {
        let prefs = ["広辞苑", "大辞林", "大辞泉", "明鏡", "新辞林", "新明解"]
        for (i, key) in prefs.enumerated() where title.contains(key) { return i }
        return prefs.count
    }

    private static func makeCandidates(from hits: [Hit], query: String) -> [PaletteCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var order: [String] = []
        var groups: [String: [Hit]] = [:]
        for hit in hits {
            let key = NoteWriter.normalizedHeading(hit.heading)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(hit)
        }
        let indexed = order.enumerated().map { index, heading -> (heading: String, hits: [Hit], index: Int) in
            (heading: heading, hits: groups[heading] ?? [], index: index)
        }
        let sorted = indexed.sorted { lhs, rhs in
            let lhsExact = lhs.heading == trimmed
            let rhsExact = rhs.heading == trimmed
            if lhsExact != rhsExact { return lhsExact }
            if lhs.heading != rhs.heading { return lhs.heading < rhs.heading }
            return lhs.index < rhs.index
        }
        return sorted.prefix(30).map { entry in
            PaletteCandidate(
                heading: entry.heading,
                hits: entry.hits.sorted { dictRank($0.dictTitle) < dictRank($1.dictTitle) }
            )
        }
    }

    var currentCandidate: PaletteCandidate? {
        guard candidates.indices.contains(selectedCandidate) else { return nil }
        return candidates[selectedCandidate]
    }

    func currentHit() -> Hit? {
        guard let candidate = currentCandidate else { return nil }
        if candidate.hits.indices.contains(selectedDict) {
            return candidate.hits[selectedDict]
        }
        return candidate.hits.first
    }

    func selectCandidate(_ index: Int) {
        guard candidates.indices.contains(index) else { return }
        selectedCandidate = index
        selectedDict = 0
    }

    func selectDict(_ index: Int) {
        guard let candidate = currentCandidate,
              candidate.hits.indices.contains(index) else { return }
        selectedDict = index
    }

    func moveCandidate(_ delta: Int) {
        guard !candidates.isEmpty else { return }
        let next = min(max(selectedCandidate + delta, 0), candidates.count - 1)
        if next != selectedCandidate {
            selectedCandidate = next
            selectedDict = 0
        }
    }

    func moveDict(_ delta: Int) {
        guard let candidate = currentCandidate, !candidate.hits.isEmpty else { return }
        selectedDict = min(max(selectedDict + delta, 0), candidate.hits.count - 1)
    }

    func copyCitation() {
        guard let hit = currentHit() else { return }
        let title = NoteWriter.normalizedHeading(hit.heading)
        let quoted = NoteWriter.quoteBlock(for: hit)
        let text = "> **\(title)**（\(hit.dictTitle)）\n>\n" + quoted
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}

@MainActor
/// Non-activating panel: can take keyboard input without activating the app (Spotlight-style).
final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PaletteController {
    static let shared = PaletteController()
    private(set) var panel: NSPanel?

    private init() {}

    private func makePanel() -> NSPanel {
        let panel = PalettePanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "DictApp"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.contentView = NSHostingView(rootView: PaletteView(model: PaletteModel.shared))
        return panel
    }

    func show() {
        let panel = panel ?? makePanel()
        self.panel = panel
        PaletteModel.shared.reset()
        if SelectionReader.isTrusted,
           let front = NSWorkspace.shared.frontmostApplication {
            let mainBundleID = Bundle.main.bundleIdentifier
            let isSelfByBundle = front.bundleIdentifier == mainBundleID
            let isSelfByName = mainBundleID == nil
                && front.localizedName == ProcessInfo.processInfo.processName
            if !isSelfByBundle, !isSelfByName,
               let text = SelectionReader.frontmostSelectedText(),
               !text.isEmpty {
                PaletteModel.shared.query = text
            }
        }
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            let size = panel.frame.size
            let origin = NSPoint(
                x: visible.midX - size.width / 2,
                y: visible.midY - size.height / 2
            )
            panel.setFrameOrigin(origin)
        }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

private struct PaletteView: View {
    @ObservedObject var model: PaletteModel
    @FocusState private var queryFocused: Bool
    @State private var keyMonitor: Any?

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("paper") private var paper = "default"

    private var effectiveScheme: ColorScheme {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return colorScheme
        }
    }

    private var palette: DSPalette {
        DS.palette(scheme: effectiveScheme, paper: paper)
    }

    var body: some View {
        let p = palette
        VStack(spacing: 0) {
            searchBar(p)
            Rectangle().fill(p.hairline).frame(height: 1)
            HStack(spacing: 0) {
                candidateList(p)
                    .frame(width: 190)
                Rectangle().fill(p.hairline).frame(width: 1)
                preview(p)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().fill(p.hairline).frame(height: 1)
            HStack(spacing: 0) {
                Text("↑↓ 候補 ・ ←→ 辞書 ・ ⏎ コピー ・ esc 閉じる")
                if !SelectionReader.isTrusted {
                    Text("・選択テキスト自動入力にはアクセシビリティ許可")
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(p.text3)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
        }
        .frame(width: 560, height: 420)
        .background(p.bg)
        .onAppear {
            DispatchQueue.main.async {
                queryFocused = true
            }
            if keyMonitor == nil {
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    handleKey(event)
                }
            }
        }
        .onDisappear {
            if let monitor = keyMonitor {
                NSEvent.removeMonitor(monitor)
                keyMonitor = nil
            }
        }
    }

    private func searchBar(_ p: DSPalette) -> some View {
        HStack(spacing: DS.sp8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: DS.body))
                .foregroundStyle(p.text3)
            TextField("辞書を検索", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(p.text)
                .focused($queryFocused)
        }
        .padding(.horizontal, DS.sp12)
        .frame(height: 36)
        .background(
            RoundedRectangle(cornerRadius: DS.rMedium, style: .continuous)
                .fill(p.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.rMedium, style: .continuous)
                .stroke(queryFocused ? p.accent : p.hairline, lineWidth: 1)
        )
        .padding(.horizontal, DS.sp16)
        .padding(.top, 30)
        .padding(.bottom, DS.sp12)
    }

    private func candidateList(_ p: DSPalette) -> some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(model.candidates.indices, id: \.self) { index in
                    let candidate = model.candidates[index]
                    let selected = index == model.selectedCandidate
                    Button {
                        model.selectCandidate(index)
                    } label: {
                        HStack(spacing: DS.sp4) {
                            Text(candidate.heading)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(selected ? p.accent : p.text)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 2)
                            if candidate.hits.count > 1 {
                                Text("\(candidate.hits.count)冊")
                                    .font(.system(size: DS.caption))
                                    .foregroundStyle(p.text3)
                            }
                        }
                        .padding(.horizontal, DS.sp8)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(selected ? p.accentSoft : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, DS.sp8)
            .padding(.vertical, DS.sp8)
        }
        .frame(maxHeight: .infinity)
        .background(p.surface)
    }

    @ViewBuilder
    private func preview(_ p: DSPalette) -> some View {
        let trimmed = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            VStack {
                Spacer()
                Text("語を入力（全辞書を横断）")
                    .font(.system(size: DS.body))
                    .foregroundStyle(p.text3)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(p.surface)
        } else if let candidate = model.currentCandidate, let hit = model.currentHit() {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.sp12) {
                    dictChips(candidate, palette: p)
                    Text(candidate.heading)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(p.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(NoteWriter.plainBody(for: hit))
                        .font(.system(size: 13))
                        .foregroundStyle(p.text)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(DS.sp16)
            }
            .background(p.surface)
        } else if model.searching {
            VStack {
                Spacer()
                Text("検索中…")
                    .font(.system(size: DS.caption))
                    .foregroundStyle(p.text3)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(p.surface)
        } else {
            VStack {
                Spacer()
                Text("見つかりません")
                    .font(.system(size: DS.body))
                    .foregroundStyle(p.text3)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(p.surface)
        }
    }

    private func dictChips(_ candidate: PaletteCandidate, palette p: DSPalette) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(candidate.hits.indices, id: \.self) { index in
                    let selected = index == model.selectedDict
                    Button {
                        model.selectDict(index)
                    } label: {
                        Text(candidate.hits[index].dictTitle)
                            .font(.system(size: DS.caption, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? p.accent : p.text2)
                            .lineLimit(1)
                            .padding(.horizontal, 9)
                            .frame(height: 22)
                            .background(
                                Capsule().fill(selected ? p.accentSoft : p.surface)
                            )
                            .overlay(
                                Capsule().stroke(selected ? p.accent : p.hairline, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        guard let panel = PaletteController.shared.panel,
              panel.isVisible,
              event.window === panel else { return event }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags.isEmpty else { return event }
        switch event.keyCode {
        case 53:
            PaletteController.shared.hide()
            return nil
        case 36, 76:
            model.copyCitation()
            PaletteController.shared.hide()
            return nil
        case 125:
            model.moveCandidate(1)
            return nil
        case 126:
            model.moveCandidate(-1)
            return nil
        case 123:
            model.moveDict(-1)
            return nil
        case 124:
            model.moveDict(1)
            return nil
        default:
            return event
        }
    }
}
