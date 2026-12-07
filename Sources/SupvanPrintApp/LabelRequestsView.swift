#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SwiftUI

private enum RequestTime {
    static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm z"
        return formatter
    }()

    static func string(_ date: Date) -> String { formatter.string(from: date) }
}

/// Compact Queue notice: requests wait for review, or the request folder cannot be reached.
struct RequestQueueNoticeBanner: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var inbox: RequestInboxModel

    var body: some View {
        if inbox.pendingCount > 0 || inbox.isFolderUnavailable {
            HStack(spacing: 10) {
                Image(systemName: inbox.isFolderUnavailable ? "exclamationmark.triangle" : "tray.full")
                    .foregroundStyle(inbox.isFolderUnavailable ? Color.orange : Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    if inbox.pendingCount > 0 {
                        Text("\(inbox.pendingCount) label \(inbox.pendingCount == 1 ? "request" : "requests") awaiting review")
                            .font(.callout.weight(.medium))
                    }
                    if inbox.isFolderUnavailable {
                        Text("The request folder can’t be reached.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(inbox.pendingCount > 0 ? "Review Requests" : "Open Label Requests") { m.showRequestReview() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.4))
        }
    }
}

struct RequestStatusMenuItem: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var inbox: RequestInboxModel

    var body: some View {
        Button(inbox.pendingCount > 0
               ? "\(inbox.pendingCount) Label \(inbox.pendingCount == 1 ? "Request" : "Requests") to Review…"
               : "Label Requests…") { app.showRequestReview() }
    }
}

extension RequestInboxModel {
    var isFolderUnavailable: Bool {
        if case .unavailable = folder { return true }
        return false
    }
}

/// Review of label requests from the request folder, Shortcuts and opened files. Add to Queue and Decline
/// are the only actions; neither prints.
struct LabelRequestsSheet: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var inbox: RequestInboxModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Label Requests").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { m.showingRequestReview = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    RequestFolderSection(inbox: inbox)
                    messages
                    pendingSection
                    decisions
                    unusable
                    Text("Shortcuts has two actions from Supvan Print, Preview Label and Request a Label. A request made there joins this list and goes through the same checks.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
        }
        .frame(minWidth: 620, idealWidth: 680, minHeight: 520, idealHeight: 640)
        .onAppear { inbox.reload(); Task { await inbox.scanNow() } }
    }

    @ViewBuilder private var messages: some View {
        if let notice = inbox.notice {
            Label(notice, systemImage: "checkmark.circle").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let problem = inbox.problem {
            Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let proofProblem = inbox.proofProblem {
            Label(proofProblem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var pendingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(inbox.pending.isEmpty ? "Waiting for review" : "Waiting for review (\(inbox.pending.count))").font(.headline)
            if inbox.pending.isEmpty {
                Text("Nothing is waiting. A new request appears here after it has finished saving.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Add to Queue stages the exact proof shown. Nothing prints until you choose Print in the queue.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(inbox.pending) { entry in
                    RequestCard(inbox: inbox, entry: entry)
                    if entry.id != inbox.pending.last?.id { Divider() }
                }
            }
        }
    }

    @ViewBuilder private var decisions: some View {
        if !inbox.recent.isEmpty {
            DisclosureGroup("Earlier requests (\(inbox.recent.count))") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(inbox.recent) { entry in
                        HStack(alignment: .firstTextBaseline) {
                            Text(entry.summary).lineLimit(1)
                            Spacer()
                            Text(Self.outcome(entry)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder private var unusable: some View {
        if !inbox.unusable.isEmpty {
            DisclosureGroup("Files that could not be used (\(inbox.unusable.count))") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(inbox.unusable) { entry in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.fileName ?? "Unnamed file").font(.callout.weight(.medium))
                            if case .rejected(let reason) = entry.disposition {
                                Text(reason).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    Text("Fix the file and save it again. A corrected file is checked as a new request.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }
        }
    }

    static func outcome(_ entry: InboxEntry) -> String {
        let when = entry.decidedAt.map { " " + RequestTime.string($0) } ?? ""
        switch entry.disposition {
        case .staged: return "Added to queue" + when
        case .declined: return "Declined" + when
        case .withdrawn(let reason): return "Set aside: \(reason)"
        case .pending: return "Waiting"
        case .rejected: return "Not used"
        }
    }
}

private struct RequestFolderSection: View {
    @ObservedObject var inbox: RequestInboxModel

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                switch inbox.folder {
                case .none:
                    Text("Choose a folder where people can leave label requests: a shared folder, or one your own Shortcuts write to. Supvan Print reads only .supvanrequest files in it, shows each one here and adds nothing to the queue until you do. It makes no network connection.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Choose Folder…") { inbox.chooseFolder() }
                            .buttonStyle(.borderedProminent)
                    }
                case .ready(let url):
                    folderLine(url, icon: "folder")
                    Text(checkedLine).font(.caption).foregroundStyle(.secondary)
                    controls
                case .unavailable(let path, let problem):
                    folderLine(URL(fileURLWithPath: path), icon: "exclamationmark.triangle")
                    Label(problem.description, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Requests already received stay in the list, but nothing from this folder can be added to the queue until it can be read again.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    controls
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            Label("Request Folder", systemImage: "tray.and.arrow.down")
        }
    }

    private var checkedLine: String {
        if inbox.scanning { return "Checking…" }
        guard let when = inbox.lastScanAt else { return "Not checked yet." }
        var parts = ["Last checked \(RequestTime.string(when))"]
        if let report = inbox.lastReport {
            if !report.waiting.isEmpty { parts.append("\(report.waiting.count) still being saved") }
            if report.truncated { parts.append("more files than one check reads") }
        }
        return parts.joined(separator: " · ")
    }

    private func folderLine(_ url: URL, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(.secondary).accessibilityHidden(true)
            Text((url.path as NSString).abbreviatingWithTildeInPath)
                .font(.callout.monospaced())
                .lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 8) {
            Button("Check Now") { Task { await inbox.scanNow() } }
                .disabled(inbox.scanning)
            Button("Change…") { inbox.chooseFolder() }
            if case .ready(let url) = inbox.folder {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Button("Stop Using Folder", role: .destructive) { inbox.stopUsingFolder() }
        }
        .controlSize(.small)
        Toggle("Check for new requests automatically", isOn: $inbox.watching)
        Toggle("Write proofs to a “Proofs” folder inside it", isOn: $inbox.writesProofs)
        Text("Each request gets a PNG of its proof and a small status file, so the person who asked can see what happened. Stopping never changes the files in the folder.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct RequestCard: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var inbox: RequestInboxModel
    let entry: InboxEntry
    @State private var proof: LabelRequestProof?

    var body: some View {
        let problem = inbox.addProblem(for: entry)
        let layout = LabelLayout(labelLengthMM: entry.lengthMM, profile: m.profile)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.summary).font(.headline).lineLimit(2)
                Spacer()
                Text(specs).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            Text(origin).font(.caption).foregroundStyle(.secondary)
            if let proof {
                ScrollView(.horizontal, showsIndicators: false) {
                    DotsImage(bitmap: proof.bitmap, printed: try? layout.printedDots(for: proof.bitmap),
                              pointsPerDot: min(2.0, max(0.5, 480.0 / CGFloat(max(1, proof.bitmap.width)))))
                        .padding(6)
                        .background(Color(nsColor: .underPageBackgroundColor), in: RoundedRectangle(cornerRadius: 4))
                        .accessibilityLabel("Proof of \(entry.summary), \(entry.lengthMM) millimetres")
                }
                ForEach(proof.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            } else {
                Label("This label can no longer be drawn.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if entry.sourceMissing {
                Label("The file is no longer in the folder. It can still be reviewed.", systemImage: "questionmark.folder")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                if let digest = entry.proofDigest {
                    Text("Proof \(digest.prefix(12))…").font(.caption.monospaced()).foregroundStyle(.secondary).help(digest)
                }
                Spacer()
                Button("Decline", role: .destructive) { inbox.decline(entry) }
                Button("Add to Queue") { inbox.addToQueue(entry) }
                    .buttonStyle(.borderedProminent)
                    .disabled(problem != nil || proof == nil)
                    .help(problem ?? "Stage this exact proof in the print queue. Nothing prints.")
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: entry.proofDigest) { proof = inbox.proof(for: entry) }
    }

    private var specs: String {
        let tape = proof?.tape.map { TapePreflight.name(of: $0) }
        return ["\(entry.lengthMM) mm", "\(entry.copies) \(entry.copies == 1 ? "copy" : "copies")", tape].compactMap { $0 }.joined(separator: " · ")
    }

    private var origin: String {
        let who = entry.requester.map { "From \($0)" }
        let how: String
        switch entry.source {
        case .folder: how = entry.fileName.map { "file “\($0)”" } ?? "request folder"
        case .shortcut: how = "Shortcuts"
        case .opened: how = entry.fileName.map { "opened file “\($0)”" } ?? "opened file"
        }
        return who.map { "\($0) · \(how)" } ?? "Via \(how)"
    }
}
#endif
