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
