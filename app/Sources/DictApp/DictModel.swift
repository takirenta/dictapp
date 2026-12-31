import Foundation
import Combine
import AppKit
import CEBP

enum CandidateSort: String {
    case standard
    case kana
}

struct Backlink: Identifiable, Equatable {
    let term: String
    let count: Int
    var id: String { term }
}

/// Thread-safe progress/result box shared between the detached index builder and the main actor.
final class FTBatchProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false
    private var _done = 0
    private var _current = ""
    private var _finished = false
    private var _built = 0
    private var _failures: [String] = []
    private var _stopped = false
    func cancel() { lock.lock(); _cancelled = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    func set(done: Int, current: String) { lock.lock(); _done = done; _current = current; lock.unlock() }
    func finish(built: Int, failures: [String], stopped: Bool) {
        lock.lock(); _built = built; _failures = failures; _stopped = stopped; _finished = true; lock.unlock()
    }
    var snapshot: (done: Int, current: String, finished: Bool, built: Int, failures: [String], stopped: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (_done, _current, _finished, _built, _failures, _stopped)
    }
}

@MainActor
final class DictModel: ObservableObject {
    static let shared = DictModel()

    @Published var query = "民主主義" {
        didSet { scheduleSearch() }
    }
    @Published var method = 5 {   // 既定は自動（前方+後方+クロス+条件の統合、EBMac の自動検索相当）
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
    @Published var isSearching = false
    /// True while `jumpToTerm` is retrying internal query variants, so the UI does
    /// not treat those internal query changes as a new user navigation.
    @Published private(set) var isNavigating = false
    /// Query `jumpToTerm` currently expects while `isNavigating` is true. The UI
    /// compares this with `query` when navigation ends to detect user input that
    /// arrived during the jump fallback.
    private(set) var navigationExpectedQuery: String?
    private var isScanning = false
    @Published var candidates: [Candidate] = []
    @Published var status = ""
    @Published var isIndexing = false
    /// Full-text builds currently queued/running, keyed by book path.
    private var ftBuildInFlight: Set<String> = []
    @Published var ftBatchActive = false
    @Published var ftBatchDone = 0
    @Published var ftBatchTotal = 0
    @Published var ftBatchCurrent = ""
    @Published var ftBatchSummary = ""
    private var ftBatchProgress: FTBatchProgress?
    /// Generation of the current/latest full-text batch. A polling task may only
    /// write batch state while its generation is still the current one.
    private var ftBatchGeneration = 0
    /// True from cancel until the cancelled batch's polling task observes finished.
    /// Blocks starting a new batch while the old builder is still draining.
    private var ftBatchSettling = false
    @Published var folders: [String] = []
    @Published var mdictFolders: [String] = []
    @Published var backlinks: [Backlink] = []

    init() {
        let defaults = UserDefaults.standard
        if let saved = defaults.stringArray(forKey: "epwingFolders") {
            folders = saved
        } else {
            folders = [NSHomeDirectory() + "/Dictionaries/epwing"]
        }
        if let saved = defaults.stringArray(forKey: "mdictFolders") {
            mdictFolders = saved
        } else {
            mdictFolders = [NSHomeDirectory() + "/Dictionaries/mdict_extracted"]
        }
    }

    deinit {
        searchWork?.cancel()
    }

    private var initialized = false
    private var searchTask: Task<Void, Never>?
    // Only mutated on the MainActor; `nonisolated` lets `deinit` cancel it.
    private nonisolated(unsafe) var searchWork: Task<Void, Never>?
    private var jumpFallbackTask: Task<Void, Never>?
    private var searchCompletionWaiter: (generation: Int, continuation: CheckedContinuation<Bool, Never>)?
    private var backlinkTask: Task<Void, Never>?
    private var backlinkGeneration = 0
    private var lastHits: [Hit] = []

    /// libeb is not safe for concurrent use across books; serialize every libeb call.
    nonisolated static let ebLock = NSRecursiveLock()
    private var searchGeneration = 0

    var candidateSort: CandidateSort {
        CandidateSort(rawValue: UserDefaults.standard.string(forKey: "candidateSort") ?? "") ?? .standard
    }

    /// EPWING search methods exposed to the UI. 3 = cross (heading contains),
    /// 4 = keyword (EPWING 条件検索), 5 = auto = union of 0,1,3,4 (EBMac の自動検索相当).
    nonisolated static let autoMethods: [Int32] = [0, 1, 3, 4]

    // MARK: - Query variants (表記ゆれ吸収)

    /// Alternative spellings of a query, tried only when the exact query returns nothing:
    /// NFKC (full/half width), lower-case, hiragana↔katakana, spaces removed.
    nonisolated static func queryVariants(_ q: String) -> [String] {
        var out: [String] = []
        func add(_ s: String) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty && !out.contains(t) { out.append(t) }
        }
        add(q)
        let nfkc = q.precomposedStringWithCompatibilityMapping
        add(nfkc)
        add(nfkc.lowercased())
        add(Self.toKatakana(nfkc))
        add(Self.toHiragana(nfkc))
        add(nfkc.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "　", with: ""))
        return out
    }

    nonisolated static func toKatakana(_ s: String) -> String {
        let scalars = s.unicodeScalars.map { sc -> UnicodeScalar in
            if (0x3041...0x3096).contains(sc.value), let n = UnicodeScalar(sc.value + 0x60) { return n }
            return sc
        }
        return String(String.UnicodeScalarView(scalars))
    }

    nonisolated static func toHiragana(_ s: String) -> String {
        let scalars = s.unicodeScalars.map { sc -> UnicodeScalar in
            if (0x30A1...0x30F6).contains(sc.value), let n = UnicodeScalar(sc.value - 0x60) { return n }
            return sc
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private func setHits(_ newHits: [Hit]) {
        lastHits = newHits
        hits = newHits
        isSearching = false
        rebuildCandidates()
        finishSearchWaiter(generation: searchGeneration)
    }

    func rebuildCandidates() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var order: [String] = []
        var groups: [String: [Hit]] = [:]
        for hit in lastHits {
            let key = NoteWriter.normalizedHeading(hit.heading)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(hit)
        }
        let indexed = order.enumerated().map { index, heading in
            (candidate: Candidate(heading: heading, hits: groups[heading] ?? []), index: index)
        }
        switch candidateSort {
        case .standard:
            // Relevance first: exact heading > heading prefix > heading contains > body-only hits
            // (条件検索 hits such as 類語辞典の分類番号 can never outrank a real heading match).
            let sorted = indexed.sorted { lhs, rhs in
                // A group may mix body-only and heading hits; rank it by its BEST (minimum)
                // rank so a real heading match in the group is not hidden. All-body groups
                // naturally get 3 from every hit.
                func groupRank(_ candidate: Candidate) -> Int {
                    candidate.hits.map {
                        Self.matchRank(heading: candidate.heading, query: trimmed, fromBody: $0.fromBody)
                    }.min() ?? 3
                }
                let lr = groupRank(lhs.candidate)
                let rr = groupRank(rhs.candidate)
                if lr != rr { return lr < rr }
                if lhs.candidate.heading != rhs.candidate.heading {
                    return lhs.candidate.heading < rhs.candidate.heading
                }
                return lhs.index < rhs.index
            }
            candidates = sorted.map { entry in
                Candidate(heading: entry.candidate.heading,
                          hits: sortedHits(entry.candidate.hits))
            }
        case .kana:
            let sorted = indexed.sorted { lhs, rhs in
                let cmp = lhs.candidate.heading.localizedStandardCompare(rhs.candidate.heading)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.index < rhs.index
            }
            candidates = sorted.map { entry in
                Candidate(heading: entry.candidate.heading,
                          hits: sortedHits(entry.candidate.hits))
            }
        }
    }

    /// Rank a heading match for candidate ordering. Body-only hits (条件検索/body matches)
    /// always rank lowest (3) regardless of the heading text.
    nonisolated static func matchRank(heading: String, query: String, fromBody: Bool) -> Int {
        if fromBody { return 3 }
        if heading == query { return 0 }
        if heading.hasPrefix(query) { return 1 }
        if heading.contains(query) { return 2 }
        return 3
    }

    /// Display order of dictionary blocks inside a candidate (shared with the palette).
    /// "dictOrder" = "title" sorts by dictionary name; "custom" uses `dictOrderList`;
    /// default puts the chosen dictionary first, then a short preference list
    /// (広辞苑 → 大辞林 → 大辞泉 → 明鏡 …).
    nonisolated static func sortHitsForDisplay(_ hits: [Hit], selectedTitle: String?) -> [Hit] {
        let defaults = UserDefaults.standard
        switch defaults.string(forKey: "dictOrder") ?? "default" {
        case "title":
            return hits.sorted { $0.dictTitle < $1.dictTitle }
        case "custom":
            let list = defaults.stringArray(forKey: "dictOrderList") ?? []
            func rank(_ title: String) -> Int {
                if let i = list.firstIndex(of: title) { return i }
                // subbook-suffixed titles (e.g. 「…辞典（和英）」) follow their base dictionary
                if let i = list.firstIndex(where: { title.contains($0) }) { return i }
                return list.count
            }
            return hits.sorted { a, b in
                let ra = rank(a.dictTitle), rb = rank(b.dictTitle)
                if ra != rb { return ra < rb }
                return a.dictTitle < b.dictTitle
            }
        default:
            let prefs = ["広辞苑", "大辞林", "大辞泉", "明鏡", "新辞林", "新明解"]
            func prefRank(_ title: String) -> Int {
                if let sel = selectedTitle, title == sel { return 0 }
                for (i, key) in prefs.enumerated() where title.contains(key) { return i + 1 }
                return prefs.count + 1
            }
            return hits.sorted { a, b in
                let ra = prefRank(a.dictTitle), rb = prefRank(b.dictTitle)
                if ra != rb { return ra < rb }
                return a.dictTitle < b.dictTitle
            }
        }
    }

    private func sortedHits(_ hits: [Hit]) -> [Hit] {
        let selectedTitle = selected.flatMap { path in dicts.first(where: { $0.path == path })?.title }
        return Self.sortHitsForDisplay(hits, selectedTitle: selectedTitle)
    }

    func scheduleSearch() {
        searchTask?.cancel()
        searchWork?.cancel()
        cancelSearchWaiter()
        // Invalidate in-flight searches at input time (not after the debounce),
        // so a result arriving during the debounce window cannot publish.
        searchGeneration &+= 1
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.search()
        }
    }

    /// Load headings across all EPWING full-text indexes that point back to `term`.
    func loadBacklinks(for term: String) {
        backlinkTask?.cancel()
        backlinks = []
        backlinkGeneration &+= 1
        let gen = backlinkGeneration
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        // Fewer than 3 characters forces a full body LIKE scan on every EPWING index (seconds of I/O),
        // so backlinks are skipped for such short terms.
        guard trimmed.count >= 3 else { return }
        let dbPaths = dicts
            .filter { $0.kind == .epwing }
            .map { Self.fullTextIndexURL(for: $0.path).path }
            .filter { FileManager.default.fileExists(atPath: $0) }
        guard !dbPaths.isEmpty else { return }
        let model = self
        backlinkTask = Task.detached(priority: .utility) { [dbPaths, trimmed] in
            var order: [String] = []
            var counts: [String: Int] = [:]
            var processed = 0
            let bufSize = 1 << 20
            for dbPath in dbPaths {
                if Task.isCancelled || processed > 400 { break }
                var buf = [CChar](repeating: 0, count: bufSize)
                let n = dbPath.withCString { dbC in
                    trimmed.withCString { termC in
                        buf.withUnsafeMutableBufferPointer { p in
                            ft_backlinks_c(dbC, termC, 10, p.baseAddress, Int32(p.count))
                        }
                    }
                }
                guard n > 0 else { continue }
                let text = String(cString: buf)
                for line in text.split(separator: "\n") {
                    if processed > 400 { break }
                    processed += 1
                    let word = NoteWriter.displayHeading(String(line))
                    // Skip single-character headings (kanji entries list hundreds of references → noise).
                    guard word.count >= 2 else { continue }
                    if counts[word] == nil { order.append(word) }
                    counts[word, default: 0] += 1
                }
            }
            guard !Task.isCancelled else { return }
            let sorted = order
                .map { Backlink(term: $0, count: counts[$0] ?? 1) }
                .sorted { lhs, rhs in
                    if lhs.count != rhs.count { return lhs.count > rhs.count }
                    return lhs.term < rhs.term
                }
            let capped = Array(sorted.prefix(24))
            await MainActor.run {
                guard model.backlinkGeneration == gen, !Task.isCancelled else { return }
                model.backlinks = capped
            }
        }
    }

    func scan() {
        // libeb is not thread-safe: serialise scans and skip re-entrant calls
        // (multiple windows each fire .task { model.scan() } at launch).
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        Self.ebLock.lock()
        defer { Self.ebLock.unlock() }
        if !initialized {
            _ = dict_init()
            initialized = true
        }
        var out: [DictInfo] = []
        var seen = Set<String>()
        let fm = FileManager.default
        for folder in folders where fm.fileExists(atPath: folder) {
            var buf = [CChar](repeating: 0, count: 1 << 20)
            let n = buf.withUnsafeMutableBufferPointer { p in
                scan_books_c(folder, p.baseAddress, Int32(p.count))
            }
            guard n >= 0 else { continue }
            let text = String(cString: buf)
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
                if parts.count == 2, !seen.contains(parts[0]) {
                    seen.insert(parts[0])
                    out.append(DictInfo(path: parts[0], title: parts[1]))
                }
            }
        }
        for mdictRoot in mdictFolders where fm.fileExists(atPath: mdictRoot) {
            var mdictBuf = [CChar](repeating: 0, count: 1 << 20)
            let mn = mdictBuf.withUnsafeMutableBufferPointer { p in
                mdict_scan_c(mdictRoot, p.baseAddress, Int32(p.count))
            }
            guard mn >= 0 else { continue }
            let text = String(cString: mdictBuf)
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
                if parts.count == 2, !seen.contains(parts[0]) {
                    seen.insert(parts[0])
                    out.append(DictInfo(path: parts[0], title: parts[1] + "（MDict）"))
                }
            }
        }
        for item in UserDict.scan(folder: UserDict.folderPath) where !seen.contains(item.path) {
            seen.insert(item.path)
            out.append(DictInfo(path: item.path, title: item.title + "（ユーザー辞書）"))
        }
        out.sort { $0.title < $1.title }
        // The same dictionary is sometimes installed twice (two folders, same title).
        // Collapse those by normalised title so hits and the reader never repeat a book.
        var seenTitles = Set<String>()
        out = out.filter { d in
            let key = d.title
                .replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "　", with: "")
                .lowercased()
            if seenTitles.contains(key) { return false }
            seenTitles.insert(key)
            return true
        }
        dicts = out
        if selected == nil || !out.contains(where: { $0.path == selected }) {
            let prefs = ["広辞苑", "大辞林", "大辞泉", "明鏡"]
            let pick = prefs.compactMap { key in out.first { $0.title.contains(key) } }.first
            selected = (pick ?? out.first)?.path
        }
        status = "\(out.count) 冊を読み込み"
    }

    private func saveFolders() {
        let defaults = UserDefaults.standard
        defaults.set(folders, forKey: "epwingFolders")
        defaults.set(mdictFolders, forKey: "mdictFolders")
    }

    private var defaultEpwingFolder: String {
        NSHomeDirectory() + "/Dictionaries/epwing"
    }

    private var defaultMDictFolder: String {
        NSHomeDirectory() + "/Dictionaries/mdict_extracted"
    }

    func addEpwingFolder() {
        guard let url = chooseFolder(startingAt: folders.last ?? defaultEpwingFolder) else { return }
        let path = url.path
        guard !folders.contains(path) else { return }
        folders.append(path)
        saveFolders()
        scan()
    }

    func addMDictFolder() {
        guard let url = chooseFolder(startingAt: mdictFolders.last ?? defaultMDictFolder) else { return }
        let path = url.path
        guard !mdictFolders.contains(path) else { return }
        mdictFolders.append(path)
        saveFolders()
        scan()
    }

    func removeEpwingFolder(_ path: String) {
        folders.removeAll { $0 == path }
        saveFolders()
        scan()
    }

    func removeMDictFolder(_ path: String) {
        mdictFolders.removeAll { $0 == path }
        saveFolders()
        scan()
    }

    func pickFolder() {
        addEpwingFolder()
    }

    func reloadSubbooks() {
        guard let path = selected else {
            subbookTitles = []
            return
        }
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "mdx" || ext == "usrdict" {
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

    nonisolated static func isKanaChar(_ ch: Character) -> Bool {
        guard let sc = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return (0x3041...0x309F).contains(sc.value) || (0x30A0...0x30FF).contains(sc.value) || sc.value == 0x30FC
    }

    nonisolated static func isKanjiChar(_ ch: Character) -> Bool {
        guard let sc = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return (0x4E00...0x9FFF).contains(sc.value) || (0x3400...0x4DBF).contains(sc.value) || sc.value == 0x3005
    }

    /// Headings that concatenate word + reading (e.g. 広辞苑「○慎莫に負えぬしんまくにおえぬ」):
    /// trailing-kana-trimmed candidates, longest first.
    nonisolated static func kanaTrimVariants(_ term: String) -> [String] {
        var out: [String] = []
        var chars = Array(term)
        while chars.count > 2 {
            guard let last = chars.last, Self.isKanaChar(last) else { break }
            chars.removeLast()
            let candidate = String(chars)
            if candidate.contains(where: { Self.isKanjiChar($0) }), !out.contains(candidate) {
                out.append(candidate)
            }
        }
        return out
    }

    /// Suspend until the search for `generation` completes, or a newer search supersedes it.
    private func awaitSearchCompletion(generation: Int) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            guard self.searchGeneration == generation else {
                continuation.resume(returning: false)
                return
            }
            cancelSearchWaiter()
            self.searchCompletionWaiter = (generation, continuation)
        }
    }

    private func finishSearchWaiter(generation: Int) {
        guard let waiter = searchCompletionWaiter, waiter.generation == generation else { return }
        searchCompletionWaiter = nil
        waiter.continuation.resume(returning: true)
    }

    private func cancelSearchWaiter() {
        guard let waiter = searchCompletionWaiter else { return }
        searchCompletionWaiter = nil
        waiter.continuation.resume(returning: false)
    }

    private func cancelJumpFallback() {
        jumpFallbackTask?.cancel()
        jumpFallbackTask = nil
        cancelSearchWaiter()
    }

    /// Jump to a related term: heading prefix search, never full-text.
    /// Some heading forms concatenate word + reading (e.g. 「○慎莫に負えぬしんまくにおえぬ」);
    /// when nothing is found, retry with trailing kana trimmed, watching `query` so that
    /// any user input aborts the fallback.
    func jumpToTerm(_ term: String) {
        cancelJumpFallback()
        searchTask?.cancel()
        method = 0
        fullText = false
        query = term
        searchTask?.cancel()
        searchNow()
        let variants = Self.kanaTrimVariants(term)
        guard !variants.isEmpty else { return }
        let firstGeneration = searchGeneration
        jumpFallbackTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var expected = term
            if self.isSearching {
                guard await self.awaitSearchCompletion(generation: firstGeneration) else { return }
            }
            guard !Task.isCancelled, self.query == expected, self.hits.isEmpty else { return }
            self.navigationExpectedQuery = expected
            self.isNavigating = true
            defer { self.isNavigating = false }
            for v in variants {
                guard !Task.isCancelled, self.query == expected, self.hits.isEmpty else { return }
                expected = v
                self.navigationExpectedQuery = v
                self.query = v
                self.searchTask?.cancel()
                self.searchNow()
                let generation = self.searchGeneration
                if self.isSearching {
                    guard await self.awaitSearchCompletion(generation: generation) else { return }
                }
                guard !Task.isCancelled, self.query == expected else { return }
                if !self.hits.isEmpty { return }
            }
            guard !Task.isCancelled, self.query == expected, self.hits.isEmpty else { return }
            self.navigationExpectedQuery = term
            self.query = term
            self.searchTask?.cancel()
            self.searchNow()
            let restoreGeneration = self.searchGeneration
            if self.isSearching {
                _ = await self.awaitSearchCompletion(generation: restoreGeneration)
            }
        }
    }

    func search() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchWork?.cancel()
        searchWork = nil
        cancelSearchWaiter()
        searchGeneration &+= 1
        let gen = searchGeneration
        guard !q.isEmpty else { setHits([]); status = ""; return }
        isSearching = true
        SearchHistoryStore.shared.record(q)
        let t0 = Date()
        if fullText {
            if searchAll {
                searchAllFullText(query: q)
                return
            }
            guard let path = selected else { setHits([]); status = ""; SearchHistoryStore.shared.setCount(0, for: q); return }
            let ext = (path as NSString).pathExtension.lowercased()
            if ext == "mdx" || ext == "usrdict" {
                setHits([])
                status = "全文検索は EPWING 辞書のみ対応です"
                SearchHistoryStore.shared.setCount(0, for: q)
                return
            }
            let title = dicts.first(where: { $0.path == path })?.title ?? ""
            let dbURL = Self.fullTextIndexURL(for: path)
            if !FileManager.default.fileExists(atPath: dbURL.path) {
                setHits([])
                status = "全文索引は未作成（ツールバーから作成）"
                SearchHistoryStore.shared.setCount(0, for: q)
                return
            }
            let dbPath = dbURL.path
            let work = Task.detached(priority: .userInitiated) {
                Self.searchFullText(dbPath: dbPath, query: q, limit: 100, title: title, bookPath: path)
            }
            searchWork = Task { @MainActor [weak self] in
                let result = await withTaskCancellationHandler {
                    await work.value
                } onCancel: {
                    work.cancel()
                }
                guard let self, !Task.isCancelled, self.searchGeneration == gen else { return }
                self.setHits(result)
                SearchHistoryStore.shared.setCount(result.count, for: q)
                let suffix = self.subbookIndex != 0 ? "全文・先頭サブブック" : "全文"
                self.status = "\(result.count) 件 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒 / \(title)（\(suffix)）"
            }
            return
        }
        if searchAll {
            let list = dicts
            guard !list.isEmpty else { setHits([]); status = ""; SearchHistoryStore.shared.setCount(0, for: q); return }
            let meth = Int32(method)
            let work = Task.detached(priority: .userInitiated) {
                Self.searchAllBooks(dicts: list, query: q, method: meth)
            }
            searchWork = Task { @MainActor [weak self] in
                let result = await withTaskCancellationHandler {
                    await work.value
                } onCancel: {
                    work.cancel()
                }
                guard let self, !Task.isCancelled, self.searchGeneration == gen else { return }
                self.setHits(result.hits)
                SearchHistoryStore.shared.setCount(result.hits.count, for: q)
                self.status = "\(result.hits.count) 件 / \(result.booksWithHits) 冊 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒"
            }
            return
        }
        guard let path = selected else { setHits([]); status = ""; SearchHistoryStore.shared.setCount(0, for: q); return }
        let title = dicts.first(where: { $0.path == path })?.title ?? ""
        let selectedExt = (path as NSString).pathExtension.lowercased()
        if selectedExt == "mdx" {
            if fullText {
                setHits([])
                status = "全文検索は EPWING 辞書のみ対応です"
                SearchHistoryStore.shared.setCount(0, for: q)
                return
            }
            let meth = Int32(method)
            let work = Task.detached(priority: .userInitiated) {
                Self.searchMDictFile(path: path, query: q, method: meth, limit: 30, title: title)
            }
            searchWork = Task { @MainActor [weak self] in
                let result = await withTaskCancellationHandler {
                    await work.value
                } onCancel: {
                    work.cancel()
                }
                guard let self, !Task.isCancelled, self.searchGeneration == gen else { return }
                self.setHits(result)
                SearchHistoryStore.shared.setCount(result.count, for: q)
                self.status = "\(result.count) 件 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒 / \(title)"
            }
            return
        }
        if selectedExt == "usrdict" {
            let meth = Int32(method)
            let work = Task.detached(priority: .userInitiated) {
                UserDict.search(path: path, query: q, method: meth, limit: 30, title: title)
            }
            searchWork = Task { @MainActor [weak self] in
                let result = await withTaskCancellationHandler {
                    await work.value
                } onCancel: {
                    work.cancel()
                }
                guard let self, !Task.isCancelled, self.searchGeneration == gen else { return }
                self.setHits(result)
                SearchHistoryStore.shared.setCount(result.count, for: q)
                self.status = "\(result.count) 件 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒 / \(title)"
            }
            return
        }
        Self.ebLock.lock()
        defer { Self.ebLock.unlock() }
        guard let h = BookHandleCache.shared.get(path) else { setHits([]); status = "開けません: \(path)"; SearchHistoryStore.shared.setCount(0, for: q); return }
        guard book_select(h, Int32(subbookIndex)) == 0 else { setHits([]); SearchHistoryStore.shared.setCount(0, for: q); return }
        let methods: [Int32] = method == 5 ? Self.autoMethods : [Int32(method)]
        var out: [Hit] = []
        var seenHeadings = Set<String>()
        searchLoop: for m in methods {
            var n = book_search(h, m, q, 30)
            if n <= 0 {
                for v in Self.queryVariants(q).dropFirst() {
                    n = book_search(h, m, v, 30)
                    if n > 0 { break }
                }
            }
            guard n > 0 else { continue }
            for i in 0..<Int(n) {
                if out.count >= 30 { break searchLoop }
                var hb = [CChar](repeating: 0, count: 2048)
                hb.withUnsafeMutableBufferPointer { p in
                    _ = book_hit_heading(h, Int32(i), p.baseAddress, Int32(p.count))
                }
                var tb = [CChar](repeating: 0, count: 65536)
                tb.withUnsafeMutableBufferPointer { p in
                    _ = book_hit_text(h, Int32(i), p.baseAddress, Int32(p.count))
                }
                let heading = Self.stripGaijiMarkers(String(cString: hb))
                if method == 5 && !seenHeadings.insert(heading).inserted { continue }
                let raw = Self.stripLeadingHeading(String(cString: tb), heading: heading)
                let body = Self.expandStubBody(raw, heading: heading, bookPath: path)
                out.append(Hit(heading: heading,
                               segments: Self.segments(from: body, book: h, gaiji: GaijiMaps.narrow(forTitle: title), wideGaiji: GaijiMaps.wide(forTitle: title), cacheKey: title),
                               dictTitle: title,
                               fromBody: m == 4))
            }
        }
        setHits(out)
        SearchHistoryStore.shared.setCount(out.count, for: q)
        let subbookSuffix: String
        if subbookIndex != 0, subbookTitles.indices.contains(subbookIndex) {
            subbookSuffix = "（\(subbookTitles[subbookIndex])）"
        } else {
            subbookSuffix = ""
        }
        status = "\(out.count) 件 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒 / \(title)\(subbookSuffix)"
    }

    /// Full-text search across every EPWING dictionary with an existing index.
    private func searchAllFullText(query q: String) {
        let gen = searchGeneration
        let t0 = Date()
        let indexed = dicts.filter {
            $0.kind == .epwing && FileManager.default.fileExists(atPath: Self.fullTextIndexURL(for: $0.path).path)
        }
        guard !dicts.isEmpty else {
            setHits([])
            status = "全文索引がありません（設定 → 検索 から作成）"
            SearchHistoryStore.shared.setCount(0, for: q)
            return
        }
        let allDicts = dicts
        let work = Task.detached(priority: .userInitiated) { () -> AllSearchResult in
            var ftHits: [Hit] = []
            var headingHits: [Hit] = []
            if !indexed.isEmpty {
                ftHits = Self.searchAllFullTextSync(dicts: indexed, query: q).hits
            }
            // Heading search scans ALL subbooks, so it recovers headings that live only in
            // subbook 1+ of indexed books (the FTS index covers subbook 0 only), as well as
            // MDict / unindexed dictionaries. Merged after the FT hits.
            if ftHits.count < 300 {
                headingHits = Self.searchAllBooks(dicts: allDicts, query: q, method: 0).hits
            }
            return Self.mergeFullTextHeadingHits(ft: ftHits, heading: headingHits, budget: 300)
        }
        searchWork?.cancel()
        searchWork = Task { @MainActor [weak self] in
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self, !Task.isCancelled, self.searchGeneration == gen else { return }
            self.setHits(result.hits)
            SearchHistoryStore.shared.setCount(result.hits.count, for: q)
            self.status = "\(result.hits.count) 件 / \(result.booksWithHits) 冊 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒（全文）"
        }
    }

    /// Merge FT hits with all-subbook heading hits, capped at `budget` total.
    /// FT hits keep their front positions; heading hits follow, skipping any entry already
    /// found under the same (dictTitle, normalizedHeading) key. `booksWithHits` counts the
    /// distinct dictionary titles in the final merged list.
    nonisolated static func mergeFullTextHeadingHits(ft: [Hit], heading: [Hit], budget: Int) -> AllSearchResult {
        var out: [Hit] = []
        out.reserveCapacity(min(budget, ft.count + heading.count))
        var seen = Set<String>()
        func key(_ hit: Hit) -> String {
            hit.dictTitle + "\u{0}" + NoteWriter.normalizedHeading(hit.heading)
        }
        for hit in ft {
            guard out.count < budget else { break }
            out.append(hit)
            seen.insert(key(hit))
        }
        for hit in heading {
            guard out.count < budget else { break }
            if seen.insert(key(hit)).inserted {
                out.append(hit)
            }
        }
        return AllSearchResult(hits: out, booksWithHits: Set(out.map(\.dictTitle)).count)
    }

    /// Search all candidate dictionaries' full-text indexes (8 hits/book, 300 total).
    nonisolated static func searchAllFullTextSync(dicts: [DictInfo], query q: String) -> AllSearchResult {
        let maxTotal = 300
        let perBook: Int32 = 8
        var out: [Hit] = []
        var booksWithHits = 0
        for d in dicts {
            if Task.isCancelled { break }
            if out.count >= maxTotal { break }
            let dbPath = fullTextIndexURL(for: d.path).path
            let hits = searchFullText(dbPath: dbPath, query: q, limit: perBook, title: d.title, bookPath: d.path)
            if !hits.isEmpty {
                out.append(contentsOf: hits.prefix(maxTotal - out.count))
                booksWithHits += 1
            }
        }
        return AllSearchResult(hits: out, booksWithHits: booksWithHits)
    }

    /// Build full-text indexes for every EPWING dictionary that doesn't have one yet.
    func buildFullTextIndexesForAll() {
        guard !ftBatchActive, !ftBatchSettling else { return }
        let pending: [(path: String, title: String, dbPath: String)] = dicts
            .filter { $0.kind == .epwing }
            .compactMap { d in
                let url = Self.fullTextIndexURL(for: d.path)
                guard !FileManager.default.fileExists(atPath: url.path) else { return nil }
                return (d.path, d.title, url.path)
            }
        ftBatchDone = 0
        ftBatchTotal = pending.count
        ftBatchCurrent = ""
        ftBatchSummary = ""
        guard let first = pending.first else {
            ftBatchActive = false
            status = "全文索引を作成: 0 件"
            ftBatchSummary = "0 件作成（すべて作成済み）"
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: first.dbPath).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            status = "索引の作成に失敗: \(error.localizedDescription)"
            ftBatchSummary = "失敗: \(error.localizedDescription)"
            return
        }
        ftBatchGeneration &+= 1
        let generation = ftBatchGeneration
        ftBatchSettling = false
        ftBatchActive = true
        status = "全文索引を作成中…"
        let progress = FTBatchProgress()
        ftBatchProgress = progress
        let jobs = pending
        Task.detached(priority: .userInitiated) {
            var built = 0
            var failures: [String] = []
            var stopped = false
            for (i, item) in jobs.enumerated() {
                if progress.cancelled { stopped = true; break }
                progress.set(done: i, current: item.title)
                switch Self.buildFullTextIndexSync(bookPath: item.path, dbPath: item.dbPath) {
                case .success:
                    built += 1
                case .failure(let message):
                    failures.append("\(item.title): \(message)")
                }
                progress.set(done: i + 1, current: item.title)
            }
            progress.finish(built: built, failures: failures, stopped: stopped)
        }
        let gen = generation
        Task { @MainActor [weak self] in
            while true {
                guard let self, self.ftBatchGeneration == gen else { return }
                let snap = progress.snapshot
                self.ftBatchDone = snap.done
                self.ftBatchCurrent = snap.current
                if snap.finished { break }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            let snap = progress.snapshot
            guard let self, self.ftBatchGeneration == gen else { return }
            self.ftBatchActive = false
            self.ftBatchSettling = false
            self.ftBatchCurrent = ""
            self.ftBatchProgress = nil
            if snap.stopped {
                self.status = "全文索引を作成: \(snap.built) 件（中止）"
                self.ftBatchSummary = "\(snap.built) 件作成（中止）"
            } else if snap.failures.isEmpty {
                self.status = "全文索引を作成: \(snap.built) 件"
                self.ftBatchSummary = "\(snap.built) 件作成"
            } else {
                self.status = "全文索引を作成: \(snap.built) 件（失敗 \(snap.failures.count) 件）"
                self.ftBatchSummary = "\(snap.built) 件作成（失敗 \(snap.failures.count) 件）"
            }
        }
    }

    func cancelFullTextBatch() {
        guard ftBatchActive, let progress = ftBatchProgress else { return }
        progress.cancel()
        ftBatchSettling = true
        status = "全文索引を作成: 中止しています…"
    }

    /// Build the selected dictionary's full-text index off the main thread.
    func buildFullTextIndex() {
        guard !isIndexing, let path = selected, !ftBuildInFlight.contains(path) else { return }
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "mdx" || ext == "usrdict" {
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
        ftBuildInFlight.insert(path)
        status = "索引を作成中…"
        let dbPath = dbURL.path
        let bookPath = path
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Self.buildFullTextIndexSync(bookPath: bookPath, dbPath: dbPath)
            }.value
            guard let self else { return }
            self.ftBuildInFlight.remove(bookPath)
            self.isIndexing = false
            guard self.selected == bookPath else { return }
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

    /// ~/Library/Application Support/Quirel/ft/<16-hex FNV-1a hash>.sqlite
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
            .appendingPathComponent("Quirel", isDirectory: true)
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
    /// Drop `[[G:...]]` / `[[I:...]]` markers and unwrap `[[R:...]]` (recursively), keeping only text.
    /// Single pass: reference-heavy entries (e.g. 新辞林の漢字項目) carry 1000+ markers.
    nonisolated static func plainFromMarkers(_ text: String) -> String {
        var out = ""
        var i = text.startIndex
        var runStart = i
        let end = text.endIndex
        while i < end {
            if text[i] == "[" {
                let rest = text[i...]
                if rest.hasPrefix("[[G:") || rest.hasPrefix("[[I:") {
                    let contentStart = text.index(i, offsetBy: 4)
                    if let close = text.range(of: "]]", range: contentStart..<end)?.lowerBound {
                        if runStart < i { out += text[runStart..<i] }
                        i = text.index(close, offsetBy: 2)
                        runStart = i
                        continue
                    }
                } else if rest.hasPrefix("[[R:") {
                    let contentStart = text.index(i, offsetBy: 4)
                    if let close = markerCloseIndex(text, from: contentStart) {
                        if runStart < i { out += text[runStart..<i] }
                        out += plainFromMarkers(String(text[contentStart..<close]))
                        i = text.index(close, offsetBy: 2)
                        runStart = i
                        continue
                    }
                }
            }
            i = text.index(after: i)
        }
        if runStart < end { out += text[runStart..<end] }
        return stripSMC(out)
    }

    /// Remove 研究社 EPWING reference wrappers 「ＳＭＣ：Ｅ…ＳＭＣ：Ｓ」 (keep the inner headword).
    nonisolated static func stripSMC(_ text: String) -> String {
        guard text.contains("ＳＭＣ") || text.contains("SMC:") else { return text }
        var t = text
        for token in ["ＳＭＣ：Ｅ", "ＳＭＣ：Ｓ", "ＳＭＣ:E", "ＳＭＣ:S", "SMC:E", "SMC:S"] {
            t = t.replacingOccurrences(of: token, with: "")
        }
        return t
    }

    /// Convert an MDict body string containing `[[I:<src>]]` markers into text and image segments.
    nonisolated static func mdictSegments(body: String, mdxPath: String) -> [Segment] {
        var out: [Segment] = []
        var rest = body[...]
        var imageCount = 0
        while true {
            guard let start = rest.range(of: "[[I:") else {
                if rest.startIndex < rest.endIndex {
                    out.append(.text(String(rest)))
                }
                break
            }
            if start.lowerBound > rest.startIndex {
                out.append(.text(String(rest[rest.startIndex..<start.lowerBound])))
            }
            let afterOpen = start.upperBound
            guard let close = rest[afterOpen...].range(of: "]]") else {
                // Unterminated marker: drop the remainder as a marker.
                break
            }
            let src = String(rest[afterOpen..<close.lowerBound])
            if imageCount < 12 {
                var buf = [CChar](repeating: 0, count: 8 << 20)
                let n = mdxPath.withCString { mdxC in
                    src.withCString { srcC in
                        buf.withUnsafeMutableBufferPointer { p in
                            mdict_resource_c(mdxC, srcC, p.baseAddress, Int32(p.count))
                        }
                    }
                }
                if n > 0 {
                    out.append(.image(Data(bytes: buf, count: Int(n))))
                    imageCount += 1
                }
            }
            rest = rest[rest.index(close.upperBound, offsetBy: 0)...]
        }
        return out
    }

    nonisolated static func searchFullText(dbPath: String, query: String, limit: Int32, title: String, bookPath: String) -> [Hit] {
        var buf = [CChar](repeating: 0, count: 4 << 20)
        let n = buf.withUnsafeMutableBufferPointer { p in
            ft_search_c(dbPath, query, limit, p.baseAddress, Int32(p.count))
        }
        guard n > 0 else { return [] }
        let text = String(cString: buf)
        ebLock.lock()
        defer { ebLock.unlock() }
        guard let h = BookHandleCache.shared.get(bookPath) else { return [] }
        _ = book_select(h, 0)
        var out: [Hit] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { continue }
            let heading = stripGaijiMarkers(parts[0])
            var segs = segments(from: parts[1], book: h, gaiji: GaijiMaps.narrow(forTitle: title), cacheKey: title)
            if let first = segs.first, case .text(let t) = first,
               t.trimmingCharacters(in: .whitespacesAndNewlines) == heading {
                segs.removeFirst()
            }
            out.append(Hit(
                heading: heading,
                segments: segs,
                dictTitle: title
            ))
        }
        return out
    }

    nonisolated static func searchMDictFile(path: String, query: String, method: Int32, limit: Int32, title: String) -> [Hit] {
        let primary = searchMDictFileOnce(path: path, query: query, method: method, limit: limit, title: title)
        if !primary.isEmpty { return primary }
        for v in queryVariants(query).dropFirst() {
            let r = searchMDictFileOnce(path: path, query: v, method: method, limit: limit, title: title)
            if !r.isEmpty { return r }
        }
        return primary
    }

    nonisolated private static func searchMDictFileOnce(path: String, query: String, method: Int32, limit: Int32, title: String) -> [Hit] {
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
            out.append(Hit(heading: parts[0], segments: mdictSegments(body: parts[1], mdxPath: path), dictTitle: title))
        }
        return out
    }

    nonisolated static func searchAllBooks(dicts: [DictInfo], query q: String, method: Int32, retryVariants: Bool = true) -> AllSearchResult {
        let primary = searchAllBooksPass(dicts: dicts, query: q, method: method, retryVariants: retryVariants)
        if !primary.hits.isEmpty { return primary }
        // Last resort for auto mode: FTS heading → kana reading → EPWING lookup.
        if method == 5 {
            let bridge = headingBridgeHits(dicts: dicts, query: q)
            if !bridge.isEmpty { return AllSearchResult(hits: bridge, booksWithHits: Set(bridge.map(\.dictTitle)).count) }
        }
        return primary
    }

    /// Leading kana reading of a heading: 「あいあいがさ【相合傘で行く】（和英）」→ あいあいがさ.
    nonisolated static func readingPrefix(of heading: String) -> String {
        let cut = heading.firstIndex(where: { "【（(　 ".contains($0) }) ?? heading.endIndex
        let s = String(heading[..<cut]).trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return "" }
        let kanaOnly = s.unicodeScalars.allSatisfy { sc in
            (0x3041...0x309F).contains(sc.value) || (0x30A0...0x30FF).contains(sc.value)
                || sc.value == 0x30FC || sc.value == 0x30FB
        }
        return kanaOnly ? s : ""
    }

    /// Fallback when the book's EPWING word index has no key for the kanji form (e.g. 大辞林 和英
    /// indexes 「相合傘で行く」 only under 「相合傘」/「あいあいがさ」): look the heading up in our
    /// full-text index, take its kana reading, and re-query the book by that reading.
    nonisolated static func headingBridgeHits(dicts: [DictInfo], query q: String) -> [Hit] {
        var out: [Hit] = []
        var buf = [CChar](repeating: 0, count: 1 << 16)
        for d in dicts {
            if Task.isCancelled { break }
            if d.kind != .epwing { continue }
            let dbPath = fullTextIndexURL(for: d.path).path
            guard FileManager.default.fileExists(atPath: dbPath) else { continue }
            let n = buf.withUnsafeMutableBufferPointer { p in
                ft_heading_search_c(dbPath, q, 8, p.baseAddress, Int32(p.count))
            }
            guard n > 0 else { continue }
            let lines = String(cString: buf).split(separator: "\n").map(String.init)
            for rawHeading in lines {
                let target = stripGaijiMarkers(rawHeading)
                let reading = readingPrefix(of: target)
                guard !reading.isEmpty else { continue }
                ebLock.lock()
                defer { ebLock.unlock() }
                guard let h = BookHandleCache.shared.get(d.path) else { continue }
                _ = book_select(h, 0)
                let hits = book_search(h, 0, reading, 24)
                guard hits > 0 else { continue }
                for i in 0..<Int(hits) {
                    var hb = [CChar](repeating: 0, count: 2048)
                    hb.withUnsafeMutableBufferPointer { p in
                        _ = book_hit_heading(h, Int32(i), p.baseAddress, Int32(p.count))
                    }
                    let heading = stripGaijiMarkers(String(cString: hb))
                    guard heading == target else { continue }
                    var tb = [CChar](repeating: 0, count: 65536)
                    tb.withUnsafeMutableBufferPointer { p in
                        _ = book_hit_text(h, Int32(i), p.baseAddress, Int32(p.count))
                    }
                    let rawBody = stripLeadingHeading(String(cString: tb), heading: heading)
                    let body = expandStubBody(rawBody, heading: heading, bookPath: d.path)
                    out.append(Hit(heading: heading,
                                   segments: segments(from: body, book: h, gaiji: GaijiMaps.narrow(forTitle: d.title), wideGaiji: GaijiMaps.wide(forTitle: d.title), cacheKey: d.title),
                                   dictTitle: d.title))
                }
            }
            if out.count >= 60 { break }
        }
        return out
    }

    nonisolated private static func searchAllBooksPass(dicts: [DictInfo], query q: String, method: Int32, retryVariants: Bool = true) -> AllSearchResult {
        let maxTotal = 600
        let perBook = 60
        let bookQueries = retryVariants ? Self.queryVariants(q) : [q]
        var out: [Hit] = []
        var booksWithHits = 0
        for d in dicts {
            if Task.isCancelled { break }
            if out.count >= maxTotal { break }
            if d.kind == .userDict {
                let limit = min(perBook, maxTotal - out.count)
                var hits: [Hit] = []
                for v in bookQueries {
                    hits = UserDict.search(path: d.path, query: v, method: method, limit: limit, title: d.title)
                    if !hits.isEmpty { break }
                }
                if !hits.isEmpty {
                    out.append(contentsOf: hits.prefix(maxTotal - out.count))
                    booksWithHits += 1
                }
                continue
            }
            if d.kind == .mdict {
                let limit = min(perBook, maxTotal - out.count)
                var hits: [Hit] = []
                for v in bookQueries {
                    hits = Self.searchMDictFileOnce(path: d.path, query: v, method: method, limit: Int32(limit), title: d.title)
                    if !hits.isEmpty { break }
                }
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
                guard let h = BookHandleCache.shared.get(d.path) else { continue }
                let subCount = max(Int(book_subbook_count(h)), 1)
                for (queryIndex, query) in bookQueries.enumerated() {
                    if Task.isCancelled { break }
                    if queryIndex > 0 && (added > 0 || out.count >= maxTotal) { break }
                    for sb in 0..<subCount {
                        if Task.isCancelled { break }
                        if added >= perBook || out.count >= maxTotal { break }
                        guard book_select(h, Int32(sb)) == 0 else { continue }
                        let limit = min(perBook - added, maxTotal - out.count)
                        guard limit > 0 else { break }
                        let methods: [Int32] = method == 5 ? Self.autoMethods : [method]
                        var seenHeads = Set<String>()
                        let dictTitle: String
                        if sb == 0 {
                            dictTitle = d.title
                        } else {
                            var sbBuf = [CChar](repeating: 0, count: 512)
                            let rc = sbBuf.withUnsafeMutableBufferPointer { p in
                                book_subbook_title(h, Int32(sb), p.baseAddress, Int32(p.count))
                            }
                            let sbTitle = rc == 0 ? String(cString: sbBuf) : ""
                            dictTitle = sbTitle.isEmpty ? "\(d.title)（サブブック\(sb + 1)）" : "\(d.title)（\(sbTitle)）"
                        }
                        hitsLoop: for m in methods {
                            if Task.isCancelled { break hitsLoop }
                            let n = book_search(h, m, query, Int32(limit))
                            guard n > 0 else { continue }
                            for i in 0..<Int(n) {
                                if Task.isCancelled || out.count >= maxTotal || added >= perBook { break hitsLoop }
                                var hb = [CChar](repeating: 0, count: 2048)
                                hb.withUnsafeMutableBufferPointer { p in
                                    _ = book_hit_heading(h, Int32(i), p.baseAddress, Int32(p.count))
                                }
                                var tb = [CChar](repeating: 0, count: 65536)
                                tb.withUnsafeMutableBufferPointer { p in
                                    _ = book_hit_text(h, Int32(i), p.baseAddress, Int32(p.count))
                                }
                                let heading = Self.stripGaijiMarkers(String(cString: hb))
                                if method == 5 && !seenHeads.insert(heading).inserted { continue }
                                let rawBody = Self.stripLeadingHeading(String(cString: tb), heading: heading)
                                let body = Self.expandStubBody(rawBody, heading: heading, bookPath: d.path)
                                out.append(Hit(heading: heading,
                                               segments: Self.segments(from: body, book: h, gaiji: GaijiMaps.narrow(forTitle: dictTitle), wideGaiji: GaijiMaps.wide(forTitle: dictTitle), cacheKey: dictTitle),
                                               dictTitle: dictTitle,
                                               fromBody: m == 4))
                                added += 1
                            }
                        }
                    }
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
            let result = searchAllBooks(dicts: dicts, query: prefix, method: 0, retryVariants: false)
            for hit in result.hits.prefix(200) {
                let h = hit.heading
                if h == q || seen.contains(h) { continue }
                seen.insert(h)
                // Levenshtein distance can never be <= 2 when lengths differ by more than 2.
                if abs(h.count - q.count) > 2 { continue }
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

    /// Some dictionaries (ジーニアス和英) index a bare 「◇見出し」 stub as a heading hit while the
    /// real text lives inside another block. Expand it via the dictionary's own full-text index.
    nonisolated static func expandStubBody(_ body: String, heading: String, bookPath: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("◇"), !trimmed.contains("\n") else { return body }
        let word = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, word == heading || heading.contains(word) || word.contains(heading) else { return body }
        var buf = [CChar](repeating: 0, count: 1 << 14)
        let n = buf.withUnsafeMutableBufferPointer { p in
            ft_marker_segment_c(fullTextIndexURL(for: bookPath).path, trimmed, p.baseAddress, Int32(p.count))
        }
        guard n > 0 else { return body }
        let seg = String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
        return seg.isEmpty ? body : seg
    }

    /// Legacy Substring-based close finder (kept for tests); scanning is linear per call but callers
    /// inside loops should use `markerCloseIndex` with a single pass instead.
    nonisolated static func markerClose(_ s: Substring, from: Substring.Index) -> Substring.Index? {
        var idx = from
        var depth = 1
        while idx < s.endIndex {
            if s[idx] == "[", s.index(after: idx) < s.endIndex, s[s.index(after: idx)] == "[" {
                depth += 1
                idx = s.index(idx, offsetBy: 2)
                continue
            }
            if s[idx] == "]", s.index(after: idx) < s.endIndex, s[s.index(after: idx)] == "]" {
                depth -= 1
                if depth == 0 { return idx }
                idx = s.index(idx, offsetBy: 2)
                continue
            }
            idx = s.index(after: idx)
        }
        return nil
    }

    /// Index of the first `]` of the `]]` closing an open marker whose content starts at `from`
    /// (nested `[[...]]` pairs are skipped). Linear in the marker span.
    nonisolated static func markerCloseIndex(_ text: String, from: String.Index) -> String.Index? {
        var idx = from
        var depth = 1
        let end = text.endIndex
        while idx < end {
            let c = text[idx]
            if c == "[" {
                let n = text.index(after: idx)
                if n < end, text[n] == "[" {
                    depth += 1
                    idx = text.index(after: n)
                    continue
                }
            } else if c == "]" {
                let n = text.index(after: idx)
                if n < end, text[n] == "]" {
                    depth -= 1
                    if depth == 0 { return idx }
                    idx = text.index(after: n)
                    continue
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    /// Split libeb text into plain text, references, and gaiji images.
    /// Markers: [[G:<wide>:<code>]] and [[R:...]]. Single pass over the text.
    nonisolated static func segments(from text: String, book: UnsafeMutableRawPointer, gaiji: [Int: String]? = nil, wideGaiji: [Int: String]? = nil, cacheKey: String = "") -> [Segment] {
        var out: [Segment] = []
        var i = text.startIndex
        var runStart = i
        let end = text.endIndex
        while i < end {
            if text[i] == "[" {
                let rest = text[i...]
                if rest.hasPrefix("[[G:") || rest.hasPrefix("[[R:") {
                    let isG = rest.hasPrefix("[[G:")
                    let contentStart = text.index(i, offsetBy: 4)
                    let closeOpt = isG
                        ? text.range(of: "]]", range: contentStart..<end)?.lowerBound
                        : markerCloseIndex(text, from: contentStart)
                    guard let close = closeOpt else { break }   // unclosed: leave the rest as text
                    if runStart < i { out.append(.text(String(text[runStart..<i]))) }
                    let payload = text[contentStart..<close]
                    if isG {
                        let parts = payload.split(separator: ":")
                        if parts.count == 2, let wide = Int32(parts[0]), let code = Int32(parts[1]) {
                            if wide == 0, let gaiji, let mapped = gaiji[Int(code)] {
                                out.append(.text(mapped))
                            } else if wide == 1, let wideGaiji, let mapped = wideGaiji[Int(code)] {
                                out.append(.text(mapped))
                            } else {
                                let key = "\(cacheKey)|\(wide)|\(code)"
                                if !cacheKey.isEmpty, let cached = GaijiCache.shared.data(key: key) {
                                    out.append(.image(cached))
                                } else {
                                    var buf = [CChar](repeating: 0, count: 32768)
                                    let n = buf.withUnsafeMutableBufferPointer { p in
                                        gaiji_png(book, wide, code, p.baseAddress, Int32(p.count))
                                    }
                                    if n > 0 {
                                        let png = Data(bytes: buf, count: Int(n))
                                        if !cacheKey.isEmpty { GaijiCache.shared.store(key: key, png) }
                                        out.append(.image(png))
                                    }
                                }
                            }
                        }
                    } else {
                        out.append(.ref(plainFromMarkers(String(payload))))
                    }
                    i = text.index(close, offsetBy: 2)
                    runStart = i
                    continue
                }
            }
            i = text.index(after: i)
        }
        if runStart < end { out.append(.text(String(text[runStart..<end]))) }
        return out
    }
}
