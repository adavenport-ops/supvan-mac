#if os(macOS)
import Foundation

/// Preference suites that live for one run: tests and the snapshot renderer.
///
/// `removePersistentDomain(forName:)` clears a suite's values but leaves its file in
/// ~/Library/Preferences, so every test run used to leave a plist behind. `remove` clears the
/// values, flushes them, and deletes the file. Never call it with the app's own domain.
enum ThrowawayDefaults {
    /// Where macOS keeps a suite's values for an unsandboxed process.
    static func plistURL(forSuite name: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences", isDirectory: true)
            .appendingPathComponent("\(name).plist")
    }

    /// Clear a throwaway suite and delete its plist. Safe for a suite that was never written.
    static func remove(_ name: String) {
        guard !name.isEmpty, !name.contains("/"), name != Bundle.main.bundleIdentifier else { return }
        UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        CFPreferencesAppSynchronize(name as CFString)
        try? FileManager.default.removeItem(at: plistURL(forSuite: name))
    }
}
#endif
