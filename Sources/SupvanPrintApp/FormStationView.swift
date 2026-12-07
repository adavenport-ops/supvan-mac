#if os(macOS)
import SwiftUI
import SupvanCore
import SupvanLabels

/// Fill and Print Form: a saved template with its layout locked. Operators change the named fields,
/// review the rendered dots and copies, then add to the queue. Editing the layout is a separate route.
struct FormStationView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: FormStationModel

    init(reference: String?, library: PersonalTemplateLibrary) {
        _model = StateObject(wrappedValue: FormStationModel(library: library, initial: reference))
    }

    /// For snapshots and tests that start from a prepared model.
    init(model: FormStationModel) {
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 240)
            Divider()
            detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 900, height: 640)
        .onAppear { model.reloadChoices() }
    }

    // MARK: Template list

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Fill and Print Form").font(.title3.bold())
            TextField("Search templates", text: $model.query)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Search templates")
            List(selection: Binding(get: { model.selection }, set: { model.select($0) })) {
                let mine = model.visibleChoices.filter { $0.source == .personal }
                let examples = model.visibleChoices.filter { $0.source == .example }
                if !mine.isEmpty {
                    Section("My Templates") { ForEach(mine) { row($0) } }
                }
                if !examples.isEmpty {
                    Section("Examples") { ForEach(examples) { row($0) } }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if model.visibleChoices.isEmpty { Text("No templates match.").foregroundStyle(.secondary) }
            }
            Button { app.openPatchPanelStrip() } label: {
                Label("New Patch Panel Strip…", systemImage: "ruler")
            }
            .buttonStyle(.link)
            .help("Make a graduated strip for a patch panel from your port spacing and printable width")
        }
        .padding(12)
    }

    private func row(_ choice: FormStationModel.Choice) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if choice.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Pinned") }
                Text(choice.name).lineLimit(1)
            }
            Text("\(choice.lengthMM) mm · \(choice.fieldCount) \(choice.fieldCount == 1 ? "field" : "fields")")
                .font(.caption).foregroundStyle(.secondary)
        }
        .tag(choice.id)
        .accessibilityElement(children: .combine)
    }

    // MARK: Form

    @ViewBuilder private var detail: some View {
        if let problem = model.loadProblem {
            ProblemBar(problems: [problem]).padding(18)
        } else if let station = model.station {
            form(station)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "text.badge.checkmark").font(.largeTitle).foregroundStyle(.secondary)
                Text("Choose a template").font(.headline)
                Text("Pick a saved template to fill in its fields. Its layout stays locked here.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let notice = model.notice { Text(notice).foregroundStyle(.orange).padding(.top, 6) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(40)
        }
    }

    private func form(_ station: FormStation) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(station.template.name).font(.title2.bold())
                if let summary = station.template.summary { Text(summary).foregroundStyle(.secondary) }
            }
            proof
            if !station.templateProblems.isEmpty {
                ProblemBar(problems: station.templateProblems)
            } else {
                fields(station)
            }
            Spacer(minLength: 0)
            summaryAndProblems(station)
            footer(station)
        }
        .padding(18)
    }

    private var proof: some View {
        let label = model.proofLabel
        return VStack(alignment: .leading, spacing: 6) {
            if let label {
                let shown = label.preview(for: app.profile)
                let width = CGFloat(max(1, shown.page.width))
                let scale = max(0.5, min(1, 600 / width))
                ScrollView(.horizontal, showsIndicators: width * scale > 600) {
                    DotsImage(bitmap: shown.page, printed: shown.printed, pointsPerDot: scale)
                        .padding(8)
                }
                .frame(maxWidth: .infinity, minHeight: 112 * scale + 16, maxHeight: 112 * scale + 24)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .topTrailing) {
                    if model.review?.label == nil {
                        Text("Draft").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 2)
                            .background(.orange.opacity(0.85), in: Capsule()).foregroundStyle(.white).padding(6)
                    }
                }
                .accessibilityLabel(model.review?.label == nil ? "Draft preview, fields incomplete" : "Preview of \(label.name)")
                Text("\(model.station?.template.lengthMM ?? 0) mm long · \(shown.page.width) × \(shown.page.height) dots as sent to the printer")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func fields(_ station: FormStation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if station.fields.isEmpty {
                Text("This template has no fields. You can still choose copies and add it to the queue.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), alignment: .top)], alignment: .leading, spacing: 10) {
                        ForEach(station.fields) { field in fieldRow(field) }
                    }
                    .padding(.trailing, 6)
                }
                .frame(maxHeight: 190)
            }
            DisclosureGroup("Locked layers (\(station.layers.count))") {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(station.layers) { layer in
                        Label {
                            Text("\(layer.number). \(layer.kind): \(layer.summary)")
                            + Text(layer.followsFields ? "  ← \(layer.fields.map { FormStation.title(for: $0) }.joined(separator: ", "))" : "")
                                .foregroundColor(.secondary)
                        } icon: {
                            Image(systemName: layer.followsFields ? "text.cursor" : "lock.fill").foregroundStyle(.secondary)
                        }
                        .font(.caption)
                    }
                    Text("Position, size and style of every layer are fixed here. Fields only change what a layer says.")
                        .font(.caption).foregroundStyle(.secondary).padding(.top, 2)
                }
                .padding(.top, 4)
            }
            .font(.callout)
            if let automatic = model.review?.automaticDates, !automatic.isEmpty {
                Text("Set by the template: " + automatic.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func fieldRow(_ field: FormStation.Field) -> some View {
        let error = model.review?.fieldErrors[field.name]
        return VStack(alignment: .leading, spacing: 3) {
            Text(field.title).font(.callout.weight(.medium))
            TextField(field.title, text: Binding(get: { model.values[field.name] ?? "" },
                                                 set: { model.values[field.name] = $0 }),
                      prompt: Text(field.example.map { "e.g. \($0)" } ?? ""))
                .textFieldStyle(.roundedBorder)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(error == nil ? Color.clear : Color.red, lineWidth: 1))
                .accessibilityLabel(field.title)
                .accessibilityHint(field.feedsCode ? "Also encoded in a QR code or barcode" : "")
            if field.mayBeBlank {
                Toggle("Leave blank", isOn: Binding(get: { model.blankAllowed.contains(field.name) },
                                                    set: { on in if on { model.blankAllowed.insert(field.name) } else { model.blankAllowed.remove(field.name) } }))
                    .toggleStyle(.checkbox).font(.caption)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func summaryAndProblems(_ station: FormStation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Copies").font(.callout.weight(.medium))
                TextField("Copies", text: $model.copiesText).frame(width: 54).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Copies")
                Stepper("Copies", value: Binding(get: { model.copies ?? 1 }, set: { model.copiesText = String($0) }),
                        in: FormStation.copiesRange).labelsHidden()
                if let review = model.review, model.copiesProblem == nil {
                    let estimate = review.estimate(gapMM: app.estimatedGapMM)
                    Text("\(estimate.labels) \(estimate.labels == 1 ? "label" : "labels") · about \(estimate.tapeMM) mm of tape")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
            }
            if let copies = model.copiesProblem { Text(copies).font(.caption).foregroundStyle(.red) }
            if let notice = model.notice { Label(notice, systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.orange).font(.callout) }
            if let review = model.review {
                if review.errors.isEmpty { ProblemBar(problems: review.warnings) }
                else {
                    // Field errors are shown on their inputs; only list the rest here.
                    let general = review.errors.filter { !review.fieldErrors.values.contains($0) }
                    Label { Text(general.isEmpty ? "Fix the marked fields to add this label." : general.joined(separator: "\n")).textSelection(.enabled) } icon: {
                        Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
                    }
                    .font(.callout)
                }
            }
        }
    }

    private func footer(_ station: FormStation) -> some View {
        HStack {
            Button {
                if let reference = model.selection { app.editFormStationOriginal(reference) }
            } label: { Label("Edit Original in Designer…", systemImage: "pencil.and.ruler") }
            .help("Opens the saved template in the Designer. This form never changes it.")
            Spacer()
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Add to Queue") {
                if model.stage(into: { labels, tape in app.add(rendered: labels, requiredTape: tape) }) {
                    dismiss()
                    app.showWorkspace(.queue)
                }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .buttonStyle(.borderedProminent)
            .disabled(!model.canStage)
            .help(model.canStage ? "Add this label to the queue. Nothing prints until you print from the queue." : "Fix the marked fields first.")
        }
    }
}
#endif
