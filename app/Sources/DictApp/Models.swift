import Foundation

enum Segment: Sendable {
    case text(String)
    case ref(String)
    case image(Data)
}

struct Hit: Identifiable, Sendable {
    let id = UUID()
    let heading: String
    let segments: [Segment]
    let dictTitle: String
    /// True when the hit only matched the article body (EPWING 条件検索 / ユーザー辞書の本文一致).
    /// Used to list body-only candidates after the headword matches.
    let fromBody: Bool

    init(heading: String, segments: [Segment], dictTitle: String, fromBody: Bool = false) {
        self.heading = heading
        self.segments = segments
        self.dictTitle = dictTitle
        self.fromBody = fromBody
    }
}

struct Candidate: Identifiable {
    let heading: String
    let hits: [Hit]

    var id: String { heading }
    var display: String { hits.first.map { NoteWriter.displayHeading($0.heading) } ?? heading }
}

enum DictionaryKind {
    case epwing, mdict, userDict
}

struct DictInfo: Identifiable, Hashable, Sendable {
    let id = UUID()
    let path: String
    let title: String

    var kind: DictionaryKind {
        switch (path as NSString).pathExtension.lowercased() {
        case "mdx": return .mdict
        case "usrdict": return .userDict
        default: return .epwing
        }
    }

    var isMDict: Bool { kind == .mdict }
}

struct AllSearchResult: Sendable {
    let hits: [Hit]
    let booksWithHits: Int
}

enum FullTextBuildResult: Sendable {
    case success(Int)
    case failure(String)
}

struct HistoryItem: Codable, Identifiable, Equatable {
    var id: String { query }
    let query: String
    var date: Date?
    var count: Int?
}

struct Favorite: Codable, Identifiable, Equatable {
    var id: String { "\(dict.utf8.count):\(dict)|\(heading.utf8.count):\(heading)" }
    let heading: String
    let dict: String
    let body: String
    let added: Date
}

struct PaletteCandidate: Identifiable {
    var id: String { heading }
    let heading: String
    let hits: [Hit]

    var display: String { hits.first.map { NoteWriter.displayHeading($0.heading) } ?? heading }
}
