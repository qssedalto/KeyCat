import Foundation

/// Legacy paths are deliberately retained only to keep existing SQLite data, permissions
/// and external-volume archives readable during the brand transition.
enum DeskCatLegacy {
    static func migratePreferences() {
        let defaults = UserDefaults.standard
        let domain = Bundle.main.bundleIdentifier ?? "com.local.keycat"
        let existing = defaults.persistentDomain(forName: domain) ?? [:]
        for (key, value) in existing where key.hasPrefix("keycat") {
            let renamed = "deskcat" + String(key.dropFirst("keycat".count))
            if defaults.object(forKey: renamed) == nil { defaults.set(value, forKey: renamed) }
        }
    }

    static func supportFile(_ name: String) -> URL {
        let fm = FileManager.default
        let parent = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let current = parent.appendingPathComponent("DeskCat", isDirectory: true)
        let previous = parent.appendingPathComponent("KeyCat", isDirectory: true)
        // Never create a parallel empty database if the existing SSD-backed folder is available.
        if !fm.fileExists(atPath: current.path), fm.fileExists(atPath: previous.path) {
            try? fm.createSymbolicLink(at: current, withDestinationURL: previous)
        }
        let directory = fm.fileExists(atPath: current.path) ? current :
            (fm.fileExists(atPath: previous.path) ? previous : current)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent(name)
        if name.hasPrefix("DeskCat"), !fm.fileExists(atPath: target.path) {
            let old = directory.appendingPathComponent("KeyCat" + String(name.dropFirst("DeskCat".count)))
            if fm.fileExists(atPath: old.path) { return old }
        }
        return target
    }

    static var originalsRoot: URL {
        let base = "/Volumes/Macintosh SSD/项目/Backup.localized/"
        let suffix = "/A43AD783-E8DC-425E-B7AD-BB528B145860/ClipboardOriginals"
        let current = URL(fileURLWithPath: base + "DeskCat/DeskCat Backups" + suffix, isDirectory: true)
        let old = URL(fileURLWithPath: base + "KeyCat/KeyCat Backups" + suffix, isDirectory: true)
        return FileManager.default.fileExists(atPath: old.deletingLastPathComponent().path) ? old : current
    }
}
