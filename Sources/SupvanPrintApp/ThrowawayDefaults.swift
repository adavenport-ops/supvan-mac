#if os(macOS)
import Foundation

/// Preference suites that live for one test or one snapshot run.
///
/// A named suite lives in ~/Library/Preferences, and the preferences service writes its plist back
/// seconds after it is deleted, even after `removePersistentDomain` and a flush. So a throwaway suite is
/// an absolute path inside a folder of its own under the temporary directory, and `remove` deletes that
/// folder: with no folder to write into, nothing comes back. Measured on macOS 27 (PR #120 follow-up).
enum ThrowawayDefaults {
    /// Folders made by `suite(_:)` start with this, so `remove` never deletes anything else.
    static let folderPrefix = "supvan-defaults-"

    /// A fresh suite name for `UserDefaults(suiteName:)`: an absolute path in a new folder.
    static func suite(_ label: String) -> String {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(folderPrefix + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(label).path
    }

    /// Delete a suite made by `suite(_:)`, folder and all. A plain suite name is cleared and its plist
    /// deleted, best effort. Never pass the app's own domain.
    static func remove(_ name: String) {
        guard !name.isEmpty, name != Bundle.main.bundleIdentifier else { return }
        if name.hasPrefix("/") {
            let folder = URL(fileURLWithPath: name).deletingLastPathComponent()
            guard folder.lastPathComponent.hasPrefix(folderPrefix) else { return }
            try? FileManager.default.removeItem(at: folder)
            return
        }
        guard !name.contains("/") else { return }
        UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        CFPreferencesAppSynchronize(name as CFString)
        try? FileManager.default.removeItem(at: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(name).plist"))
    }
}
#endif
