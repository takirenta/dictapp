import Foundation

/// One-time carry-over from the DictApp era (bundle id `local.hermes.dictapp`,
/// `Application Support/DictApp`). Keeps user settings, dictionary folders and the
/// full-text index cache when the app was renamed to Quirel.
enum Migration {
    private static let flagKey = "didMigrateFromDictApp"

    static func runIfNeeded() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: flagKey) { return }

        // 1. Preferences: copy every key of the old bundle-id domain that the new domain lacks.
        if let old = defaults.persistentDomain(forName: "local.hermes.dictapp"), !old.isEmpty {
            for (key, value) in old where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }

        // 2. Full-text index cache directory (rename in place keeps all .sqlite files).
        let fm = FileManager.default
        if let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let oldDir = base.appendingPathComponent("DictApp", isDirectory: true)
            let newDir = base.appendingPathComponent("Quirel", isDirectory: true)
            if fm.fileExists(atPath: oldDir.path), !fm.fileExists(atPath: newDir.path) {
                try? fm.moveItem(at: oldDir, to: newDir)
            }
        }

        defaults.set(true, forKey: flagKey)
    }
}
