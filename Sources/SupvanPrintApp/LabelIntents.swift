#if os(macOS)
import AppIntents
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
import UniformTypeIdentifiers

// Shortcuts and Siri actions. None can queue or print: the person reviews the proof in Supvan Print,
// and printing is a separate action in the queue.
// - Preview Label and Request a Label run the same `LabelRequest` validation and the same
//   `RequestInbox` idempotency as the request folder, so a request means the same thing wherever it
//   came from, and asking twice with the same Request ID is one request.
// - Suggest Label Ideas and Describe a Label put the `LabelIdeas` layer behind Siri: the first
//   returns proofs only and records nothing, the second opens Describe a Label with the ideas drawn.

/// Where the actions keep requests. Tests point it at a temporary directory.
enum LabelRequestEnvironment {
    static var inbox = RequestInbox(store: .applicationDefault)
}

/// A refusal in words Shortcuts can show.
struct LabelIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

enum LabelIntentCore {
    static func request(text: String, icon: String?, qr: String?, copies: Int, id: String?, requester: String?) throws -> LabelRequest {
        do {
            return try LabelRequest(id: id, requester: requester, text: text, icon: icon, qr: qr, copies: copies).validated()
        } catch {
            throw LabelIntentError(message: (error as? LabelRequestError)?.description ?? "\(error)")
        }
    }

    static func proof(for request: LabelRequest) throws -> LabelRequestProof {
        do { return try request.render() }
        catch { throw LabelIntentError(message: (error as? LabelRequestError)?.description ?? "\(error)") }
    }

    /// A file name stem from a label's name: ASCII letters and digits, anything else a hyphen.
    static func stem(_ name: String) -> String {
        String(name.unicodeScalars.map { u -> Character in
            (u >= "a" && u <= "z") || (u >= "A" && u <= "Z") || (u >= "0" && u <= "9") ? Character(u) : "-"
        }.prefix(40))
    }

    /// The proof as a PNG: one pixel per dot enlarged three times, ink black on white.
    static func file(for proof: LabelRequestProof) -> IntentFile {
        IntentFile(data: PNG.encode(proof.bitmap, scale: 3), filename: "label-proof-\(stem(proof.name)).png", type: .png)
    }

    static func preview(text: String, icon: String?, qr: String?) throws -> (proof: LabelRequestProof, file: IntentFile) {
        let proof = try proof(for: request(text: text, icon: icon, qr: qr, copies: 1, id: nil, requester: nil))
        return (proof, file(for: proof))
    }

    /// Record the request for review. Returns the sentence Shortcuts shows, and the proof.
    static func submit(text: String, icon: String?, qr: String?, copies: Int, id: String?, requester: String?,
                       inbox: RequestInbox = LabelRequestEnvironment.inbox) throws -> (message: String, proof: LabelRequestProof, file: IntentFile) {
        let request = try request(text: text, icon: icon, qr: qr, copies: copies, id: id, requester: requester)
        let proof = try proof(for: request)
        let message: String
        do {
            switch try inbox.submit(request, source: .shortcut) {
            case .queued(let entry):
                message = "“\(entry.summary)” is waiting for review in Supvan Print. Nothing prints until you add it to the queue and print it."
            case .duplicate(let entry):
                message = entry.alreadyReceivedNotice
            case .conflict(_, let reason):
                throw LabelIntentError(message: reason)
            }
        } catch let error as LabelIntentError {
            throw error
        } catch {
            throw LabelIntentError(message: (error as? InboxError)?.description ?? "\(error)")
        }
        // Tell a running copy of the app to reload its list.
        DistributedNotificationCenter.default().postNotificationName(RequestInboxStore.changed, object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
        return (message, proof, file(for: proof))
    }
}

struct PreviewLabelIntent: AppIntent {
    static let title: LocalizedStringResource = "Preview Label"
    static let description = IntentDescription(
        "Draws the proof of a label and returns it as an image. Nothing is queued or printed.",
        categoryName: "Labels")
    static let openAppWhenRun = false

    @Parameter(title: "Text", description: "Up to three lines and 200 characters.",
               inputOptions: String.IntentInputOptions(multiline: true))
    var text: String

    @Parameter(title: "Icon", description: "An icon name from the bundled catalogue, such as wheat or router.")
    var icon: String?

    @Parameter(title: "QR Code Text", description: "Text or a web address to draw as a QR code.")
    var qr: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Preview label \(\.$text)") {
            \.$icon
            \.$qr
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        let drawn = try LabelIntentCore.preview(text: text, icon: icon, qr: qr)
        return .result(value: drawn.file,
                       dialog: "Proof of “\(drawn.proof.name)”, \(drawn.proof.lengthMM) mm. Nothing was queued or printed.")
    }
}

struct RequestLabelIntent: AppIntent {
    static let title: LocalizedStringResource = "Request a Label"
    static let description = IntentDescription(
        "Puts a label request in Supvan Print for review. It prints nothing and adds nothing to the queue until you approve it.",
        categoryName: "Labels")
    static let openAppWhenRun = false

    @Parameter(title: "Text", description: "Up to three lines and 200 characters.",
               inputOptions: String.IntentInputOptions(multiline: true))
    var text: String

    @Parameter(title: "Icon", description: "An icon name from the bundled catalogue, such as wheat or router.")
    var icon: String?

    @Parameter(title: "QR Code Text", description: "Text or a web address to draw as a QR code.")
    var qr: String?

    @Parameter(title: "Copies", default: 1, inclusiveRange: (1, 50))   // LabelRequest.maxCopies; a literal is required here
    var copies: Int

    @Parameter(title: "Requested By", description: "Shown to whoever reviews the request.")
    var requester: String?

    @Parameter(title: "Request ID",
               description: "Asking again with the same ID is still one request. Leave empty for a new request each time.")
    var requestID: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Request label \(\.$text)") {
            \.$icon
            \.$qr
            \.$copies
            \.$requester
            \.$requestID
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        let result = try LabelIntentCore.submit(text: text, icon: icon, qr: qr, copies: copies, id: requestID, requester: requester)
        return .result(value: result.file, dialog: "\(result.message)")
    }
}

/// Label ideas for Siri and Shortcuts. Proofs only: nothing is recorded, queued or printed.
enum LabelIdeasIntentCore {
    /// The label the ideas are drawn on: the designer's current label when the app is running, else 50 mm tape.
    @MainActor
    static func currentLabel() -> (template: Template, profile: ProtocolProfile) {
        if let designer = QuickLabelController.shared.app?.designer { return (designer.template, designer.profile) }
        return (Template(name: "Label idea", lengthMM: 50, elements: [], tape: "continuous"), .eSeries)
    }

    /// A photo from Shortcuts as a file Vision can read, in a folder of its own for the caller to remove.
    static func temporaryCopy(of file: IntentFile) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-idea-photo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let named = (file.filename as NSString).pathExtension.lowercased()
        let ext = file.type?.preferredFilenameExtension ?? (named.isEmpty ? "jpg" : named)
        let url = folder.appendingPathComponent("photo").appendingPathExtension(ext)
        try file.data.write(to: url)
        return url
    }

    /// Ideas for loose words, a photo, or both. Returns the ideas, their PNG proofs and the sentence Siri says.
    static func ideas(description: String, photo: URL?, original: Template, profile: ProtocolProfile,
                      dateContext: LabelDateContext = .init(), limit: Int = 3) throws -> (ideas: [LabelIdea], files: [IntentFile], dialog: String) {
        let words = String(description.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        var hints = LabelIdeaHints()
        if let photo {
            do { hints = try PhotoLabelReader.hints(fromFile: photo) }
            catch { throw LabelIntentError(message: "Supvan Print could not read that photo. Use a JPEG, PNG, HEIC or PDF.") }
        }
        guard !words.isEmpty || !hints.isEmpty else {
            throw LabelIntentError(message: "Say what you are labelling, or give a photo with printed words on it.")
        }
        let ideas = LabelIdeas.suggest(words, hints: hints, on: original, profile: profile, dateContext: dateContext, limit: limit)
        guard !ideas.isEmpty else {
            throw LabelIntentError(message: "No ideas for that. Name the item, or put the exact wording in quotes.")
        }
        let files = ideas.enumerated().map { index, idea in
            IntentFile(data: PNG.encode(idea.preview, scale: 3),
                       filename: "label-idea-\(index + 1)-\(LabelIntentCore.stem(idea.draft.title.isEmpty ? idea.name : idea.draft.title)).png",
                       type: .png)
        }
        let subject = words.isEmpty ? "the photo" : "“\(words.count > 60 ? String(words.prefix(57)) + "…" : words)”"
        let count = ideas.count == 1 ? "One idea" : "\(ideas.count) ideas"
        let dialog = "\(count) for \(subject): \(ideas.map(\.name).joined(separator: ", ")). Nothing was queued or printed."
        return (ideas, files, dialog)
    }
}

struct SuggestLabelIdeasIntent: AppIntent {
    static let title: LocalizedStringResource = "Suggest Label Ideas"
    static let description = IntentDescription(
        "Suggests up to three label ideas from your words, a photo, or both, and returns their proofs. The photo is read on this Mac. Nothing is queued or printed.",
        categoryName: "Labels")
    static let openAppWhenRun = false

    @Parameter(title: "Description", description: "What you are labelling, in your own words. Quotes keep exact wording.")
    var details: String?

    @Parameter(title: "Photo", description: "A photo of the item or its packaging. It is read on this Mac and not kept.")
    var photo: IntentFile?

    static var parameterSummary: some ParameterSummary {
        Summary("Suggest label ideas for \(\.$details)") {
            \.$photo
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> & ProvidesDialog {
        let words = details?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if words.isEmpty && photo == nil { throw $details.needsValueError("What are you labelling?") }
        let photoURL = try photo.map(LabelIdeasIntentCore.temporaryCopy(of:))
        defer { if let photoURL { try? FileManager.default.removeItem(at: photoURL.deletingLastPathComponent()) } }
        let label = await LabelIdeasIntentCore.currentLabel()
        let result = try LabelIdeasIntentCore.ideas(description: words, photo: photoURL, original: label.template, profile: label.profile)
        return .result(value: result.files, dialog: "\(result.dialog)")
    }
}

struct DescribeLabelIntent: AppIntent {
    static let title: LocalizedStringResource = "Describe a Label"
    static let description = IntentDescription(
        "Opens Describe a Label in Supvan Print with ideas drawn for your words. Nothing is queued or printed until you choose.",
        categoryName: "Labels")
    static let openAppWhenRun = true

    @Parameter(title: "Description", description: "What you are labelling, in your own words. Quotes keep exact wording.")
    var details: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Describe a label: \(\.$details)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let words = details?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if words.isEmpty { throw $details.needsValueError("What are you labelling?") }
        guard let app = QuickLabelController.shared.app else {
            throw LabelIntentError(message: "Supvan Print is still starting. Try again in a moment.")
        }
        app.handle(.describe(text: words))
        return .result()
    }
}

struct SupvanPrintShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RequestLabelIntent(),
                    phrases: ["Request a label in \(.applicationName)", "Ask \(.applicationName) for a label"],
                    shortTitle: "Request a Label", systemImageName: "tray.and.arrow.down")
        AppShortcut(intent: PreviewLabelIntent(),
                    phrases: ["Preview a label in \(.applicationName)"],
                    shortTitle: "Preview Label", systemImageName: "eye")
        AppShortcut(intent: SuggestLabelIdeasIntent(),
                    phrases: ["Suggest label ideas in \(.applicationName)", "Get label ideas from \(.applicationName)"],
                    shortTitle: "Label Ideas", systemImageName: "lightbulb")
        AppShortcut(intent: DescribeLabelIntent(),
                    phrases: ["Describe a label in \(.applicationName)"],
                    shortTitle: "Describe a Label", systemImageName: "text.bubble")
    }
}
#endif
