#if os(macOS)
import AppIntents
import Foundation
import SupvanCore
import SupvanLabels
import UniformTypeIdentifiers

// Shortcuts actions. Two, deliberately: draw a proof, and put a request in the review list.
// Neither can queue or print: the person reviews the proof in Supvan Print, and printing is a
// separate action in the queue. Both run the same `LabelRequest` validation and the same
// `RequestInbox` idempotency as the request folder, so a request means the same thing wherever it
// came from, and asking twice with the same Request ID is one request.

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

    /// The proof as a PNG: one pixel per dot enlarged three times, ink black on white.
    static func file(for proof: LabelRequestProof) -> IntentFile {
        let stem = String(proof.name.unicodeScalars.map { u -> Character in
            (u >= "a" && u <= "z") || (u >= "A" && u <= "Z") || (u >= "0" && u <= "9") ? Character(u) : "-"
        }.prefix(40))
        return IntentFile(data: PNG.encode(proof.bitmap, scale: 3), filename: "label-proof-\(stem).png", type: .png)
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

struct SupvanPrintShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RequestLabelIntent(),
                    phrases: ["Request a label in \(.applicationName)", "Ask \(.applicationName) for a label"],
                    shortTitle: "Request a Label", systemImageName: "tray.and.arrow.down")
        AppShortcut(intent: PreviewLabelIntent(),
                    phrases: ["Preview a label in \(.applicationName)"],
                    shortTitle: "Preview Label", systemImageName: "eye")
    }
}
#endif
