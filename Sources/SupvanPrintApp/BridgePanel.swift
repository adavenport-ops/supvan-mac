#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SwiftUI

/// Compact Queue notice when remote proof tickets await explicit local approval.
struct BridgeQueueNoticeBanner: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        if !m.bridgeTickets.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "tray.and.arrow.down")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("\(m.bridgeTickets.count) remote \(m.bridgeTickets.count == 1 ? "proof" : "proofs") awaiting local approval")
                    .font(.callout.weight(.medium))
                Spacer()
                Button("Review Proofs") {
                    m.workspacePage = .printer
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.4))
        }
    }
}

/// Pending remote proofs requiring explicit human inspection and approval before claiming/printing.
struct BridgeApprovalsSection: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        if m.bridgeError != nil || m.bridgeConfigured || !m.bridgeTickets.isEmpty || !m.bridgeRejected.isEmpty || !m.bridgeUnsettledReceipts.isEmpty || !m.bridgeUncertainClaims.isEmpty {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    if let error = m.bridgeError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let status = m.bridgeStatusMessage {
                        Text(status)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if m.bridgeTickets.isEmpty {
                        Text("No remote proof tickets awaiting approval. Incoming tickets never print automatically.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        let ordered = m.bridgeTickets.filter { $0.id == m.linkedProofID } + m.bridgeTickets.filter { $0.id != m.linkedProofID }
                        ForEach(ordered) { ticket in
                            if ticket.id == m.linkedProofID {
                                Label("Opened from your proof link", systemImage: "link").font(.caption.weight(.semibold))
                            }
                            BridgeTicketRow(ticket: ticket)
                            if ticket.id != ordered.last?.id {
                                Divider()
                            }
                        }
                    }

                    if !m.bridgeRejected.isEmpty {
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Rejected malformed or expired tickets (\(m.bridgeRejected.count))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
                            ForEach(m.bridgeRejected) { item in
                                Text("• \(item.id): \(item.reason.description)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if !m.bridgeUnsettledReceipts.isEmpty {
                        Divider()
                        HStack {
                            Text("\(m.bridgeUnsettledReceipts.count) receipt(s) waiting to sync back to the local bridge.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Retry Receipts") {
                                Task { await m.retryBridgeReceipts() }
                            }
                            .controlSize(.small)
                            .disabled(m.bridgeBusy)
                        }
                    }

                    if !m.bridgeUncertainClaims.isEmpty {
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Unconfirmed claim outcomes (never auto-replayed)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
                            ForEach(m.bridgeUncertainClaims) { entry in
                                Text("• \(entry.name) (\(entry.id.uuidString.lowercased().prefix(8)))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            } label: {
                HStack {
                    Label("Pending Remote Approvals", systemImage: "checkmark.shield")
                    Spacer()
                    if m.bridgeConfigured {
                        Button {
                            Task { await m.pollBridgeNow() }
                        } label: {
                            Label("Check Now", systemImage: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .disabled(m.bridgeBusy)
                    }
                }
            }
        }
    }
}

private struct BridgeTicketRow: View {
    @EnvironmentObject var m: AppModel
    let ticket: BridgeTicket

    fileprivate static let expiryFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm z"
        return formatter
    }()

    var body: some View {
        let layout = LabelLayout(labelLengthMM: ticket.lengthMM, profile: m.profile)
        let printed = try? layout.printedDots(for: ticket.bitmap)
        let approvalProblem = m.bridgeApprovalProblem(for: ticket)
        let scale = min(2.0, max(0.5, 480.0 / CGFloat(max(1, ticket.bitmap.width))))

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                if ticket.sensitive {
                    Label("Private", systemImage: "lock.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .help(SensitiveLabel.scopeSummary)
                }
                Text(ticket.name).font(.headline)
                Spacer()
                Text("\(ticket.lengthMM) mm · \(ticket.copies) \(ticket.copies == 1 ? "copy" : "copies") · \(TapePreflight.name(of: ticket.tape))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if ticket.sensitive {
                Text("Private proof: prints without saving to history or frame payload logs. A redacted receipt returns to the local relay.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                DotsImage(bitmap: ticket.bitmap, printed: printed, pointsPerDot: scale)
                    .padding(6)
                    .background(Color(nsColor: .underPageBackgroundColor), in: RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel("Proof bitmap for \(ticket.name), \(ticket.lengthMM) millimetres")
            }

            HStack(spacing: 12) {
                Text("Digest \(ticket.digest.prefix(12))…")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .help(ticket.digest)
                Text("Expires \(Self.expiryFormatter.string(from: ticket.expiresAt))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Decline", role: .destructive) {
                    Task { await m.declineBridgeTicket(ticket.id) }
                }
                .disabled(m.bridgeBusy)
                Button(m.simulatedConnection ? "Approve Simulation" : "Approve & Print") {
                    Task { _ = await m.approveAndPrintBridgeTicket(ticket) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(approvalProblem != nil)
                .help(approvalProblem ?? "Claim this exact proof and print \(ticket.copies) \(ticket.copies == 1 ? "copy" : "copies")")
            }

            if m.simulatedConnection {
                Text("Simulation completes this ticket without using tape.").font(.caption).foregroundStyle(.secondary)
            }
            if let approvalProblem {
                Label(approvalProblem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
}

/// Explicit pairing and loopback-only configuration for the local bridge client.
struct LocalBridgeSettingsSection: View {
    @EnvironmentObject var m: AppModel
    @State private var urlDraft = ""
    @State private var credentialDraft = ""
    @State private var formError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connect to a local loopback preview server (127.0.0.1 or ::1 only) to review and explicitly approve staged proofs. Credentials are sent only in the Authorization header and stored in Keychain when you choose Save Pairing.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField("Loopback URL (e.g. http://127.0.0.1:8765)", text: $urlDraft)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Local bridge loopback URL")
                .onAppear {
                    if urlDraft.isEmpty { urlDraft = m.bridgeURLText }
                }

            SecureField("Scoped bridge bearer credential", text: $credentialDraft)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Scoped bridge bearer credential")

            if let formError {
                Label(formError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 10) {
                Button("Save Pairing") {
                    do {
                        try m.configureBridge(urlString: urlDraft, credential: credentialDraft, save: true)
                        credentialDraft = ""
                        formError = nil
                    } catch {
                        formError = String(describing: error)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(urlDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || credentialDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if m.bridgeConfigured {
                    Button("Poll Now") {
                        Task { await m.pollBridgeNow() }
                    }
                    .disabled(m.bridgeBusy)

                    Button("Forget Pairing", role: .destructive) {
                        m.forgetBridgeConfiguration()
                        urlDraft = ""
                        credentialDraft = ""
                        formError = nil
                    }
                    .disabled(m.bridgeBusy)
                }
            }

            if m.bridgeConfigured {
                Toggle("Poll for pending proofs automatically", isOn: Binding(
                    get: { m.bridgePollingEnabled },
                    set: { m.setBridgePolling($0) }
                ))
                .disabled(m.bridgeBusy)

                if let polledAt = m.bridgeLastPolledAt {
                    Text("Last checked: \(BridgeTicketRow.expiryFormatter.string(from: polledAt))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
        .padding(.vertical, 8)
    }
}

/// Local Bluetooth handover controls and read-only cached telemetry display.
struct LocalHandoverSection: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Yield idle Bluetooth connection to local MCP", isOn: $m.autoYieldForLocalMCP)
            Text("When enabled, an idle printer link yields cleanly so supvan-mcp can check status or print a confirmed job without Bluetooth contention, then restores automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let status = m.handoverStatusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let owner = m.handover.currentOwner() {
                Text("Current local lease owner: \(owner.owner) (\(owner.reason))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Current local lease owner: Idle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let telemetry = m.cachedTelemetry {
                Text(telemetry.formattedSummary())
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(8)
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
            } else {
                Text("No cached read-only telemetry recorded yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button("Refresh Telemetry") {
                m.refreshCachedTelemetry()
            }
            .controlSize(.small)
        }
        .padding(.vertical, 8)
    }
}
#endif
