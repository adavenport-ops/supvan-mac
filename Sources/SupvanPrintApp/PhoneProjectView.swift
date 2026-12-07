#if os(macOS)
import AppKit
import Darwin
import SupvanCore
import SupvanLabels
import SupvanPreview
import SwiftUI

struct PhoneProjectView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var addresses: [String] = []
    @State private var link: URL?
    @State private var qr: Bitmap?
    @State private var session: PhoneProjectSession?
    @State private var submission: PhoneProjectSession.Submission?
    @State private var problem: String?
    @State private var approving = false
    @State private var accepted: PhoneProjectSession.Submission?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Phone label set").font(.title2.bold())
            if let submission {
                Text(submission.project).font(.headline)
                Text("\(submission.estimate.labels) labels · \(submission.estimate.tapeMM) mm estimated continuous tape")
                    .monospacedDigit()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(submission.rows) { row in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(row.id). \(row.label.name)").font(.headline)
                                Text("\(row.label.copies) \(row.label.copies == 1 ? "copy" : "copies")")
                                    .foregroundStyle(.secondary)
                                if let image = NSImage(data: row.png) {
                                    Image(nsImage: image).resizable().interpolation(.none).scaledToFit()
                                        .frame(maxWidth: 340, maxHeight: 90, alignment: .leading)
                                        .accessibilityLabel("Phone print proof for \(row.label.name)")
                                }
                                ForEach(row.label.warnings.indices, id: \.self) { Text(row.label.warnings[$0]).font(.caption) }
                            }
                            Divider()
                        }
                    }
                }.frame(minHeight: 160, idealHeight: 275)
                if submission.profile != app.profile {
                    Text("The printer profile changed. Switch back to \(submission.profile.rawValue) to approve this proof.")
                        .foregroundStyle(.secondary)
                }
            } else if let link {
                Text("Scan with your iPhone camera, then edit and send the label set from Safari.")
                if let qr {
                    DotsImage(bitmap: qr, pointsPerDot: 3)
                        .accessibilityLabel("QR code for the temporary phone session")
                        .padding(6).background(.white, in: RoundedRectangle(cornerRadius: 6))
                }
                Button("Copy Pairing Link", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link.absoluteString, forType: .string)
                }
                ProgressView("Waiting for the label set from your phone…").controlSize(.small)
            } else {
                Text("Connect your phone and Mac to the same trusted Wi-Fi. This temporary session uses HTTP on your local network and closes after 20 minutes.")
                    .foregroundStyle(.secondary)
                if addresses.count > 1 {
                    Picker("Mac address on this network", selection: $host) {
                        ForEach(addresses, id: \.self) { Text($0).tag($0) }
                    }.fixedSize()
                }
                if addresses.isEmpty {
                    Button("Check Network Again", action: refreshAddresses)
                }
            }
            if let problem { Text(problem).foregroundStyle(.red) }
            Divider()
            HStack {
                Button(submission == nil ? "Close" : "Discard") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let submission {
                    Button("Approve and Add to Queue") { approve(submission) }
                        .buttonStyle(.borderedProminent)
                        .disabled(app.busy || approving || submission.profile != app.profile)
                } else if link == nil {
                    Button("Start Phone Session", action: start)
                        .buttonStyle(.borderedProminent).disabled(host.isEmpty || session != nil)
                }
            }
        }.padding(20).frame(minWidth: 470, idealWidth: 535)
        .onAppear(perform: refreshAddresses)
        .task(id: link) {
            guard link != nil, let session else { return }
            while !Task.isCancelled {
                if let sent = await session.submission() {
                    submission = sent
                    break
                }
                if !(await session.isListening) {
                    self.session = nil
                    self.link = nil
                    qr = nil
                    problem = "The session ended. Start a new session to connect your phone."
                    break
                }
                try? await Task.sleep(for: .milliseconds(350))
            }
        }
        .onDisappear {
            let session = session
            Task { await session?.close() }
        }
    }

    private func start() {
        let selectedHost = host
        let queued = app.pending.filter { !$0.sensitive }.map(\.displayName)
        let printed = app.history.flatMap(\.labels).filter(\.done).map(\.name)
        let service = PhoneProjectSession(profile: app.profile, existing: queued + printed)
        session = service
        problem = nil
        Task {
            do {
                let started = try await service.start(host: selectedHost)
                let code = try QRCode.encode(text: started.absoluteString)
                qr = Bitmap(width: code.size + 8, height: code.size + 8) { code.module($0 - 4, $1 - 4) }
                link = started
            } catch {
                await service.close()
                session = nil
                problem = String(describing: error)
            }
        }
    }

    private func approve(_ submission: PhoneProjectSession.Submission) {
        guard let session, !approving, !app.busy, app.profile == submission.profile else { return }
        approving = true
        Task {
            defer { approving = false }
            let received: PhoneProjectSession.Submission
            if let accepted {
                received = accepted
            } else if let pending = await session.take(id: submission.id, profile: app.profile) {
                accepted = pending
                received = pending
            } else {
                problem = "The phone proof is no longer available."
                return
            }
            guard app.stagePhoneProject(received) else {
                problem = "Finish any active print and restore the original printer profile before approving."
                return
            }
            dismiss()
        }
    }

    private func refreshAddresses() {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return }
        defer { freeifaddrs(list) }
        var options: [(name: String, host: String)] = []
        var cursor = list
        while let item = cursor {
            cursor = item.pointee.ifa_next
            guard let address = item.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  (item.pointee.ifa_flags & UInt32(IFF_UP)) != 0,
                  String(cString: item.pointee.ifa_name).hasPrefix("en") else { continue }
            var ip = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let result = getnameinfo(address, socklen_t(address.pointee.sa_len), &ip, socklen_t(ip.count), nil, 0, NI_NUMERICHOST)
            if result == 0 {
                let ipv4 = String(cString: ip)
                if PhoneProjectSession.isPrivateIPv4(ipv4) {
                    options.append((String(cString: item.pointee.ifa_name), ipv4))
                }
            }
        }
        addresses = options.sorted { $0.name < $1.name }.map(\.host)
        if !addresses.contains(host) { host = addresses.first ?? "" }
        if addresses.isEmpty { problem = "No Wi-Fi or Ethernet address found for a private local network." }
        else { problem = nil }
    }
}

extension AppModel {
    /// Stage the original label bitmaps after approval in the phone review sheet.
    func stagePhoneProject(_ submission: PhoneProjectSession.Submission) -> Bool {
        guard !busy, profile == submission.profile, !submission.rows.isEmpty else { return false }
        add(rendered: submission.rows.map(\.label), requiredTape: .continuous)
        showWorkspace(.queue)
        return true
    }
}
#endif
