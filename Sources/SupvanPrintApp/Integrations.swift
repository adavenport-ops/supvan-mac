#if os(macOS)
import AppKit
import SupvanLabels

// Ways in from the rest of macOS (#25): the Services menu ("Print as Label"
// on selected text), supvanprint:// links (Shortcuts "Open URLs"), and files
// opened from Finder, the Dock icon or `open -a`. Every path lands in a
// preview; nothing prints without Return or Print.

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = ServiceProvider()
        NSUpdateDynamicServices()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            guard let app = QuickLabelController.shared.app else { return }
            for u in urls where !u.isFileURL {
                if let link = AppLink(u) { app.handle(link) } else { app.message = "Unknown link: \(u.absoluteString)" }
            }
            let files = urls.filter(\.isFileURL)
            if !files.isEmpty { app.open(files) }
        }
    }
}

/// Named in Info.plist under NSServices (NSMessage printAsLabel).
final class ServiceProvider: NSObject {
    @objc func printAsLabel(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            error.pointee = "No text was selected." as NSString
            return
        }
        MainActor.assumeIsolated {
            QuickLabelController.shared.app?.handle(.quick(text: String(text.prefix(200)), icon: nil))
        }
    }
}
#endif
