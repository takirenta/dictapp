import SwiftUI
import AppKit
import CEBP

struct Hit: Identifiable {
    let id = UUID()
    let heading: String
    let text: String
}

struct DictInfo: Identifiable, Hashable {
    let id = UUID()
    let path: String
    let title: String
}

@MainActor
final class DictModel: ObservableObject {
    @Published var query = "民主主義"
    @Published var dicts: [DictInfo] = []
    @Published var selected: String? = nil
    @Published var hits: [Hit] = []
    @Published var status = ""
    @Published var folder = NSHomeDirectory() + "/Dictionaries/epwing"

    private var initialized = false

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
        guard !q.isEmpty, let path = selected else { hits = []; status = ""; return }
        let t0 = Date()
        guard let h = book_open(path) else { hits = []; status = "開けません: \(path)"; return }
        defer { book_close(h) }
        guard book_select(h, 0) == 0 else { hits = []; return }
        let n = book_search(h, 0, q, 30)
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
                out.append(Hit(heading: String(cString: hb), text: String(cString: tb)))
            }
        }
        hits = out
        status = "\(out.count) 件 / \(String(format: "%.3f", Date().timeIntervalSince(t0))) 秒"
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

struct ContentView: View {
    @StateObject private var model = DictModel()

    var body: some View {
        NavigationSplitView {
            List(model.dicts, id: \.path, selection: $model.selected) { d in
                Text(d.title).lineLimit(1)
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
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                Text(model.status).font(.caption).foregroundStyle(.secondary)
                Divider()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(model.hits) { hit in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(hit.heading).font(.headline)
                                Text(hit.text)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Divider()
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
