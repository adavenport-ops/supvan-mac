#if os(macOS)
import AppKit
import AVFoundation
import Foundation
import SupvanLabels
import UserNotifications

// Adapters from the pure cue and reminder models to macOS. Tests and snapshots
// use the silent and disabled versions, and the app model only reaches the real
// ones when it runs as the packaged app.

/// Plays what `PrintCueMapper` chose. `stop()` silences speech in progress.
@MainActor
protocol PrintCueOutput: AnyObject {
    func play(_ cue: PrintCue)
    func stop()
}

@MainActor
final class SilentCueOutput: PrintCueOutput {
    func play(_ cue: PrintCue) {}
    func stop() {}
}

@MainActor
final class SystemCueOutput: PrintCueOutput {
    private var synthesizer: AVSpeechSynthesizer?
    private var sounds: [NSSound] = []

    func play(_ cue: PrintCue) {
        // A new cue replaces any phrase still being spoken.
        synthesizer?.stopSpeaking(at: .immediate)
        let name: NSSound.Name = cue.sound == .chime ? "Glass" : "Basso"
        if let sound = NSSound(named: name) {
            sounds.removeAll { !$0.isPlaying }
            sounds.append(sound)
            sound.play()
        }
        guard let speech = cue.speech else { return }
        let synthesizer = self.synthesizer ?? AVSpeechSynthesizer()
        self.synthesizer = synthesizer
        synthesizer.speak(AVSpeechUtterance(string: speech))
    }

    func stop() {
        synthesizer?.stopSpeaking(at: .immediate)
        for sound in sounds { sound.stop() }
        sounds.removeAll()
    }
}

/// Whether this process is a unit-test host. Real notification and speech
/// services are never used there, even when a test builds a persisting model.
enum RuntimeEnvironment {
    static var isTesting: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
    }
}

/// The only place that touches `UNUserNotificationCenter`. The notification
/// identifier is the reminder's deterministic ID, so adding it again replaces it.
struct SystemReminderClient: ReminderNotificationClient {
    static let historyBatchKey = "historyBatch"
    static let historyPositionKey = "historyPosition"

    /// Built without contacting the notification centre, so it can be inspected in tests.
    static func request(for reminder: ExpiryReminder, history: ReminderHistoryTarget?) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Label expiry reminder"
        content.body = reminder.body
        content.sound = .default
        var info: [String: Any] = ["reminderID": reminder.id]
        if let history {
            info[historyBatchKey] = history.batch.uuidString
            info[historyPositionKey] = history.position
        }
        content.userInfo = info
        let trigger = UNCalendarNotificationTrigger(dateMatching: reminder.fire, repeats: false)
        return UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger)
    }

    static func target(from userInfo: [AnyHashable: Any]) -> ReminderHistoryTarget? {
        guard let text = userInfo[historyBatchKey] as? String, let batch = UUID(uuidString: text),
              let position = userInfo[historyPositionKey] as? Int else { return nil }
        return ReminderHistoryTarget(batch: batch, position: position)
    }

    func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional: return true
        case .denied: return false
        default: return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        }
    }

    func schedule(_ reminder: ExpiryReminder, history: ReminderHistoryTarget?) async throws {
        try await UNUserNotificationCenter.current().add(Self.request(for: reminder, history: history))
    }

    func cancel(ids: [String]) async {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }
}
#endif
