#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

/// Formatting that stays out of the model: local time with its zone, and money in the owner's currency.
enum DrawerFormat {
    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm zzz"
        return formatter.string(from: date)
    }

    /// `minorUnits` may be fractional (a per-metre price). Extra digits show it without rounding it away.
    static func money(minorUnits: Double, currency: String, extraDigits: Int = 0) -> String {
        let digits = DrawerCurrency.fractionDigits(currency)
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.minimumFractionDigits = digits
        formatter.maximumFractionDigits = digits + extraDigits
        func text(_ minor: Double) -> String {
            formatter.string(from: NSNumber(value: minor / pow(10, Double(digits)))) ?? "\(currency) \(minor)"
        }
        if minorUnits > 0, extraDigits == 0, minorUnits.rounded() == 0 { return "under \(text(1))" }
        return text(minorUnits)
    }

    static func amount(_ value: Int?, unit: String) -> String {
        value.map { "\($0.formatted()) \(unit)" } ?? "No balance"
    }

    /// Blank is "not entered" and valid. Anything else must be a whole number.
    static func optionalInt(_ text: String) -> (value: Int?, valid: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return (nil, true) }
        if let value = Int(trimmed) { return (value, true) }
        return (nil, false)
    }
}

/// A text field whose label stays visible, since a bare field in a stack shows only its placeholder.
private struct LabelledField: View {
    let label: String
    @Binding var text: String
    var width: CGFloat?

    init(_ label: String, text: Binding<String>, width: CGFloat? = nil) {
        self.label = label
        _text = text
        self.width = width
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, text: $text)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .accessibilityLabel(label)
        }
        .frame(width: width)
    }
}

private enum DrawerSheet: Identifiable {
    case add
    case detail(UUID)
    var id: String {
        switch self {
        case .add: return "add"
        case .detail(let id): return id.uuidString
        }
    }
}

/// The Printer page's tape drawer: every roll you own, by name.
struct StockDrawerSection: View {
    @EnvironmentObject var m: AppModel
    @State private var sheet: DrawerSheet?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tape drawer").font(.headline)
                Spacer()
                Button("Add Roll…") { sheet = .add }
                    .help("Name a roll you own, with what is left and, if you like, what it cost")
            }
            Text("Name the rolls you own so each keeps its own balance, cost and notes, even two untagged rolls of the same stock. Confirmed prints are still counted once, in the print usage above. Everything stays on this Mac.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            status
            let rolls = m.stockDrawer.activeRolls
            if rolls.isEmpty {
                Text("No rolls yet. Add the roll in the printer to start a record, or add the others you keep on the shelf.")
                    .foregroundStyle(.secondary)
            }
            ForEach(rolls) { roll in
                DrawerRollRow(roll: roll) { sheet = .detail(roll.id) }
            }
            let retired = m.stockDrawer.retiredRolls
            if !retired.isEmpty {
                DisclosureGroup("Retired rolls (\(retired.count))") {
                    ForEach(retired) { roll in
                        HStack {
                            Text(roll.name).foregroundStyle(.secondary)
                            Spacer()
                            Button("Details…") { sheet = .detail(roll.id) }
                            Button("Restore") { m.restoreDrawerRoll(roll.id) }
                        }
                    }
                }
            }
        }
        .onAppear { m.refreshPrintUsage(); m.refreshStockDrawer() }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add: DrawerAddRollView()
            case .detail(let id): DrawerRollDetailView(rollID: id)
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        if let error = m.drawerError {
            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
        if let notice = m.drawerNotice { Text(notice).font(.callout) }
        ForEach(m.drawerWarnings, id: \.self) { warning in
            Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let chip = m.drawerUnknownChip {
            HStack {
                Text("The printer reports a roll chip (…\(chip.suffix(6))) that is not in the drawer.").font(.callout)
                Button("Add This Roll…") { sheet = .add }
            }
        }
        if m.usagePrinter == nil {
            Text(m.simulatedConnection ? "Simulator jobs use no tape, so rolls cannot be loaded in the simulator."
                 : "Connect your printer to load a roll. You can add and edit rolls without it.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct DrawerRollRow: View {
    @EnvironmentObject var m: AppModel
    let roll: DrawerRoll
    let open: () -> Void

    var body: some View {
        let holder = m.stockDrawer.holder(of: roll.id)
        let here = holder != nil && holder == m.usagePrinter
        let reliability = m.stockDrawer.reliability(of: roll, usage: m.printUsage)
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(roll.name).fontWeight(here ? .semibold : .regular)
                    if here {
                        Label("In this printer", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.tint)
                    } else if holder != nil {
                        Text("In another printer").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(roll.specification).font(.caption).foregroundStyle(.secondary)
                Text(reliability.summary(unit: roll.unit, stamp: DrawerFormat.stamp))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Text(DrawerFormat.amount(reliability.amount, unit: roll.unit)).monospacedDigit().fontWeight(.medium)
            if here {
                Button("Unload") { m.unloadDrawerRoll() }.disabled(m.busy || m.servicingPrinter)
            } else {
                Button("Load") { m.loadDrawerRoll(roll.id) }
                    .disabled(m.busy || m.servicingPrinter || m.usagePrinter == nil)
                    .help(m.usagePrinter == nil ? "Connect your printer first" : "Record that this roll is now in the printer")
            }
            Button("Details…", action: open)
        }
        .padding(8)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
    }
}

// MARK: Add

struct DrawerAddRollView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind: TapeKind = .continuous
    @State private var widthText = ""
    @State private var lengthText = ""
    @State private var useChip = false
    @State private var startText = ""
    @State private var basis: BalanceBasis = .measured
    @State private var priceText = ""
    @State private var currency = Locale.current.currency?.identifier ?? "USD"
    @State private var rollAmountText = ""
    @State private var presetID: UUID?

    private var candidateChip: String? {
        guard let tag = m.detectedStock?.tag, !m.stockDrawer.activeRolls.contains(where: { $0.tag == tag }) else { return nil }
        return tag
    }

    private var unit: String { kind == .continuous ? "mm" : "labels" }
    private var width: (value: Int?, valid: Bool) { DrawerFormat.optionalInt(widthText) }
    private var length: (value: Int?, valid: Bool) { DrawerFormat.optionalInt(lengthText) }
    private var start: (value: Int?, valid: Bool) { DrawerFormat.optionalInt(startText) }
    private var rollAmount: (value: Int?, valid: Bool) { DrawerFormat.optionalInt(rollAmountText) }
    private var priceTextTrimmed: String { priceText.trimmingCharacters(in: .whitespaces) }
    private var priceMinor: Int? { priceTextTrimmed.isEmpty ? nil : DrawerCurrency.minorUnits(from: priceTextTrimmed, currency: currency) }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && width.valid && length.valid && start.valid && rollAmount.valid
            && (priceTextTrimmed.isEmpty || (priceMinor != nil && DrawerCurrency.normalised(currency) != nil))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a roll").font(.title3).fontWeight(.semibold)
            Form {
                TextField("Name", text: $name, prompt: Text("Studio white A"))
                Picker("Stock", selection: $kind) {
                    Text("Continuous").tag(TapeKind.continuous)
                    Text("Die-cut").tag(TapeKind.dieCut)
                }
                .pickerStyle(.segmented)
                TextField("Width (mm)", text: $widthText, prompt: Text("15"))
                if kind == .dieCut { TextField("Label length (mm)", text: $lengthText, prompt: Text("40")) }
                if let chip = candidateChip {
                    Toggle("Use the chip ID of the roll in the printer (…\(chip.suffix(6)))", isOn: $useChip)
                    Text("With a chip, the app recognises this roll whenever it is loaded. Without one, tell the app when you change roll.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("What is left (optional)") {
                    TextField("Left now (\(unit))", text: $startText, prompt: Text(kind == .continuous ? "340" : "120"))
                    Picker("How you know", selection: $basis) {
                        ForEach(BalanceBasis.allCases) { Text($0.title).tag($0) }
                    }
                }
                Section("What it cost (optional)") {
                    TextField("Price paid", text: $priceText, prompt: Text("6.99"))
                    TextField("Currency code", text: $currency, prompt: Text("GBP"))
                    TextField("Roll length when new (\(unit))", text: $rollAmountText)
                    Text("The roll length is what turns the price into a cost per \(kind == .continuous ? "metre" : "label"). Without it, no job cost is shown.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !m.stockPresets.presets.isEmpty {
                    Picker("Stock preset", selection: $presetID) {
                        Text("None").tag(UUID?.none)
                        ForEach(m.stockPresets.presets) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                }
            }
            .formStyle(.grouped)
            if let error = m.drawerError { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Roll", action: save).keyboardShortcut(.defaultAction).disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            m.drawerError = nil
            if let stock = m.detectedStock {
                kind = stock.kind
                if stock.widthMM > 0 { widthText = String(stock.widthMM) }
                if stock.kind == .dieCut, stock.lengthMM > 0 { lengthText = String(stock.lengthMM) }
            }
            useChip = candidateChip != nil
        }
    }

    private func save() {
        var draft = DrawerRollDraft()
        draft.name = name
        draft.kind = kind
        draft.widthMM = width.value
        draft.lengthMM = length.value
        draft.tag = useChip ? candidateChip : nil
        draft.startingAmount = start.value
        draft.basis = basis
        draft.presetID = presetID
        if let minor = priceMinor { draft.purchase = RollPurchase(priceMinor: minor, currency: currency, rollAmount: rollAmount.value) }
        if m.addDrawerRoll(draft) != nil { dismiss() }
    }
}

// MARK: Details

struct DrawerRollDetailView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    let rollID: UUID

    @State private var correctionText = ""
    @State private var basis: BalanceBasis = .measured
    @State private var nameText = ""
    @State private var widthText = ""
    @State private var lengthText = ""
    @State private var presetID: UUID?
    @State private var priceText = ""
    @State private var currency = "USD"
    @State private var rollAmountText = ""
    @State private var environment: TestEnvironment = .freezer
    @State private var temperatureText = ""
    @State private var humidityText = ""
    @State private var hoursText = ""
    @State private var surfaceText = ""
    @State private var densityText = ""
    @State private var result: TestResult?
    @State private var noteText = ""
    @State private var loadedFields = false

    var body: some View {
        VStack(spacing: 0) {
            if let roll = m.stockDrawer.roll(id: rollID) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        header(roll)
                        balanceBox(roll)
                        detailsBox(roll)
                        costBox(roll)
                        testsBox(roll)
                        historyBox(roll)
                    }
                    .padding(20)
                }
                Divider()
                HStack {
                    if roll.retiredAt == nil {
                        Button("Retire Roll") { if m.retireDrawerRoll(roll.id) { dismiss() } }
                            .help("Hide a finished roll. Its history and notes are kept.")
                            .disabled(m.stockDrawer.holder(of: roll.id) != nil || m.busy)
                    } else {
                        Button("Restore Roll") { m.restoreDrawerRoll(roll.id) }
                    }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
                .padding(12)
            } else {
                Text("This roll is no longer in the drawer.").padding(40)
                Button("Close") { dismiss() }.padding(.bottom, 20)
            }
        }
        .frame(width: 600, height: 700)
        .onAppear {
            m.drawerError = nil
            m.refreshPrintUsage()
            guard !loadedFields, let roll = m.stockDrawer.roll(id: rollID) else { return }
            loadedFields = true
            nameText = roll.name
            widthText = roll.widthMM.map(String.init) ?? ""
            lengthText = roll.lengthMM.map(String.init) ?? ""
            presetID = roll.presetID
            currency = roll.purchase?.currency ?? Locale.current.currency?.identifier ?? "USD"
            if let purchase = roll.purchase {
                let digits = DrawerCurrency.fractionDigits(purchase.currency)
                priceText = String(format: "%.\(digits)f", Double(purchase.priceMinor) / pow(10, Double(digits)))
                rollAmountText = purchase.rollAmount.map(String.init) ?? ""
            }
        }
    }

    // MARK: Sections

    private func header(_ roll: DrawerRoll) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(roll.name).font(.title3).fontWeight(.semibold)
            Text(roll.specification).foregroundStyle(.secondary)
            if roll.retiredAt != nil { Text("Retired").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func balanceBox(_ roll: DrawerRoll) -> some View {
        let reliability = m.stockDrawer.reliability(of: roll, usage: m.printUsage)
        let holder = m.stockDrawer.holder(of: roll.id)
        let amount = DrawerFormat.optionalInt(correctionText)
        return GroupBox("Balance") {
            VStack(alignment: .leading, spacing: 8) {
                Text(DrawerFormat.amount(reliability.amount, unit: roll.unit)).font(.title2).monospacedDigit()
                Text(holder == nil ? "On the shelf." : holder == m.usagePrinter ? "In this printer. Confirmed prints reduce this balance." : "In another printer.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(reliability.summary(unit: roll.unit, stamp: DrawerFormat.stamp)).fixedSize(horizontal: false, vertical: true)
                HStack {
                    LabelledField("Left now (\(roll.unit))", text: $correctionText, width: 130)
                    Picker("How you know", selection: $basis) {
                        ForEach(BalanceBasis.allCases) { Text($0.title).tag($0) }
                    }
                    .fixedSize()
                    .padding(.top, 14)
                    Button("Save Correction") {
                        if let value = amount.value, m.correctDrawerRoll(roll.id, to: value, basis: basis) { correctionText = "" }
                    }
                    .padding(.top, 14)
                    .disabled(amount.value == nil || !amount.valid || m.busy || m.servicingPrinter)
                }
                Text("Correct it after a jam, a manual feed, or printing from another app or device. The app records who set the number and how, and never guesses a figure.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                errorLine
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    private func detailsBox(_ roll: DrawerRoll) -> some View {
        let width = DrawerFormat.optionalInt(widthText)
        let length = DrawerFormat.optionalInt(lengthText)
        return GroupBox("Details") {
            VStack(alignment: .leading, spacing: 8) {
                LabelledField("Name", text: $nameText)
                HStack {
                    LabelledField("Width (mm)", text: $widthText, width: 140)
                    if roll.kind == .dieCut { LabelledField("Label length (mm)", text: $lengthText, width: 170) }
                }
                if !m.stockPresets.presets.isEmpty {
                    Picker("Stock preset", selection: $presetID) {
                        Text("None").tag(UUID?.none)
                        ForEach(m.stockPresets.presets) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    Text("Applied when you load this roll. Presets still match by chip or size on their own.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(roll.tag == nil
                     ? "No chip. Tell the app when you change roll so it moves the right balance."
                     : "The chip identifies this roll, so the app recognises it whenever it is loaded.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Save Details") {
                    m.editDrawerRoll(roll.id, name: nameText, widthMM: width.value, lengthMM: roll.kind == .dieCut ? length.value : nil, presetID: presetID)
                }
                .disabled(!width.valid || !length.valid || nameText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    private func costBox(_ roll: DrawerRoll) -> some View {
        let trimmed = priceText.trimmingCharacters(in: .whitespaces)
        let minor = trimmed.isEmpty ? nil : DrawerCurrency.minorUnits(from: trimmed, currency: currency)
        let rollAmount = DrawerFormat.optionalInt(rollAmountText)
        let valid = rollAmount.valid && DrawerCurrency.normalised(currency) != nil && minor != nil
        return GroupBox("Cost") {
            VStack(alignment: .leading, spacing: 8) {
                if let purchase = roll.purchase {
                    Text(costSummary(purchase, roll: roll)).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("No price entered. Job costs appear only for a roll with a price and a length.")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    LabelledField("Price paid", text: $priceText, width: 110)
                    LabelledField("Currency code", text: $currency, width: 110)
                    LabelledField("Roll length (\(roll.unit))", text: $rollAmountText, width: 150)
                }
                HStack {
                    Button("Save Cost") {
                        if let minor { m.setDrawerPurchase(RollPurchase(priceMinor: minor, currency: currency, rollAmount: rollAmount.value), for: roll.id) }
                    }
                    .disabled(!valid)
                    if roll.purchase != nil {
                        Button("Remove Cost") {
                            if m.setDrawerPurchase(nil, for: roll.id) { priceText = ""; rollAmountText = "" }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    private func costSummary(_ purchase: RollPurchase, roll: DrawerRoll) -> String {
        let paid = DrawerFormat.money(minorUnits: Double(purchase.priceMinor), currency: purchase.currency)
        guard let each = purchase.minorPerUnit, let length = purchase.rollAmount else {
            return "\(paid) paid. Add the roll length to see a cost per \(roll.kind == .continuous ? "metre" : "label")."
        }
        let perUnit = roll.kind == .continuous
            ? "\(DrawerFormat.money(minorUnits: each * 1000, currency: purchase.currency, extraDigits: 2)) per metre"
            : "\(DrawerFormat.money(minorUnits: each, currency: purchase.currency, extraDigits: 2)) per label"
        return "\(paid) for \(length.formatted()) \(roll.unit) · \(perUnit)"
    }

    private func testsBox(_ roll: DrawerRoll) -> some View {
        let temperature = DrawerFormat.optionalInt(temperatureText)
        let humidity = DrawerFormat.optionalInt(humidityText)
        let hours = DrawerFormat.optionalInt(hoursText)
        let density = DrawerFormat.optionalInt(densityText)
        let valid = temperature.valid && humidity.valid && hours.valid && density.valid
            && (result != nil || !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        return GroupBox("Material notes") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Your own notes on how this roll behaved, with the conditions you tried. They describe this roll only and never change a setting.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(roll.tests.sorted { $0.at > $1.at }) { test in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(DrawerFormat.stamp(test.at)) · \(test.conditionsSummary)").font(.caption).foregroundStyle(.secondary)
                            Text([test.result?.title, test.note.isEmpty ? nil : test.note].compactMap { $0 }.joined(separator: ": "))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button { m.removeDrawerTest(test.id, from: roll.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).accessibilityLabel("Delete this note")
                    }
                }
                DisclosureGroup("Add a note") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Conditions", selection: $environment) {
                            ForEach(TestEnvironment.allCases) { Text($0.title).tag($0) }
                        }
                        .fixedSize()
                        HStack {
                            LabelledField("Temperature (°C)", text: $temperatureText, width: 120)
                            LabelledField("Humidity (%)", text: $humidityText, width: 100)
                            LabelledField("Hours", text: $hoursText, width: 70)
                            LabelledField("Density", text: $densityText, width: 70)
                        }
                        LabelledField("Stuck to (for example glass jar)", text: $surfaceText)
                        Picker("Result", selection: $result) {
                            Text("Not stated").tag(TestResult?.none)
                            ForEach(TestResult.allCases) { Text($0.title).tag(TestResult?.some($0)) }
                        }
                        .fixedSize()
                        TextField("Note", text: $noteText, prompt: Text("What happened"), axis: .vertical)
                            .textFieldStyle(.roundedBorder).lineLimit(2...4)
                        Button("Save Note") {
                            let test = MaterialTest(at: Date(), environment: environment, temperatureC: temperature.value,
                                                    humidityPercent: humidity.value, durationHours: hours.value,
                                                    surface: surfaceText, density: density.value, result: result, note: noteText)
                            if m.addDrawerTest(test, to: roll.id) {
                                temperatureText = ""; humidityText = ""; hoursText = ""; densityText = ""
                                surfaceText = ""; noteText = ""; result = nil
                            }
                        }
                        .disabled(!valid)
                    }
                    .padding(.top, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    private func historyBox(_ roll: DrawerRoll) -> some View {
        let events = Array(m.stockDrawer.events(for: roll.id).prefix(40))
        return GroupBox("History") {
            VStack(alignment: .leading, spacing: 4) {
                if events.isEmpty { Text("Nothing recorded yet.").foregroundStyle(.secondary) }
                ForEach(events) { event in
                    HStack(alignment: .top) {
                        Text(DrawerFormat.stamp(event.at)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Text(describe(event, unit: roll.unit)).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    private func describe(_ event: DrawerEvent, unit: String) -> String {
        func amount(_ value: Int?) -> String { value.map { "\($0.formatted()) \(unit)" } ?? "no balance" }
        let printer = event.printer.map { " (printer …\($0.uuidString.suffix(4)))" } ?? ""
        let note = event.detail.map { ", \($0)" } ?? ""
        switch event.kind {
        case .added: return "Added" + (event.to.map { " with \(amount($0))" } ?? "")
        case .edited: return "Details changed"
        case .loaded: return "Loaded\(printer), \(amount(event.to))\(note)"
        case .unloaded: return "Taken out\(printer), \(amount(event.to)) left"
        case .corrected: return "Balance corrected from \(amount(event.from)) to \(amount(event.to))\(printer)"
        case .costChanged: return "Cost changed"
        case .tested: return "Note added" + note
        case .retired: return "Retired"
        case .restored: return "Restored"
        }
    }

    @ViewBuilder
    private var errorLine: some View {
        if let error = m.drawerError { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
    }
}
#endif
