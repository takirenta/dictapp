import SwiftUI
import AppKit
import CEBP

enum Segment: Sendable {
    case text(String)
    case image(Data)
}

struct Hit: Identifiable, Sendable {
    let id = UUID()
    let heading: String
    let segments: [Segment]
    let dictTitle: String
}

struct DictInfo: Identifiable, Hashable, Sendable {
    let id = UUID()
    let path: String
    let title: String
}

struct AllSearchResult: Sendable {
    let hits: [Hit]
    let booksWithHits: Int
}

enum FullTextBuildResult: Sendable {
    case success(Int)
    case failure(String)
}

@MainActor
final class SearchHistoryStore: ObservableObject {
    static let shared = SearchHistoryStore()

    @Published private(set) var queries: [String] = []

    private let storageKey = "searchHistory"
    private let maxCount = 50

    init() {
        load()
    }

    func record(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        guard queries.first != q else { return }
        queries.removeAll { $0 == q }
        queries.insert(q, at: 0)
        if queries.count > maxCount {
            queries.removeLast(queries.count - maxCount)
        }
        save()
    }

    func clear() {
        guard !queries.isEmpty else { return }
        queries = []
        save()
    }

    private func load() {
        guard let json = UserDefaults.standard.string(forKey: storageKey),
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            queries = []
            return
        }
        queries = Array(decoded.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.prefix(maxCount))
    }

    private func save() {
        if let data = try? JSONEncoder().encode(queries),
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
    @Published var searchAll = false {
        didSet { scheduleSearch() }
    }
    @Published var fullText = false {
        didSet { scheduleSearch() }
    }
    @Published var dicts: [DictInfo] = []
    @Published var selected: String? = nil
    @Published var hits: [Hit] = []
    @Published var status = ""
    @Published var isIndexing = false
    @Published var folder = NSHomeDirectory() + "/Dictionaries/epwing"

    private var initialized = false
    private var searchTask: Task<Void, Never>?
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
        if n < 0 { return }
        let text = String(cString: buf)
        var out: [DictInfo] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                out.append(DictInfo(path: parts[0], title: parts[1]))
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
            guard let path = selected else { hits = []; status = ""; return }
            let title = dicts.first(where: { $0.path == path })?.title ?? ""
            let dbURL = Self.fullTextIndexURL(for: path)
            if !FileManager.default.fileExists(atPath: dbURL.path) {
                hits = []
                status = "全文索引は未作成（ツールバーから作成）"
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
                self.status = "\(result.count) 件 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒 / \(title)（全文）"
            }
            return
        }
        if searchAll {
            let list = dicts
            guard !list.isEmpty else { hits = []; status = ""; return }
            let meth = Int32(method)
            let work = Task.detached(priority: .userInitiated) {
                Self.searchAllBooks(dicts: list, query: q, method: meth)
            }
            Task { @MainActor [weak self] in
                let result = await work.value
                guard let self, self.searchGeneration == gen else { return }
                self.hits = result.hits
                self.status = "\(result.hits.count) 件 / \(result.booksWithHits) 冊 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒"
            }
            return
        }
        guard let path = selected else { hits = []; status = ""; return }
        let title = dicts.first(where: { $0.path == path })?.title ?? ""
        guard let h = book_open(path) else { hits = []; status = "開けません: \(path)"; return }
        defer { book_close(h) }
        guard book_select(h, 0) == 0 else { hits = []; return }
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
                out.append(Hit(heading: String(cString: hb),
                               segments: Self.segments(from: String(cString: tb), book: h),
                               dictTitle: title))
            }
        }
        hits = out
        status = "\(out.count) 件 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒 / \(title)"
    }

    /// Build the selected dictionary's full-text index off the main thread.
    func buildFullTextIndex() {
        guard !isIndexing, let path = selected else { return }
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

    /// Strip [[G:<wide>:<code>]] gaiji markers from full-text body text.
    nonisolated static func stripGaijiMarkers(_ text: String) -> String {
        var out = ""
        var rest = text[...]
        while let start = rest.range(of: "[[G:"),
              let end = rest[start.upperBound...].range(of: "]]") {
            out += rest[rest.startIndex..<start.lowerBound]
            rest = rest[end.upperBound...]
        }
        out += rest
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
            out.append(Hit(
                heading: parts[0],
                segments: [.text(stripGaijiMarkers(parts[1]))],
                dictTitle: title
            ))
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
            guard let h = book_open(d.path) else { continue }
            defer { book_close(h) }
            guard book_select(h, 0) == 0 else { continue }
            let limit = min(perBook, maxTotal - out.count)
            let n = book_search(h, method, q, Int32(limit))
            guard n > 0 else { continue }
            var added = 0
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
                out.append(Hit(heading: String(cString: hb),
                               segments: Self.segments(from: String(cString: tb), book: h),
                               dictTitle: d.title))
                added += 1
            }
            if added > 0 { booksWithHits += 1 }
        }
        return AllSearchResult(hits: out, booksWithHits: booksWithHits)
    }

    /// Split libeb text into plain text and gaiji images (markers: [[G:<wide>:<code>]]).
    nonisolated static func segments(from text: String, book: UnsafeMutableRawPointer) -> [Segment] {
        var out: [Segment] = []
        var rest = text[...]
        while let start = rest.range(of: "[[G:"),
              let end = rest[start.upperBound...].range(of: "]]") {
            if start.lowerBound > rest.startIndex {
                out.append(.text(String(rest[rest.startIndex..<start.lowerBound])))
            }
            let payload = rest[start.upperBound..<end.lowerBound]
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
            rest = rest[end.upperBound...]
        }
        if rest.startIndex < rest.endIndex {
            out.append(.text(String(rest)))
        }
        return out
    }
}

@main
struct DictApp: App {
    var body: some Scene {
        WindowGroup("DictApp") {
            ContentView()
        }
        .defaultSize(width: 1000, height: 660)

        Settings {
            SettingsView()
        }
    }
}

struct SettingsView: View {
    @AppStorage("fontSize") private var fontSize: Double = 14
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("paper") private var paper = "default"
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
            }
            Section("検索履歴") {
                if history.queries.isEmpty {
                    Text("履歴はありません")
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(history.queries, id: \.self) { q in
                                Text(q)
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
                .disabled(history.queries.isEmpty)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440, height: 420)
    }
}

private func renderedText(_ segments: [Segment]) -> Text {
    var t = Text("")
    for s in segments {
        switch s {
        case .text(let str):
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

struct ContentView: View {
    @StateObject private var model = DictModel()
    @StateObject private var history = SearchHistoryStore.shared
    @State private var filter = ""
    @AppStorage("fontSize") private var fontSize: Double = 14
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("paper") private var paper = "default"

    private var preferredScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    private var paperBackground: Color {
        switch paper {
        case "sepia":
            return Color(red: 247 / 255, green: 241 / 255, blue: 227 / 255)
        case "dark":
            return Color(red: 0.07, green: 0.07, blue: 0.08)
        default:
            return Color(nsColor: .windowBackgroundColor)
        }
    }

    private var paperText: Color {
        switch paper {
        case "sepia":
            return Color(red: 0.16, green: 0.13, blue: 0.09)
        case "dark":
            return Color(red: 0.92, green: 0.92, blue: 0.90)
        default:
            return .primary
        }
    }

    private var paperMuted: Color {
        switch paper {
        case "sepia":
            return Color(red: 0.42, green: 0.35, blue: 0.24)
        case "dark":
            return Color(red: 0.68, green: 0.68, blue: 0.66)
        default:
            return Color.primary.opacity(0.65)
        }
    }

    private var filteredDicts: [DictInfo] {
        let q = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return model.dicts }
        return model.dicts.filter {
            $0.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) != nil
        }
    }

    private var groupedHits: [(title: String, hits: [Hit])] {
        var order: [String] = []
        var map: [String: [Hit]] = [:]
        for hit in model.hits {
            if map[hit.dictTitle] == nil { order.append(hit.dictTitle) }
            map[hit.dictTitle, default: []].append(hit)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    @ViewBuilder
    private func hitRow(_ hit: Hit) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(hit.heading)
                .font(.system(size: fontSize + 2, weight: .semibold))
                .foregroundStyle(paperText)
            renderedText(hit.segments)
                .font(.system(size: fontSize))
                .foregroundStyle(paperText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Divider()
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                TextField("辞書を絞り込み", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .padding(8)
                List(filteredDicts, id: \.path, selection: $model.selected) { d in
                    Text(d.title).lineLimit(1)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
            .toolbar {
                Button {
                    model.pickFolder()
                } label: {
                    Label("フォルダを追加", systemImage: "folder.badge.plus")
                }
            }
        } detail: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("辞書を検索", text: $model.query)
                        .textFieldStyle(.plain)
                        .onSubmit { model.searchNow() }
                    Picker("検索方法", selection: $model.method) {
                        Text("前方一致").tag(0)
                        Text("後方一致").tag(1)
                        Text("完全一致").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                    Toggle("全辞書", isOn: $model.searchAll)
                        .toggleStyle(.checkbox)
                        .disabled(model.fullText)
                    Toggle("全文", isOn: $model.fullText)
                        .toggleStyle(.checkbox)
                    Menu {
                        ForEach(Array(history.queries.prefix(12)), id: \.self) { q in
                            Button(q) {
                                model.setQueryAndSearch(q)
                            }
                        }
                        Divider()
                        Button("履歴を消去") {
                            history.clear()
                        }
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .opacity(history.queries.isEmpty ? 0.35 : 1)
                    .disabled(history.queries.isEmpty)
                    .help("検索履歴")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                Text(model.status)
                    .font(.system(size: max(11, fontSize - 2)))
                    .foregroundStyle(paperMuted)
                Divider()

                if !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.hits.isEmpty {
                    Text("該当なし")
                        .font(.system(size: fontSize))
                        .foregroundStyle(paperMuted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(paperBackground)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            if model.searchAll && !model.fullText {
                                ForEach(groupedHits, id: \.title) { group in
                                    Text(group.title)
                                        .font(.system(size: max(11, fontSize - 2), weight: .semibold))
                                        .foregroundStyle(paperMuted)
                                    ForEach(group.hits) { hit in
                                        hitRow(hit)
                                    }
                                }
                            } else {
                                ForEach(model.hits) { hit in
                                    hitRow(hit)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 1)
                    }
                    .background(paperBackground)
                }
            }
            .padding(20)
            .background(paperBackground.ignoresSafeArea())
            .toolbar {
                Button {
                    model.buildFullTextIndex()
                } label: {
                    Label("全文索引を作成", systemImage: "text.magnifyingglass")
                }
                .disabled(!model.fullText || model.isIndexing)
            }
        }
        .preferredColorScheme(preferredScheme)
        .task {
            model.scan()
            model.search()
        }
    }
}
