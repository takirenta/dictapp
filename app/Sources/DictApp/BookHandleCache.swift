import Foundation
import CEBP

/// Keeps libeb book handles open across searches: `book_open` for ~150 EPWING books costs ~0.15s
/// per search and is pure overhead. All access happens while `DictModel.ebLock` is held.
final class BookHandleCache: @unchecked Sendable {
    static let shared = BookHandleCache()
    private var map: [String: UnsafeMutableRawPointer] = [:]

    /// Must be called with `DictModel.ebLock` held.
    func get(_ path: String) -> UnsafeMutableRawPointer? {
        if let h = map[path] { return h }
        guard let h = book_open(path) else { return nil }
        map[path] = h
        return h
    }
}
