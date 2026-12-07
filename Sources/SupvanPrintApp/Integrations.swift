#if os(macOS)
import AppKit
import SupvanLabels
import UserNotifications

// Ways in from the rest of macOS (#25): the Services menu ("Print as Label"
// on selected text), supvanprint:// links (Shortcuts "Open URLs"), and files
// opened from Finder, the Dock icon or `open -a`. Every path lands in a
// preview; nothing prints without Return or Print.

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    // Closing the workspace leaves the menu bar extra and global shortcut available.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        QuickLabelController.shared.app?.designer.prepareToClose() == .cancel ? .terminateCancel : .terminateNow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows visible: Bool) -> Bool {
        guard !visible, let app = QuickLabelController.shared.app else { return true }
        app.showWorkspace(app.workspacePage)
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        QuickLabelController.shared.app?.refreshBluetoothState()
        QuickLabelController.shared.app?.refreshPrintUsage()
        QuickLabelController.shared.app?.refreshHistory()
        QuickLabelController.shared.app?.refreshCachedTelemetry()
        QuickLabelController.shared.app?.refreshPersonalTemplates()
        if let inbox = QuickLabelController.shared.app?.requestInbox {
            inbox.reload()
            Task { await inbox.scanNow() }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(historyDidChange(_:)),
                                                           name: QueueStore.historyChanged, object: nil, suspensionBehavior: .deliverImmediately)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(handoverRequested(_:)),
                                                           name: PrinterHandoverCoordinator.handoverRequestedNotification, object: nil, suspensionBehavior: .deliverImmediately)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(handoverReleased(_:)),
                                                           name: PrinterHandoverCoordinator.handoverReleasedNotification, object: nil, suspensionBehavior: .deliverImmediately)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(requestsDidChange(_:)),
                                                           name: RequestInboxStore.changed, object: nil, suspensionBehavior: .deliverImmediately)
        NSApp.servicesProvider = ServiceProvider()
        NSUpdateDynamicServices()
        if !RuntimeEnvironment.isTesting, Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
        }
        // Resume checking a request folder the person chose in an earlier session.
        if !RuntimeEnvironment.isTesting { QuickLabelController.shared.app?.requestInbox.startWatching() }
    }

    /// An expiry reminder that arrives while the app is frontmost still shows.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .sound] }

    /// Clicking a reminder opens that label in History.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let target = SystemReminderClient.target(from: response.notification.request.content.userInfo)
        await MainActor.run { QuickLabelController.shared.app?.openHistory(target) }
    }

    @objc private func historyDidChange(_ notification: Notification) {
        Task { @MainActor in QuickLabelController.shared.app?.refreshHistory() }
    }

    /// A Shortcuts action (possibly run by a separate process) added to the request list.
    @objc private func requestsDidChange(_ notification: Notification) {
        Task { @MainActor in QuickLabelController.shared.app?.requestInbox.reload() }
    }

    @objc private func handoverRequested(_ notification: Notification) {
        Task { @MainActor in await QuickLabelController.shared.app?.handleHandoverRequested() }
    }

    @objc private func handoverReleased(_ notification: Notification) {
        Task { @MainActor in await QuickLabelController.shared.app?.handleHandoverReleased() }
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

    /// Services > Label Ideas: Describe a Label with ideas drawn for the selected text.
    @objc func labelIdeas(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            error.pointee = "No text was selected." as NSString
            return
        }
        MainActor.assumeIsolated {
            QuickLabelController.shared.app?.handle(.describe(text: String(text.prefix(500))))
        }
    }
}
#endif
