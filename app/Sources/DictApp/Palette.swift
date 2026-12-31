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
            let msg = "Quirel: RegisterEventHotKey status=\(status) handler=\(handlerStatus) noErr=\(noErr)\n"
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
        // Invalidate in-flight searches at input time (not after the debounce),
        // so a result arriving during the debounce window cannot publish.
        searchGeneration &+= 1
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            debounceTask = nil
            candidates = []
            selectedCandidate = 0
            selectedDict = 0
            searching = false
            return
        }
        // Clear stale candidates immediately so Return/preview cannot act on them
        // while the new search is pending.
        candidates = []
        selectedCandidate = 0
        selectedDict = 0
        searching = true
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.search()
        }
    }

    private static func loadDictsIfNeeded() -> [DictInfo] {
        // Prefer the app's configured dictionary list (Settings → 辞書, MDict included).
        let shared = DictModel.shared.dicts
        if !shared.isEmpty { return shared }
        if let cached = cachedDicts { return cached }
        DictModel.ebLock.lock()
        defer { DictModel.ebLock.unlock() }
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
                hits: DictModel.sortHitsForDisplay(entry.hits, selectedTitle: nil)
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
    private var mouseMonitor: Any?
    private var appObserver: NSObjectProtocol?

    private init() {}

    /// Hide when the user clicks outside the panel (global mouse monitor needs no permission).
    private func installDismissMonitors() {
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let panel = self.panel, panel.isVisible else { return }
                    let mouse = NSEvent.mouseLocation
                    if !panel.frame.contains(mouse) {
                        self.hide()
                    }
                }
            }
        }
        if appObserver == nil {
            appObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil, queue: .main
            ) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                Task { @MainActor in
                    guard let self, self.panel?.isVisible == true else { return }
                    if app?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                        self.hide()
                    }
                }
            }
        }
    }

    private func removeDismissMonitors() {
        if let m = mouseMonitor { NSEvent.removeMonitor(m); mouseMonitor = nil }
        if let o = appObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); appObserver = nil }
    }

    private func makePanel() -> NSPanel {
        let panel = PalettePanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Quirel"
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

    private func syncAppearance() {
        let d = UserDefaults.standard
        let paper = d.string(forKey: "paper") ?? "default"
        let appearance = d.string(forKey: "appearance") ?? "system"
        var name: NSAppearance.Name?
        if paper == "dark" { name = .darkAqua }
        else if paper != "sepia" {
            switch appearance {
            case "light": name = .aqua
            case "dark": name = .darkAqua
            default: name = nil
            }
        }
        panel?.appearance = name.map { NSAppearance(named: $0) } ?? nil
    }

    func show() {
        let panel = panel ?? makePanel()
        self.panel = panel
        syncAppearance()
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
        // Do NOT activate the app: a non-activating panel becomes key on its own
        // (same pattern as dmenu-mac's SearchWindow), so the frontmost app keeps
        // focus and the main dictionary window never steals it.
        panel.makeKeyAndOrderFront(nil)
        panel.makeKey()
        PaletteFieldHolder.shared.focus()
        DispatchQueue.main.async { [weak panel] in
            panel?.makeKey()
            PaletteFieldHolder.shared.focus()
        }
        installDismissMonitors()
    }

    func hide() {
        removeDismissMonitors()
        panel?.orderOut(nil)
    }
}

/// AppKit-backed search field: deterministic first-responder and command handling
/// (SwiftUI `FocusState` in a non-activating NSPanel proved unreliable).
struct PaletteSearchField: NSViewRepresentable {
    @Binding var text: String
    let textColor: NSColor
    let onSubmit: () -> Void
    let onCancel: () -> Void
    let onMove: (Int) -> Void
    let onMoveDict: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let tf = NSTextField()
        tf.isBordered = false
        tf.drawsBackground = false
        tf.focusRingType = .none
        tf.font = NSFont.systemFont(ofSize: 15)
        tf.placeholderString = "辞書を検索"
        tf.textColor = textColor
        tf.delegate = context.coordinator
        tf.stringValue = text
        if let cell = tf.cell as? NSTextFieldCell {
            cell.usesSingleLineMode = true
            cell.wraps = false
            cell.isScrollable = true
        }
        PaletteFieldHolder.shared.field = tf
        return tf
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text { nsView.stringValue = text }
        nsView.textColor = textColor
        if let editor = nsView.currentEditor() as? NSTextView {
            editor.textColor = textColor
        }
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PaletteSearchField

        init(_ parent: PaletteSearchField) { self.parent = parent }

        func controlTextDidChange(_ obj: Notification) {
            guard let tf = obj.object as? NSTextField else { return }
            parent.text = tf.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1); return true
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1); return true
            case #selector(NSResponder.moveLeft(_:)): parent.onMoveDict(-1); return true
            case #selector(NSResponder.moveRight(_:)): parent.onMoveDict(1); return true
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit(); return true
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel(); return true
            default: return false
            }
        }
    }
}

/// Keeps a reference to the palette's search field so the panel can make it first responder.
@MainActor
final class PaletteFieldHolder {
    static let shared = PaletteFieldHolder()
    weak var field: NSTextField?

    func focus() {
        guard let field, let window = field.window else { return }
        if !window.isKeyWindow { window.makeKey() }
        window.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: editor.string.count, length: 0)
        }
    }
}

private struct PaletteView: View {
    @ObservedObject var model: PaletteModel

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
                Text("↑↓ 候補 ・ ⏎ コピー ・ esc / 外クリックで閉じる")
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
                PaletteFieldHolder.shared.focus()
            }
        }
        .onAppear {
            DispatchQueue.main.async {
                PaletteFieldHolder.shared.focus()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if let win = note.object as? NSWindow, win === PaletteController.shared.panel {
                DispatchQueue.main.async { PaletteFieldHolder.shared.focus() }
            }
        }
    }

    private func searchBar(_ p: DSPalette) -> some View {
        HStack(spacing: DS.sp8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: DS.body))
                .foregroundStyle(p.text3)
            PaletteSearchField(
                text: $model.query,
                textColor: NSColor(p.text),
                onSubmit: {
                    if model.currentHit() != nil {
                        model.copyCitation()
                        PaletteController.shared.hide()
                    }
                },
                onCancel: { PaletteController.shared.hide() },
                onMove: { model.moveCandidate($0) },
                onMoveDict: { model.moveDict($0) }
            )
            .frame(height: 22)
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
                .stroke(p.accent, lineWidth: 1)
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
                            Text(candidate.display)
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
        } else if let candidate = model.currentCandidate {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.sp16) {
                    ForEach(Array(candidate.hits.enumerated()), id: \.offset) { index, hit in
                        VStack(alignment: .leading, spacing: DS.sp8) {
                            if index > 0 {
                                Rectangle().fill(p.hairline).frame(height: 1)
                            }
                            Text(hit.dictTitle)
                                .font(.system(size: DS.caption, weight: .medium))
                                .foregroundStyle(p.accent)
                            Text(candidate.display)
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(p.text)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(NoteWriter.plainBody(for: hit))
                                .font(.system(size: 13))
                                .foregroundStyle(p.text)
                                .lineSpacing(4)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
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
}



