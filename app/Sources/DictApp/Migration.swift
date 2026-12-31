import Foundation

/// One-time carry-over from the DictApp era (bundle id `local.hermes.dictapp`,
/// `Application Support/DictApp`). Keeps user settings, dictionary folders and the
/// full-text index cache when the app was renamed to Quirel.
enum Migration {
    private static let flagKey = "didMigrateFromDictApp"
    private static let oldDefaultsDomain = "local.hermes.dictapp"

    static func runIfNeeded() {
        let defaults = UserDefaults.standard
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        runIfNeeded(defaults: defaults, baseDirectory: base)
    }

    static func runIfNeeded(
        defaults: UserDefaults,
        baseDirectory: URL?,
        oldDomainName: String = oldDefaultsDomain
    ) {
        if defaults.bool(forKey: flagKey) { return }
        var succeeded = true

        // 1. Preferences: copy every key of the old bundle-id domain that the new domain lacks.
        if let old = defaults.persistentDomain(forName: oldDomainName), !old.isEmpty {
            for (key, value) in old where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
            // Verify the copy actually landed; if not, retry on the next launch.
            if old.keys.contains(where: { defaults.object(forKey: $0) == nil }) {
                succeeded = false
            }
        }

        // 2. Full-text index cache directory (rename in place keeps all .sqlite files).
        if let base = baseDirectory {
            let fm = FileManager.default
            let oldDir = base.appendingPathComponent("DictApp", isDirectory: true)
            let newDir = base.appendingPathComponent("Quirel", isDirectory: true)
            if fm.fileExists(atPath: oldDir.path) {
                if !fm.fileExists(atPath: newDir.path) {
                    do {
                        try fm.moveItem(at: oldDir, to: newDir)
                    } catch {
                        succeeded = false
                    }
                } else {
                    // Destination occupied: leave the old folder and retry later.
                    succeeded = false
                }
                if fm.fileExists(atPath: oldDir.path) {
                    succeeded = false
                }
            }
        } else {
            // Without a base directory we cannot prove the old index folder is absent,
            // so leave the flag unset and retry on the next launch.
            succeeded = false
        }

        if succeeded {
            defaults.set(true, forKey: flagKey)
        }
    }
}
