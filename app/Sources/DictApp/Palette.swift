import SwiftUI
import AppKit
import Carbon
import ApplicationServices
import Foundation
import Combine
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
    @Published var focusTick = 0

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
        PaletteModel.shared.focusTick &+= 1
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
        // Activate the app so keyboard events reach the panel, then make the
        // floating panel key (it stays above the main window).
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeKey()
        DispatchQueue.main.async { [weak panel] in
            panel?.makeKey()
            panel?.orderFrontRegardless()
        }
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
        .onReceive(model.$focusTick.dropFirst()) { _ in
            DispatchQueue.main.async {
                queryFocused = true
            }
        }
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
                .accessibilityLabel("検索語")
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
                    .accessibilityLabel("\(candidate.heading)、\(candidate.hits.count)冊")
                    .accessibilityAddTraits(selected ? .isSelected : [])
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
            // Enter only acts when there is a hit; otherwise swallow it (no close).
            guard model.currentHit() != nil else { return nil }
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
