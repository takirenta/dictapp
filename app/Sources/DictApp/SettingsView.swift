import SwiftUI
import AppKit
import Foundation

func chooseFolder(startingAt path: String) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    if !path.isEmpty {
        panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
    }
    return panel.runModal() == .OK ? panel.url : nil
}

enum ObsidianVaults {
    static func detect() -> [(name: String, path: String)] {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        guard let configURL = support?.appendingPathComponent("obsidian/obsidian.json"),
              let data = try? Data(contentsOf: configURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let vaults = root["vaults"] as? [String: Any] else {
            return []
        }
        var found: [(name: String, path: String)] = []
        for case let info as [String: Any] in vaults.values {
            guard let path = info["path"] as? String, !path.isEmpty else { continue }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
            let name = URL(fileURLWithPath: path).lastPathComponent
            found.append((name: name.isEmpty ? path : name, path: path))
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct SettingsView: View {
    @AppStorage("fontSize") private var fontSize: Double = 13
    @AppStorage("lineHeight") private var lineHeight: Double = 1.65
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("paper") private var paper = "default"
    @AppStorage("dictOrder") private var dictOrder = "default"
    @AppStorage("readingMode") private var readingMode = false
    @AppStorage("citationFormat") private var citationFormat = "markdown"
    @AppStorage("notesFolder") private var notesFolder = ""
    @AppStorage("noteTemplate") private var noteTemplate = ""
    @State private var presetChoice = "default"
    @State private var showOrderSheet = false
    @State private var orderDraft: [String] = []
    @StateObject private var history = SearchHistoryStore.shared
    @ObservedObject private var model = DictModel.shared

    private func openOrderEditor() {
        if model.dicts.isEmpty { model.scan() }
        let saved = UserDefaults.standard.stringArray(forKey: "dictOrderList") ?? []
        let titles = model.dicts.map { $0.title }
        var ordered: [String] = []
        for s in saved where titles.contains(s) { ordered.append(s) }
        for t in titles where !ordered.contains(t) { ordered.append(t) }
        orderDraft = ordered
        showOrderSheet = true
    }

    private func moveDraft(_ index: Int, by delta: Int) {
        let target = index + delta
        guard orderDraft.indices.contains(index), orderDraft.indices.contains(target) else { return }
        orderDraft.swapAt(index, target)
    }

    private var orderSheet: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("辞書の並び順")
                .font(.headline)
            Text("上にある辞書ほど語釈の上に出ます（ドラッグまたは↑↓で並べ替え）")
                .font(.caption)
                .foregroundStyle(.secondary)
            List {
                ForEach(Array(orderDraft.enumerated()), id: \.element) { index, title in
                    HStack(spacing: 8) {
                        Text("\(index + 1).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 28, alignment: .trailing)
                        Text(title)
                            .font(.system(size: DS.body))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button { moveDraft(index, by: -1) } label: { Image(systemName: "chevron.up") }
                            .buttonStyle(.borderless)
                            .disabled(index == 0)
                        Button { moveDraft(index, by: 1) } label: { Image(systemName: "chevron.down") }
                            .buttonStyle(.borderless)
                            .disabled(index == orderDraft.count - 1)
                    }
                }
                .onMove { from, to in orderDraft.move(fromOffsets: from, toOffset: to) }
            }
            .frame(width: 420, height: 380)
            HStack {
                Spacer()
                Button("キャンセル") { showOrderSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    UserDefaults.standard.set(orderDraft, forKey: "dictOrderList")
                    showOrderSheet = false
                    model.rebuildCandidates()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 460)
    }

    var body: some View {
        let vaults = ObsidianVaults.detect()
        Form {
            Section("辞書") {
                ForEach(model.folders, id: \.self) { path in
                    HStack(spacing: DS.sp8) {
                        Image(systemName: "folder")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(path)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("削除") {
                            model.removeEpwingFolder(path)
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                    }
                }
                Button {
                    model.addEpwingFolder()
                } label: {
                    Label("EPWING フォルダを追加…", systemImage: "plus")
                }
                ForEach(model.mdictFolders, id: \.self) { path in
                    HStack(spacing: DS.sp8) {
                        Image(systemName: "folder")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(path)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("削除") {
                            model.removeMDictFolder(path)
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                    }
                }
                Button {
                    model.addMDictFolder()
                } label: {
                    Label("MDict フォルダを追加…", systemImage: "plus")
                }
                HStack(spacing: DS.sp8) {
                    Text("\(model.dicts.count) 冊")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("再スキャン") {
                        model.scan()
                    }
                    .controlSize(.small)
                }
            }
            Section("表示") {
                HStack(spacing: 12) {
                    Text("文字サイズ")
                    Slider(value: $fontSize, in: 12...24, step: 1)
                        .accessibilityLabel("文字サイズ")
                        .accessibilityValue("\(Int(fontSize))pt")
                    Text("\(Int(fontSize)) pt")
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
                HStack(spacing: 12) {
                    Text("行間")
                    Slider(value: $lineHeight, in: 1.4...2.0, step: 0.05)
                        .accessibilityLabel("行間")
                        .accessibilityValue(String(format: "%.2f", lineHeight))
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
                if !vaults.isEmpty {
                    Menu("Obsidian vault から選ぶ") {
                        ForEach(vaults, id: \.path) { vault in
                            Button(vault.name) {
                                notesFolder = vault.path
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .font(.system(size: 11))
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 999, style: .continuous)
                            .stroke(Color.secondary.opacity(0.35), lineWidth: 0.5)
                    )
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
                Text("プレースホルダ: {{見出し}} {{リンク}} {{読み}} {{辞書}} {{本文}} {{引用}} {{日付}}")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("検索") {
                Picker("語釈の順番", selection: $dictOrder) {
                    Text("既定（選択中の辞書 → 広辞苑 → 大辞林 …）").tag("default")
                    Text("辞書名順").tag("title")
                    Text("任意（自分で並べる）").tag("custom")
                }
                if dictOrder == "custom" {
                    HStack(spacing: 8) {
                        Button("並び順を編集…") { openOrderEditor() }
                        Text("先頭に近い辞書ほど上に出ます")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 8) {
                    Button("全文索引をすべて作成") {
                        if model.dicts.isEmpty { model.scan() }
                        model.buildFullTextIndexesForAll()
                    }
                    .disabled(model.ftBatchActive)
                    if model.ftBatchActive {
                        Button("中止") {
                            model.cancelFullTextBatch()
                        }
                    }
                }
                if model.ftBatchActive {
                    Text("索引作成中: \(model.ftBatchDone) / \(model.ftBatchTotal)（\(model.ftBatchCurrent)）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else if !model.ftBatchSummary.isEmpty {
                    Text(model.ftBatchSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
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
        .sheet(isPresented: $showOrderSheet) {
            orderSheet
        }
        .onChange(of: dictOrder) { _ in
            model.rebuildCandidates()
        }
    }
}
