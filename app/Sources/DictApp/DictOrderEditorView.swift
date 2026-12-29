import SwiftUI

/// Standalone window for arranging the reading order of dictionaries (設定 → 検索 → 語釈の順番 → 任意).
struct DictOrderEditorView: View {
    @ObservedObject private var model = DictModel.shared
    @State private var orderDraft: [String] = []
    @State private var justSaved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("上にある辞書ほど語釈の上に出ます（↑↓またはドラッグで並べ替え）")
                .font(.caption)
                .foregroundStyle(.secondary)
            if orderDraft.isEmpty {
                Text(model.dicts.isEmpty ? "辞書を読み込み中…" : "辞書が見つかりません（設定→辞書でフォルダを確認）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(orderDraft.indices, id: \.self) { index in
                        HStack(spacing: 6) {
                            Text("\(index + 1).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 30, alignment: .trailing)
                            Text(orderDraft[index])
                                .font(.system(size: DS.body))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Button { move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                                .buttonStyle(.borderless)
                                .disabled(index == 0)
                                .help("上へ")
                            Button { move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                                .buttonStyle(.borderless)
                                .disabled(index == orderDraft.count - 1)
                                .help("下へ")
                        }
                    }
                    .onMove { from, to in orderDraft.move(fromOffsets: from, toOffset: to) }
                }
            }
            HStack {
                if justSaved {
                    Text("保存しました").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("元に戻す") {
                    rebuild()
                    justSaved = false
                }
                Button("保存") {
                    UserDefaults.standard.set(orderDraft, forKey: "dictOrderList")
                    model.rebuildCandidates()
                    justSaved = true
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 520)
        .onAppear {
            if model.dicts.isEmpty { model.scan() }
            rebuild()
        }
        .onChange(of: model.dicts.count) { _ in
            if orderDraft.isEmpty { rebuild() }
        }
    }

    private func rebuild() {
        let saved = UserDefaults.standard.stringArray(forKey: "dictOrderList") ?? []
        let titles = model.dicts.map { $0.title }
        var ordered: [String] = []
        for s in saved where titles.contains(s) { ordered.append(s) }
        for t in titles where !ordered.contains(t) { ordered.append(t) }
        orderDraft = ordered
    }

    private func move(_ index: Int, by delta: Int) {
        let target = index + delta
        guard orderDraft.indices.contains(index), orderDraft.indices.contains(target) else { return }
        orderDraft.swapAt(index, target)
        justSaved = false
    }
}
