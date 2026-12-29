import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers

private func refTerm(_ raw: String) -> String {
    let pieces = raw.components(separatedBy: CharacterSet(charactersIn: "／/・,"))
    for piece in pieces {
        let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
        var term = trimmed
        if let a = trimmed.range(of: "【"),
           let b = trimmed.range(of: "】", range: a.upperBound..<trimmed.endIndex) {
            term = String(trimmed[a.upperBound..<b.lowerBound])
        }
        term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty { return term }
    }
    return ""
}

private func renderedText(
    _ segments: [Segment],
    query: String = "",
    highlight: Color? = nil,
    base: Color = .primary
) -> Text {
    var t = Text("")
    for s in segments {
        switch s {
        case .text(let str):
            if !query.isEmpty, let highlight {
                t = t + Text(highlighted(str, query: query, base: base, highlight: highlight))
            } else {
                t = t + Text(str)
            }
        case .ref(let str):
            var a: AttributedString
            if !query.isEmpty, let highlight {
                a = highlighted(str, query: query, base: highlight, highlight: highlight)
            } else {
                a = AttributedString(str)
            }
            let term = refTerm(str)
            if !term.isEmpty,
               let q = term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let url = URL(string: "quirel://term?q=\(q)") {
                a.link = url
                a.foregroundColor = highlight ?? base
                a.underlineStyle = Text.LineStyle.single
            }
            t = t + Text(a)
        case .image(let data):
            if let img = NSImage(data: data) {
                let natural = img.size
                if natural.width <= 24 && natural.height <= 24 {
                    img.size = NSSize(width: 14, height: 14)   // gaiji glyph
                    // Template rendering so the glyph follows the text colour (visible in dark mode).
                    t = t + Text(Image(nsImage: img).renderingMode(.template))
                    continue
                } else {
                    // MDict figures: shrink to a readable inline width
                    let maxW: CGFloat = 180
                    let scale = maxW / max(natural.width, 1)
                    img.size = NSSize(width: natural.width * min(1, scale), height: natural.height * min(1, scale))
                }
                t = t + Text(Image(nsImage: img))
            }
        }
    }
    return t
}

enum LeftTab {
    case candidates
    case favorites
    case history
}

struct NavSnapshot {
    let query: String
    let method: Int
    let fullText: Bool
    let searchAll: Bool
    let heading: String?
    let dict: String?
}

private enum FavoritesExportKind {
    case markdown
    case csv
}

struct ContentView: View {
    @Environment(\.openWindow) private var openWindow
    @StateObject private var model = DictModel.shared
    @StateObject private var history = SearchHistoryStore.shared
    @StateObject private var favorites = FavoritesStore.shared
    @State private var leftTab: LeftTab = .candidates
    @State private var favoriteFilter = ""
    @State private var hoveredTab: LeftTab?
    @State private var filter = ""
    @State private var selectedHeading: String?
    @State private var selectedDict: String?
    @State private var navStack: [NavSnapshot] = []
    @State private var swipeAccumX: CGFloat = 0
    @State private var swipeFired = false
    @State private var isNavigating = false
    @State private var pendingRestore: (heading: String?, dict: String?)? = nil
    @State private var suggestions: [String] = []
    @State private var suggestionTask: Task<[String], Never>?
    @State private var showDictPicker = false
    @FocusState private var queryFocused: Bool
    @State private var dictHovering = false
    @State private var newWordSheet = false
    @State private var newWordHeading = ""
    @State private var newWordBody = ""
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
    @AppStorage("candidateSort") private var candidateSort: CandidateSort = .standard
    @Environment(\.colorScheme) private var colorScheme

    private var preferredScheme: ColorScheme? {
        if paper == "dark" { return .dark }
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
        model.candidates
    }

    /// Collapse dictionary-specific heading shapes (e.g. `みんしゅ‐しゅぎ【民主主義】`) to the headword.
    private func normalizedHeading(_ h: String) -> String {
        NoteWriter.normalizedHeading(h)
    }

    /// Strip dictionary markup decoration (◆ → ¶ etc.) from a displayed heading.
    private func cleanHeading(_ h: String) -> String {
        NoteWriter.cleanHeading(h)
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
        if let pending = pendingRestore,
           let heading = pending.heading,
           let candidate = list.first(where: { $0.heading == heading }) {
            selectedHeading = candidate.heading
            if let dict = pending.dict,
               candidate.hits.contains(where: { $0.dictTitle == dict }) {
                selectedDict = dict
            } else {
                selectedDict = candidate.hits.first?.dictTitle
            }
            pendingRestore = nil
            return
        }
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

    private func handleScroll(_ event: NSEvent) -> Bool {
        guard event.hasPreciseScrollingDeltas else { return false }
        switch event.phase {
        case .began:
            swipeAccumX = 0
            swipeFired = false
            fallthrough
        case .changed:
            swipeAccumX += event.scrollingDeltaX
            if abs(swipeAccumX) > 110,
               abs(swipeAccumX) > abs(event.scrollingDeltaY) * 2,
               !swipeFired,
               !navStack.isEmpty {
                swipeFired = true
                if swipeAccumX > 0 {
                    goBack()
                }
            }
            return false
        case .ended, .cancelled:
            swipeAccumX = 0
            swipeFired = false
            return false
        default:
            return false
        }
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
            if chars == "f" {
                queryFocused = true
                return true
            }
            if event.keyCode == 51 {   // ⌘⌫: clear the query
                model.query = ""
                model.searchNow()
                queryFocused = true
                return true
            }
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
            if chars == "[" {
                goBack()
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
        }

        if flags.isEmpty && !editingText {
            switch event.keyCode {
            case 126:
                return moveCandidate(-1)
            case 125:
                return moveCandidate(1)
            default:
                break
            }
        }
        return false
    }

    /// Register a brand-new word (from the no-hit panel) into the user dictionary.
    private func addNewUserWord(heading: String, body: String) {
        do {
            try UserDict.append(heading: heading, body: body)
            model.scan()
            model.setQueryAndSearch(heading)
            showToast("「\(heading)」をユーザー辞書に登録しました")
        } catch {
            showToast("ユーザー辞書に登録できません: \(error.localizedDescription)")
        }
    }

    private func newWordSheet(_ p: DSPalette) -> some View {
        let heading = newWordHeading.trimmingCharacters(in: .whitespacesAndNewlines)
        let canSave = !heading.isEmpty &&
            !newWordBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: DS.sp12) {
            Text("ユーザー辞書に新規登録")
                .font(.system(size: DS.read, weight: .semibold))
                .foregroundStyle(p.text)
            Text("見出し")
                .font(.system(size: DS.caption))
                .foregroundStyle(p.text3)
            TextField("見出し（語）", text: $newWordHeading)
                .textFieldStyle(.plain)
                .font(.system(size: DS.body, weight: .semibold))
                .foregroundStyle(p.text)
                .padding(.horizontal, DS.sp8)
                .frame(width: 380, height: DS.controlH)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(p.surface))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(p.hairline, lineWidth: 1))
            Text("語釈（複数行可）")
                .font(.system(size: DS.caption))
                .foregroundStyle(p.text3)
            TextEditor(text: $newWordBody)
                .font(.system(size: DS.body))
                .foregroundStyle(p.text)
                .scrollContentBackground(.hidden)
                .padding(DS.sp8)
                .frame(width: 380, height: 160)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(p.surface))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(p.hairline, lineWidth: 1))
            HStack(spacing: DS.sp8) {
                Spacer()
                Button("キャンセル") { newWordSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("登録") {
                    addNewUserWord(heading: heading, body: newWordBody)
                    newWordSheet = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(DS.sp16)
        .background(p.bg)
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
        .accessibilityLabel("辞書: \(currentDictTitle)")
        .accessibilityHint("辞書を切り替え")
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
                    model.addEpwingFolder()
                },
                onAddMDictFolder: {
                    showDictPicker = false
                    model.addMDictFolder()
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
                Text("クロス（見出し途中）").tag(3)
                Text("条件（本文キーワード）").tag(4)
                Text("自動（すべて統合）").tag(5)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: 160)
            chipToggle("全辞書", isOn: $model.searchAll, palette: p)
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
            if model.searchAll {
                Text("全辞書 \(model.dicts.count)冊")
                    .font(.system(size: DS.body))
                    .foregroundStyle(p.text2)
                    .lineLimit(1)
                    .padding(.horizontal, DS.sp8)
                    .accessibilityLabel("全辞書を検索中")
            } else {
                dictChooserButton(p)
                    .layoutPriority(1)
            }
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

    private func tabButton(_ tab: LeftTab, label: String, accessibilityLabel: String, palette p: DSPalette) -> some View {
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
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("タブを切り替え")
    }

    private func leftTabs(_ p: DSPalette) -> some View {
        let favCount = favorites.items.count
        let favLabel = favCount > 0 ? "★お気に入り \(favCount)" : "お気に入り \(favCount)"
        return HStack(spacing: 0) {
            tabButton(.candidates, label: "候補", accessibilityLabel: "候補", palette: p)
            tabButton(.favorites, label: favLabel, accessibilityLabel: "お気に入り \(favCount)件", palette: p)
            tabButton(.history, label: "履歴", accessibilityLabel: "履歴", palette: p)
        }
        .frame(height: 28)
        .background(p.surface2)
        .overlay(alignment: .bottom) {
            Rectangle().fill(p.hairline).frame(height: 1)
        }
    }

    private func sortMenu(_ p: DSPalette) -> some View {
        Menu {
            Button("既定順") { candidateSort = .standard }
            Button("辞書順") { candidateSort = .kana }
        } label: {
            HStack(spacing: 3) {
                Text(candidateSort == .kana ? "辞書順" : "既定順")
                Image(systemName: "chevron.down")
            }
            .font(.system(size: 11))
            .foregroundStyle(p.text3)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("並び順: \(candidateSort == .kana ? "辞書順" : "既定順")")
        .accessibilityHint("候補の並び順を切り替え")
    }

    @ViewBuilder
    private func candidateRow(_ candidate: Candidate, palette p: DSPalette) -> some View {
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

    private func candidatesContent(_ p: DSPalette) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DS.sp8) {
                    Text(model.status)
                        .font(.system(size: DS.caption))
                        .foregroundStyle(p.text3)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: DS.sp8)
                    sortMenu(p)
                }
                Text("↑↓ 候補 ・ ⌘C コピー ・ ⌘D お気に入り")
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

            let splitBody = !model.fullText && candidateSort == .standard
            let bodyCandidates = splitBody ? candidates.filter { $0.hits.allSatisfy(\.fromBody) } : []
            let headingCandidates = splitBody ? candidates.filter { !$0.hits.allSatisfy(\.fromBody) } : candidates
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(headingCandidates) { candidate in
                            candidateRow(candidate, palette: p)
                        }
                        if !bodyCandidates.isEmpty {
                            Text("本文の一致 \(bodyCandidates.count)件")
                                .font(.system(size: DS.caption, weight: .semibold))
                                .foregroundStyle(p.text3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, DS.sp16)
                                .padding(.vertical, DS.sp8)
                                .background(p.surface2)
                                .overlay(alignment: .top) {
                                    Rectangle().fill(p.hairline).frame(height: 1)
                                }
                            ForEach(bodyCandidates) { candidate in
                                candidateRow(candidate, palette: p)
                            }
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

    private func backButton(_ p: DSPalette) -> some View {
        Button {
            goBack()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                Text("戻る")
            }
            .font(.system(size: DS.caption, weight: .medium))
            .foregroundStyle(p.accent)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("戻る")
    }

    private func jumpToTerm(_ term: String) {
        let target = term
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak model = self.model] in
            guard let model else { return }
            if model.hits.isEmpty { self.showToast("「\(target)」は見つかりません") }
        }
        navStack.append(NavSnapshot(
            query: model.query,
            method: model.method,
            fullText: model.fullText,
            searchAll: model.searchAll,
            heading: selectedHeading,
            dict: selectedDict
        ))
        isNavigating = true
        model.jumpToTerm(term)
        // Prefer the exact target word if it shows up among the candidates.
        selectedHeading = term
        selectedDict = nil
    }

    private func goBack() {
        guard let s = navStack.popLast() else { return }
        isNavigating = true
        model.searchAll = s.searchAll
        model.fullText = s.fullText
        model.method = s.method
        model.query = s.query
        model.searchNow()
        pendingRestore = (s.heading, s.dict)
    }

    private func referenceTerms(_ hit: Hit) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []
        for segment in hit.segments {
            guard case .ref(let raw) = segment else { continue }
            let pieces = raw.components(separatedBy: CharacterSet(charactersIn: "／/・,"))
            for piece in pieces {
                let term = refTerm(piece)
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
                            jumpToTerm(term)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One block per dictionary: entries of the same dictionary (e.g. 国語 + 和英) stay together.
    private func groupedHits(_ candidate: Candidate) -> [(title: String, hits: [Hit])] {
        var order: [String] = []
        var map: [String: [Hit]] = [:]
        for h in candidate.hits {
            if map[h.dictTitle] == nil { order.append(h.dictTitle) }
            map[h.dictTitle, default: []].append(h)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    private func readerContent(_ candidate: Candidate, palette p: DSPalette) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(spacing: DS.sp8) {
                    if !navStack.isEmpty { backButton(p) }
                    Spacer(minLength: 0)
                }
                .padding(.bottom, DS.sp16)

                ForEach(Array(groupedHits(candidate).enumerated()), id: \.offset) { gi, group in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(group.title)
                            .font(.system(size: DS.caption, weight: .semibold))
                            .foregroundStyle(p.accent)
                            .tracking(DS.caption * 0.06)
                        ForEach(Array(group.hits.enumerated()), id: \.element.id) { hi, hit in
                            if hi > 0 {
                                Rectangle()
                                    .fill(p.hairline)
                                    .frame(height: 1)
                                    .padding(.vertical, DS.sp16)
                            }
                            Text(highlighted(
                                cleanHeading(hit.heading),
                                query: model.query.trimmingCharacters(in: .whitespacesAndNewlines),
                                base: p.text,
                                highlight: p.accent
                            ))
                                .font(.system(size: DS.large, weight: .bold))
                                .lineSpacing(DS.sp4)
                                .tracking(-DS.large * 0.015)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, DS.sp8)
                            renderedText(
                                hit.segments,
                                query: model.query.trimmingCharacters(in: .whitespacesAndNewlines),
                                highlight: p.accent,
                                base: p.text
                            )
                                .font(.system(size: readingMode ? max(fontSize, 15) : fontSize))
                                .foregroundStyle(p.text)
                                .lineSpacing(fontSize * ((readingMode ? lineHeight + 0.2 : lineHeight) - 1.0))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, DS.sp24)
                            let refs = referenceTerms(hit)
                            if !refs.isEmpty {
                                referenceRow(refs, palette: p)
                                    .padding(.top, DS.sp12)
                            }
                        }
                    }
                    if gi < groupedHits(candidate).count - 1 {
                        Rectangle()
                            .fill(p.hairline)
                            .frame(height: 1)
                            .padding(.vertical, DS.sp24)
                    }
                }

                if !model.backlinks.isEmpty {
                    HStack(spacing: DS.sp8) {
                        Text("参照元:")
                            .font(.system(size: DS.caption))
                            .foregroundStyle(p.text3)
                            .lineLimit(1)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: DS.sp8) {
                                ForEach(model.backlinks) { b in
                                    BacklinkChipView(title: b.term, count: b.count, palette: p) {
                                        jumpToTerm(b.term)
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, DS.sp16)
                }
                if let first = candidate.hits.first {
                    actionRow(first, palette: p)
                }
            }
            .frame(maxWidth: 660, alignment: .leading)
            .padding(.top, DS.sp40)
            .padding(.horizontal, DS.sp32)
            .padding(.bottom, DS.sp32)
            .frame(maxWidth: .infinity)
        }
        .background(p.surface)
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme?.lowercased() == "quirel", url.host == "term",
                  let term = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                      .queryItems?.first(where: { $0.name == "q" })?.value,
                  !term.isEmpty else { return .systemAction }
            jumpToTerm(term)
            return .handled
        })
        .task(id: candidate.heading) {
            model.loadBacklinks(for: candidate.heading)
        }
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
                if model.method != 0 && model.method != 5 {
                    PillButton(title: "前方一致で探す", primary: true, palette: p) {
                        model.method = 0
                        model.searchNow()
                    }
                }
                if hasIndex {
                    PillButton(title: "全文検索で探す", primary: model.method == 0 || model.method == 5, palette: p) {
                        model.fullText = true
                        model.searchNow()
                    }
                } else {
                    PillButton(title: "全文索引を作成して探す", primary: model.method == 0 || model.method == 5, palette: p) {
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

            if !trimmed.isEmpty {
                PillButton(title: "この語をユーザー辞書に新規登録", primary: false, palette: p) {
                    newWordHeading = trimmed
                    newWordBody = ""
                    newWordSheet = true
                }
                .accessibilityHint("見つからなかった語を自分の辞書に登録します")
            }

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
            suggestionTask?.cancel()
            suggestionTask = nil
            guard trimmed.count >= 2 else { return }
            let dicts = model.dicts
            guard !dicts.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            // Detached work so the UI stays responsive; keep the handle so a new query can cancel it
            // (suggestions checks Task.isCancelled between dictionaries).
            let work = Task.detached(priority: .userInitiated) {
                DictModel.suggestions(dicts: dicts, query: trimmed)
            }
            suggestionTask = work
            let found = await work.value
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
            if model.isSearching {
                VStack(spacing: DS.sp8) {
                    ProgressView().controlSize(.small)
                    Text("検索中…")
                        .font(.system(size: DS.body))
                        .foregroundStyle(p.text3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(p.surface)
            } else {
                noHitPanel(p)
            }
        } else if let candidate = currentCandidate {
            readerContent(candidate, palette: p)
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
            KeyMonitorView(onKeyDown: { handleKey($0) }, onScroll: { handleScroll($0) })
                .allowsHitTesting(false)
        )
        .preferredColorScheme(preferredScheme)
        .task {
            leftTab = model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .history : .candidates
            model.scan()
            model.search()
            syncSelection()
        }
        .onReceive(NotificationCenter.default.publisher(for: .dictAppNewWord)) { _ in
            newWordHeading = ""
            newWordBody = ""
            newWordSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .dictAppFocusSearch)) { _ in
            queryFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .dictAppClearSearch)) { _ in
            model.query = ""
            model.searchNow()
            queryFocused = true
        }
        .onChange(of: candidateSort) { _ in
            model.rebuildCandidates()
        }
        .onChange(of: model.query) { newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                leftTab = .history
            } else {
                leftTab = .candidates
            }
            if !isNavigating {
                navStack.removeAll()
            }
            isNavigating = false
        }
        .onChange(of: model.hits.map(\.id)) { _ in
            syncSelection()
        }
        .onOpenURL { url in
            handleOpenURL(url)
        }
        .sheet(isPresented: $newWordSheet) {
            newWordSheet(palette)
        }
    }

    private func handleOpenURL(_ url: URL) {
        guard url.scheme?.lowercased() == "quirel" else { return }
        if url.host?.lowercased() == "palette" {
            PaletteController.shared.show()
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let value = components.queryItems?.first(where: { $0.name == "q" })?.value,
               !value.isEmpty {
                PaletteModel.shared.query = value
            }
            return
        }
        if url.host?.lowercased() == "order" {
            openWindow(id: "dictOrder")
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        if url.host?.lowercased() == "settings" {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        if let host = url.host, !host.isEmpty, host.lowercased() != "search" { return }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: { $0.name == "q" })?.value else { return }
        let q = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if let m = components.queryItems?.first(where: { $0.name == "method" })?.value,
           let mi = Int(m), (0...5).contains(mi) {
            model.method = mi
        }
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
