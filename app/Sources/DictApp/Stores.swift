import Foundation
import Combine

@MainActor
final class SearchHistoryStore: ObservableObject {
    static let shared = SearchHistoryStore()

    @Published private(set) var items: [HistoryItem] = []

    private let storageKey = "searchHistory"
    private let maxCount = 50

    init() {
        load()
    }

    func record(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if items.first?.query == q { return }
        items.removeAll { $0.query == q }
        items.insert(HistoryItem(query: q, date: Date(), count: nil), at: 0)
        if items.count > maxCount {
            items.removeLast(items.count - maxCount)
        }
        save()
    }

    func setCount(_ n: Int, for query: String) {
        guard let index = items.firstIndex(where: { $0.query == query }) else { return }
        guard items[index].count != n else { return }
        items[index].count = n
        save()
    }

    func remove(_ query: String) {
        guard items.contains(where: { $0.query == query }) else { return }
        items.removeAll { $0.query == query }
        save()
    }

    func clear() {
        guard !items.isEmpty else { return }
        items = []
        save()
    }

    private func load() {
        guard let json = UserDefaults.standard.string(forKey: storageKey),
              let data = json.data(using: .utf8) else {
            items = []
            return
        }
        if let decoded = try? JSONDecoder().decode([HistoryItem].self, from: data) {
            items = Array(decoded.filter { !$0.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.prefix(maxCount))
            return
        }
        if let legacy = try? JSONDecoder().decode([String].self, from: data) {
            let converted = legacy
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .prefix(maxCount)
                .map { HistoryItem(query: $0, date: nil, count: nil) }
            items = Array(converted)
            save()
        } else {
            items = []
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items),
           let json = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(json, forKey: storageKey)
        }
    }
}

@MainActor
final class FavoritesStore: ObservableObject {
    static let shared = FavoritesStore()

    @Published private(set) var items: [Favorite] = []

    private let storageKey = "favorites"
    private let defaults: UserDefaults
    private var hasLoadError = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    func contains(dict: String, heading: String) -> Bool {
        items.contains { $0.dict == dict && $0.heading == heading }
    }

    func toggle(_ fav: Favorite) {
        guard !hasLoadError else { return }
        if items.contains(where: { $0.id == fav.id }) {
            items.removeAll { $0.id == fav.id }
        } else {
            items.insert(fav, at: 0)
        }
        save()
    }

    func remove(id: String) {
        guard !hasLoadError else { return }
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        save()
    }

    func clear() {
        guard !hasLoadError else { return }
        guard !items.isEmpty else { return }
        items = []
        save()
    }

    private func load() {
        guard let raw = defaults.object(forKey: storageKey) else {
            items = []
            return
        }
        guard let json = raw as? String,
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([Favorite].self, from: data) else {
            // Preserve the unreadable snapshot under a separate key before anything can
            // overwrite the original value, and refuse to persist until it is resolved.
            hasLoadError = true
            let backupKey = "favorites.corrupt." + String(Int(Date().timeIntervalSince1970))
            if let json = raw as? String {
                defaults.set(json, forKey: backupKey)
            } else {
                defaults.set(raw, forKey: backupKey)
            }
            items = []
            return
        }
        items = decoded
    }

    private func save() {
        guard !hasLoadError else { return }
        if let data = try? JSONEncoder().encode(items),
           let json = String(data: data, encoding: .utf8) {
            defaults.set(json, forKey: storageKey)
        }
    }
}
