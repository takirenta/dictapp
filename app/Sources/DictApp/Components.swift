import SwiftUI
import AppKit
import Foundation

// MARK: - Reader First components

struct PillButton: View {
    let title: String
    let primary: Bool
    let palette: DSPalette
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: DS.caption, weight: .medium))
                .foregroundStyle(primary ? palette.onAccent : palette.text)
                .padding(.horizontal, DS.sp16)
                .frame(height: DS.controlH)
                .background(
                    Capsule().fill(primary ? palette.accent : (hovering ? palette.rowHover : palette.surface))
                )
                .overlay(
                    Capsule().stroke(primary ? Color.clear : palette.hairline, lineWidth: 1)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 && isEnabled }
        .opacity(isEnabled ? (primary && hovering ? 0.9 : 1) : 0.4)
    }
}

struct ToolbarButton: View {
    let title: String
    let systemImage: String?
    let palette: DSPalette
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.sp4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: DS.caption, weight: .medium))
                }
                Text(title)
                    .font(.system(size: DS.caption, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(palette.text)
            .padding(.horizontal, DS.sp12)
            .frame(height: DS.controlH)
            .background(
                RoundedRectangle(cornerRadius: DS.rSmall, style: .continuous)
                    .fill(hovering ? palette.rowHover : palette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.rSmall, style: .continuous)
                    .stroke(palette.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.rSmall, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 && isEnabled }
        .opacity(isEnabled ? 1 : 0.4)
    }
}

struct CandidateRowView: View {
    let candidate: Candidate
    let selected: Bool
    let palette: DSPalette
    let query: String
    let action: () -> Void
    @State private var hovering = false

    private var snippet: String {
        guard let hit = candidate.hits.first else { return "" }
        var raw = hit.segments.compactMap { segment -> String? in
            switch segment {
            case .text(let value), .ref(let value): return value
            case .image: return nil
            }
        }.joined()
        raw = DictModel.stripGaijiMarkers(raw)
        raw = raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty,
           let match = raw.range(of: trimmedQuery, options: [.caseInsensitive, .diacriticInsensitive]) {
            let start = raw.index(match.lowerBound, offsetBy: -36, limitedBy: raw.startIndex) ?? raw.startIndex
            let end = raw.index(match.upperBound, offsetBy: 64, limitedBy: raw.endIndex) ?? raw.endIndex
            var window = String(raw[start..<end])
            if start > raw.startIndex { window = "…" + window }
            if end < raw.endIndex { window += "…" }
            return window
        }
        if raw.count > 80 {
            return String(raw.prefix(80)) + "…"
        }
        return raw
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: DS.sp4) {
                HStack(alignment: .firstTextBaseline, spacing: DS.sp8) {
                    Text(highlighted(candidate.display, query: query, base: palette.text, highlight: palette.accent))
                        .font(.system(size: DS.body, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if candidate.hits.count > 1 {
                        Text("\(candidate.hits.count)冊")
                            .font(.system(size: DS.caption, weight: .medium))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(palette.accentSoft))
                    }
                }
                Text(highlighted(snippet, query: query, base: palette.text3, highlight: palette.accent))
                    .font(.system(size: DS.caption))
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
            }
            .padding(.vertical, DS.sp12)
            .padding(.horizontal, DS.sp16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: DS.hitMinH, alignment: .topLeading)
            .background(selected ? palette.accentSoft : (hovering ? palette.rowHover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(candidate.display)、\(candidate.hits.count)冊")
        .accessibilityHint("Return で語釈へ")
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }
}

private enum RowDateFormat {
    static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM/dd"
        return f
    }()

    static let dayTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()
}

struct FavoriteRowView: View {
    let favorite: Favorite
    let palette: DSPalette
    let action: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: DS.sp8) {
                Text("★")
                    .font(.system(size: DS.body))
                    .foregroundStyle(Color(hex: 0xFFB800))
                VStack(alignment: .leading, spacing: 2) {
                    Text(favorite.heading)
                        .font(.system(size: DS.body, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    Text("\(favorite.dict) ・ \(RowDateFormat.day.string(from: favorite.added))")
                        .font(.system(size: DS.caption))
                        .foregroundStyle(palette.text2)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, DS.sp12)
            .padding(.horizontal, DS.sp16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? palette.rowHover : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(favorite.heading)、\(favorite.dict)、\(RowDateFormat.day.string(from: favorite.added))")
        .contextMenu {
            Button("削除", action: onDelete)
                .accessibilityLabel("お気に入りから削除")
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }
}

struct HistoryRowView: View {
    let item: HistoryItem
    let palette: DSPalette
    let action: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    private var subline: String? {
        var parts: [String] = []
        if let count = item.count {
            parts.append("\(count)件")
        }
        if let date = item.date {
            parts.append(RowDateFormat.dayTime.string(from: date))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ・ ")
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.query)
                    .font(.system(size: DS.body))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                if let subline {
                    Text(subline)
                        .font(.system(size: DS.caption))
                        .foregroundStyle(palette.text2)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, DS.sp12)
            .padding(.horizontal, DS.sp16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? palette.rowHover : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(subline.map { "\(item.query)、\($0)" } ?? item.query)
        .contextMenu {
            Button("削除", action: onDelete)
                .accessibilityLabel("履歴から削除")
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }
}

struct DictChipView: View {
    let title: String
    let selected: Bool
    let palette: DSPalette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: DS.caption, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? palette.accent : palette.text2)
                .lineLimit(1)
                .padding(.horizontal, DS.sp12)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 999, style: .continuous)
                        .fill(selected ? palette.accentSoft : (hovering ? palette.rowHover : palette.surface))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 999, style: .continuous)
                        .stroke(selected ? palette.accent.opacity(0.6) : palette.hairline, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 999, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(selected ? "\(title)（選択中）" : title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct RefChipView: View {
    let title: String
    let palette: DSPalette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: DS.caption, weight: .medium))
                .foregroundStyle(palette.accent)
                .lineLimit(1)
                .padding(.horizontal, DS.sp8)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 999, style: .continuous)
                        .fill(palette.accentSoft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 999, style: .continuous)
                        .stroke(palette.hairline, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 999, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("参照: \(title)")
        .accessibilityHint("クリックで \(title) を検索")
    }
}

struct BacklinkChipView: View {
    let title: String
    let count: Int
    let palette: DSPalette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.sp4) {
                Text(title)
                    .font(.system(size: DS.caption))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                if count > 1 {
                    Text("\(count)冊")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.text3)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, DS.sp8)
            .frame(height: 22)
            .background(
                RoundedRectangle(cornerRadius: 999, style: .continuous)
                    .fill(palette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 999, style: .continuous)
                    .stroke(palette.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 999, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count > 1 ? "参照元: \(title)（\(count)冊）" : "参照元: \(title)")
        .accessibilityHint("クリックで \(title) を検索")
    }
}

private struct DictPickerRow: View {
    let title: String
    let selected: Bool
    let palette: DSPalette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.sp8) {
                Text(title)
                    .font(.system(size: DS.body, weight: selected ? .semibold : .regular))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: DS.caption, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
            }
            .padding(.horizontal, DS.sp16)
            .frame(maxWidth: .infinity, minHeight: DS.hitMinH, alignment: .leading)
            .background(selected ? palette.accentSoft : (hovering ? palette.rowHover : Color.clear))
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.hairline).frame(height: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(selected ? "\(title)（選択中）" : title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct DictPickerFooter: View {
    let title: String
    let systemImage: String
    let palette: DSPalette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.sp8) {
                Image(systemName: systemImage)
                    .font(.system(size: DS.body))
                Text(title)
                    .font(.system(size: DS.body))
                Spacer(minLength: 0)
            }
            .foregroundStyle(palette.text)
            .padding(.horizontal, DS.sp16)
            .frame(height: DS.hitMinH)
            .background(hovering ? palette.rowHover : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
    }
}

struct DictionaryPickerView: View {
    @ObservedObject var model: DictModel
    @Binding var filter: String
    let palette: DSPalette
    let onSelect: (DictInfo) -> Void
    let onAddFolder: () -> Void
    let onAddMDictFolder: () -> Void

    private var filteredDicts: [DictInfo] {
        let q = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return model.dicts }
        return model.dicts.filter {
            $0.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) != nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.sp8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: DS.caption, weight: .medium))
                    .foregroundStyle(palette.text3)
                TextField("辞書を絞り込み", text: $filter)
                    .textFieldStyle(.plain)
                    .font(.system(size: DS.body))
                    .foregroundStyle(palette.text)
            }
            .padding(.horizontal, DS.sp12)
            .frame(height: DS.controlH)
            .background(Capsule().fill(palette.bg))
            .overlay(Capsule().stroke(palette.hairline, lineWidth: 1))
            .padding(DS.sp12)

            Rectangle().fill(palette.hairline).frame(height: 1)

            List {
                ForEach(filteredDicts, id: \.path) { d in
                    DictPickerRow(
                        title: d.title,
                        selected: model.selected == d.path,
                        palette: palette
                    ) {
                        onSelect(d)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(palette.surface)

            Rectangle().fill(palette.hairline).frame(height: 1)

            DictPickerFooter(
                title: "EPWING フォルダを追加…",
                systemImage: "folder.badge.plus",
                palette: palette,
                action: onAddFolder
            )
            DictPickerFooter(
                title: "MDict フォルダを追加…",
                systemImage: "folder.badge.plus",
                palette: palette,
                action: onAddMDictFolder
            )
        }
        .frame(width: 300, height: 392)
        .background(palette.surface)
    }
}

// MARK: - Content view

struct KeyMonitorView: NSViewRepresentable {
    let onKeyDown: (NSEvent) -> Bool

    func makeNSView(context: Context) -> KeyMonitorNSView {
        let view = KeyMonitorNSView()
        view.onKeyDown = onKeyDown
        return view
    }

    func updateNSView(_ nsView: KeyMonitorNSView, context: Context) {
        nsView.onKeyDown = onKeyDown
    }
}

final class KeyMonitorNSView: NSView {
    var onKeyDown: ((NSEvent) -> Bool)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitor()
        } else {
            removeMonitor()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { removeMonitor() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let onKeyDown = self.onKeyDown else { return event }
            return onKeyDown(event) ? nil : event
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}
