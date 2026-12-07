// Opt-in audible cues for hands-free printing (#18). This maps what a batch is
// doing to a chime and/or a spoken phrase. Playing them is the app's job, so the
// wording and the Off / Chime / Spoken rules are testable on Linux.

import Foundation

public enum PrintCueMode: String, CaseIterable, Codable, Sendable {
    case off, chime, spoken

    public var title: String {
        switch self {
        case .off: return "Off"
        case .chime: return "Chimes"
        case .spoken: return "Chimes and spoken faults"
        }
    }

    public var detail: String {
        switch self {
        case .off: return "No sounds or speech."
        case .chime: return "A chime when a printed label is ready to cut and when a batch ends. A lower tone for faults."
        case .spoken: return "The same chimes, with the cut prompt, faults and batch result spoken aloud."
        }
    }
}

public enum PrintCueEvent: Equatable, Sendable {
    /// The printer confirmed a label and the batch now waits for the cut.
    /// `seconds` is the timed-cut wait, or nil when the operator advances manually.
    case cutDue(done: Int, total: Int, seconds: Int?)
    /// The last label was confirmed. `cutLast` is true when the operator cuts by hand.
    case batchComplete(finished: Int, cutLast: Bool)
    /// A tape mismatch, cover open, empty roll or unconfirmed print.
    case fault(String)
}

public struct PrintCue: Equatable, Sendable {
    public enum Sound: Equatable, Sendable { case chime, alert }

    public let sound: Sound
    public let speech: String?

    public init(sound: Sound, speech: String? = nil) {
        self.sound = sound
        self.speech = speech
    }
}

public enum PrintCueMapper {
    /// Nil means stay silent. Off never speaks or plays anything.
    public static func cue(for event: PrintCueEvent, mode: PrintCueMode) -> PrintCue? {
        guard mode != .off else { return nil }
        let speaks = mode == .spoken
        switch event {
        case .cutDue(let done, let total, let seconds):
            var phrase = "Printed \(done) of \(total). Cut now"
            if let seconds { phrase += ", \(seconds) \(seconds == 1 ? "second" : "seconds")" }
            return PrintCue(sound: .chime, speech: speaks ? phrase + "." : nil)
        case .batchComplete(let finished, let cutLast):
            var phrase = "Batch complete. \(finished) \(finished == 1 ? "label" : "labels")"
            phrase += cutLast ? ". Cut the last label." : "."
            return PrintCue(sound: .chime, speech: speaks ? phrase : nil)
        case .fault(let reason):
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            let spoken = trimmed.isEmpty ? "Printer fault." : "Printer fault. \(trimmed)"
            return PrintCue(sound: .alert, speech: speaks ? spoken : nil)
        }
    }
}
