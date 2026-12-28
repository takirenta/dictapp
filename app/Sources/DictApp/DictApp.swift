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
    @Published var dicts: [DictInfo] = []
    @Published var selected: String? = nil
    @Published var hits: [Hit] = []
    @Published var status = ""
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

    func search() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchGeneration &+= 1
        let gen = searchGeneration
        guard !q.isEmpty else { hits = []; status = ""; return }
        let t0 = Date()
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
    @State private var filter = ""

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
            Text(hit.heading).font(.headline)
            renderedText(hit.segments)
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
                        .onSubmit { model.search() }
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
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                Text(model.status).font(.caption).foregroundStyle(.secondary)
                Divider()

                if !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.hits.isEmpty {
                    Text("該当なし")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            if model.searchAll {
                                ForEach(groupedHits, id: \.title) { group in
                                    Text(group.title)
                                        .font(.caption)
                                        .fontWeight(.semibold)
                                        .foregroundStyle(.secondary)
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
                    }
                }
            }
            .padding(20)
        }
        .task {
            model.scan()
            model.search()
        }
    }
}
