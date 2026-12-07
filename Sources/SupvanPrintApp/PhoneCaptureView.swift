#if os(macOS)
import AppKit
import SwiftUI
import SupvanCore
import SupvanLabels
import UniformTypeIdentifiers

/// Phone capture: get the offline capture page onto a phone, then open the list it sends back, review
/// every item, and add the labels to the queue. Staging never prints.
struct PhoneCaptureView: View {
    @StateObject private var model: PhoneCaptureModel
    private let initialFile: URL?
    private let profile: ProtocolProfile
    private let gapMM: Int
    private let enqueue: ([LabelBatch.Label], TapeKind) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var inboxNote: String?
    @State private var staging = false
    @State private var stagingProblem: String?
    @State private var saveNote: String?

    init(model: PhoneCaptureModel, initialFile: URL? = nil, profile: ProtocolProfile, gapMM: Int,
         enqueue: @escaping ([LabelBatch.Label], TapeKind) -> Void) {
        _model = StateObject(wrappedValue: model)
        self.initialFile = initialFile
        self.profile = profile
        self.gapMM = gapMM
        self.enqueue = enqueue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.phase {
            case .start: startView
            case .failed(let message): failedView(message)
            case .review: reviewView
            }
        }
        .padding(22)
        .frame(width: 620)
        .disabled(staging)
        .interactiveDismissDisabled(staging)
        .onAppear { if let initialFile, model.phase == .start, model.request == nil { model.load(url: initialFile) } }
    }

    // MARK: Start

    private var startView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Phone capture").font(.title2.bold())
            Text("List what needs a label while you walk around, then bring the list here. Nothing is sent over a network, and nothing prints until you print from the queue.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                step(1, "Put the capture page on your phone",
                     "Save it, then move it with AirDrop, Files, a cable or a shared folder. It is one small file that works without internet.") {
                    Button("Save Capture Page…") { saveCapturePage() }
                }
                step(2, "Add items on the phone",
                     "Open the page, add each item with how many labels it needs, then tap Share or save file.") { EmptyView() }
                step(3, "Open the list here",
                     "Choose the file the phone made. You will see every item before anything is added.") {
                    Button("Choose List File…") { chooseList() }.keyboardShortcut(.defaultAction)
                }
            }
            if let saveNote { Text(saveNote).font(.callout).foregroundStyle(.secondary) }
            Text("No page on your phone? Type one item per line in any notes app, like “Smoked Paprika, 2” or “Oregano x3”, save it as a text file and choose it above.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
    }

    private func step<Actions: View>(_ number: Int, _ title: String, _ detail: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)").font(.headline.monospacedDigit())
                .frame(width: 26, height: 26)
                .background(.quaternary, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                actions().padding(.top, 2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func saveCapturePage() {
        let panel = NSSavePanel()
        panel.title = "Save Capture Page"
        panel.message = "Move this file to your phone. It runs in the phone’s browser with no internet."
        panel.nameFieldStringValue = PhoneCaptureModel.capturePageName
        panel.allowedContentTypes = [.html]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try PhoneCaptureModel.capturePageData().write(to: url, options: .atomic)
            saveNote = "Saved “\(url.lastPathComponent)”. It works offline; no account is needed."
        } catch {
            saveNote = "Could not save the page: \(error.localizedDescription)"
        }
    }

    private func chooseList() {
        let panel = NSOpenPanel()
        panel.title = "Open Capture Manifest"
        panel.message = "Choose the list file from your phone, or a text list."
        panel.allowedContentTypes = [.json, .plainText, .commaSeparatedText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.load(url: url)
    }

    // MARK: Failed

    private func failedView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("This list can’t be opened").font(.title2.bold())
            ProblemBar(problems: [message])
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Choose Another File…") { chooseList() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Review

    @ViewBuilder private var reviewView: some View {
        if let request = model.request, let plan = model.plan {
            let index = selectedIndex(in: request)
            VStack(alignment: .leading, spacing: 4) {
                Text(request.title).font(.title2.bold()).lineLimit(2)
                Text(provenance).font(.callout).foregroundStyle(.secondary)
            }
            List(selection: $model.selection) {
                ForEach(request.items) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name).lineLimit(1)
                            if item.date != nil || item.note != nil {
                                Text([item.date, item.note].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        Text("×\(item.quantity)").font(.body.monospacedDigit().weight(.semibold))
                            .accessibilityLabel("\(item.quantity) \(item.quantity == 1 ? "label" : "labels")")
                    }
                    .tag(item.id)
                }
            }
            .frame(height: 170)
            .accessibilityLabel("Items in the list")

            preview(plan: plan, index: index)

            HStack {
                Picker("Length", selection: $model.lengthChoice) {
                    Text("Fit to text").tag(PhoneCaptureModel.LengthChoice.automatic)
                    Text("Same length").tag(PhoneCaptureModel.LengthChoice.fixed)
                }
                .pickerStyle(.segmented).fixedSize()
                if model.lengthChoice == .fixed {
                    Stepper("\(model.fixedLengthMM) mm", value: $model.fixedLengthMM, in: 20...120, step: 5).monospacedDigit()
                }
                Spacer()
                let estimate = plan.estimate(gapMM: gapMM)
                Text("\(estimate.labels) \(estimate.labels == 1 ? "label" : "labels") · est. \(estimate.tapeMM) mm")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.callout)

            ForEach(model.notices, id: \.self) { notice in
                Label(notice, systemImage: "arrow.triangle.merge").font(.callout).foregroundStyle(.secondary)
            }
            if let before = model.stagedBeforeText {
                Label(before, systemImage: "exclamationmark.circle").font(.callout)
                if case .alreadyStaged = model.ledgerStatus {
                    Toggle("Stage again", isOn: $model.stageAgain).toggleStyle(.checkbox)
                }
            }
            if let warning = model.ledgerWarning { ProblemBar(problems: [warning]) }
            if let stagingProblem { ProblemBar(problems: [stagingProblem]) }
            if let inboxNote { Text(inboxNote).font(.callout).foregroundStyle(.secondary) }

            HStack {
                Button("Choose Another…") { stagingProblem = nil; inboxNote = nil; chooseList() }
                Button(model.selection.isEmpty ? "Save as Label Requests…" : "Save \(model.selectedItemCount) as Label Requests…") { saveAsInboxRequests() }
                    .help("Write each item as a single-label request file for the label request inbox. Select items to send only those.")
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(staging ? "Preparing…" : "Add to Queue") { stage() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canStage || staging)
                    .help(model.blockedAsRepeat ? "Already staged. Tick Stage again to add it once more." : "Add these labels to the queue. Nothing prints yet.")
            }
        }
    }

    private var provenance: String {
        [model.createdText.map { "Written \($0)" }, model.fileName].compactMap { $0 }.joined(separator: " · ")
    }

    /// The preview follows the first selected item, or the first item.
    private func selectedIndex(in request: CaptureManifest) -> Int {
        request.items.firstIndex { model.selection.contains($0.id) } ?? 0
    }

    private func saveAsInboxRequests() {
        let panel = NSOpenPanel()
        panel.title = "Save as Label Requests"
        panel.message = "Choose the folder your label request inbox reads. Each item is written as its own .supvanrequest file; nothing is queued or printed."
        panel.prompt = "Save Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do { inboxNote = try model.writeInboxRequests(to: folder).summary }
        catch { inboxNote = String(describing: error) }
    }

    @ViewBuilder private func preview(plan: HouseholdKitPlan, index: Int) -> some View {
        switch Result(catching: { try plan.render(at: index) }) {
        case .success(let label):
            let proof = label.preview(for: profile)
            DotsImage(bitmap: proof.page, printed: proof.printed, pointsPerDot: min(1, 560 / CGFloat(max(1, proof.page.width))))
                .frame(maxWidth: .infinity, minHeight: 108)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("Preview of \(label.name)")
            if !proof.warnings.isEmpty { ProblemBar(problems: proof.warnings) }
        case .failure(let error):
            ProblemBar(problems: [String(describing: error)])
        }
    }

    private func stage() {
        staging = true
        stagingProblem = nil
        Task {
            defer { staging = false }
            do {
                let note = try await model.stage(into: enqueue)
                if let note { NSLog("Phone capture: %@", note) }
                dismiss()
            } catch {
                stagingProblem = String(describing: error)
            }
        }
    }
}
#endif
