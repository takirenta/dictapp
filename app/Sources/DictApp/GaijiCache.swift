import Foundation

/// `gaiji_png` does libeb font setup + bitmap fetch + PNG encode on every call, and the same
/// glyph codes repeat hundreds of times within one search (plus again on every later search),
/// so the PNG bytes are cached per dictionary title + glyph code.
final class GaijiCache: @unchecked Sendable {
    static let shared = GaijiCache()
    private let lock = NSLock()
    private var map: [String: Data] = [:]

    func data(key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return map[key]
    }

    func store(key: String, _ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        if map.count > 50_000 { map.removeAll(keepingCapacity: false) }
        map[key] = data
    }
}
