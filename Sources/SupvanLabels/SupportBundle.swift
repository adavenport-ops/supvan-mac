// Sanitised, inspectable support bundle for Printer Doctor.
// Contains only app/build metadata, generic OS/platform info, catalogue
// model/profile, telemetry freshness and closed-enum error categories.
// Structurally excludes artwork, field values, device/roll IDs, usernames,
// file paths, raw frame logs and credentials.

import Foundation
import SupvanCore

public struct SupportBundle: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let defaultFilename = "supvan-support-bundle.json"
    public static let defaultPrivacyNotice =
        "Sanitised support bundle: excludes artwork, label text and field values, device and roll IDs, usernames, file paths, raw logs and credentials."

    public struct AppBuild: Codable, Equatable, Sendable {
        public let name: String
        public let version: String
        public let build: String
        public let commit: String

        public init(version: String?, build: String?, commit: String?) {
            self.name = "Supvan Print"
            self.version = SupportBundle.sanitiseToken(version, fallback: "0.1.0")
            self.build = SupportBundle.sanitiseToken(build, fallback: "0")
            self.commit = SupportBundle.sanitiseToken(commit, fallback: "unknown")
        }
    }

    public struct Platform: Codable, Equatable, Sendable {
        public let os: String
        public let osVersion: String
        public let architecture: String

        public init(os: String, osVersion: String, architecture: String) {
            self.os = SupportBundle.sanitiseToken(os, fallback: "unknown")
            self.osVersion = SupportBundle.sanitiseToken(osVersion, fallback: "unknown")
            self.architecture = SupportBundle.sanitiseToken(architecture, fallback: "unknown")
        }

        public static var current: Platform {
            let v = ProcessInfo.processInfo.operatingSystemVersion
            let osVersion = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
            #if os(macOS)
            let osName = "macOS"
            #elseif os(Linux)
            let osName = "Linux"
            #else
            let osName = "unknown"
            #endif
            #if arch(arm64)
            let arch = "arm64"
            #elseif arch(x86_64)
            let arch = "x86_64"
            #else
            let arch = "unknown"
            #endif
            return Platform(os: osName, osVersion: osVersion, architecture: arch)
        }
    }

    public enum ConnectionMode: String, Codable, Equatable, Sendable {
        case disconnected
        case bluetooth
        case simulator
    }

    public struct StockSummary: Codable, Equatable, Sendable {
        public let selectedKind: String
        public let detectedKind: String?
        public let widthMM: Int?
        public let lengthMM: Int?
        public let needsRecheck: Bool

        public init(selectedKind: TapeKind, tape: TapeInfo?, needsRecheck: Bool) {
            self.selectedKind = TapePreflight.name(of: selectedKind)
            self.detectedKind = tape.map { TapePreflight.name(of: $0.kind) }
            self.widthMM = tape?.widthMM
            self.lengthMM = tape.flatMap { $0.lengthMM > 0 ? $0.lengthMM : nil }
            self.needsRecheck = needsRecheck
        }
    }

    public struct PrinterSummary: Codable, Equatable, Sendable {
        public let connectionMode: ConnectionMode
        public let model: String
        public let family: String
        public let qualification: HardwareQualification
        public let readOnlyQualification: String?
        public let protocolProfile: String
        public let firmwareVersion: Int?
        public let stock: StockSummary

        public init(
            connectionMode: ConnectionMode,
            hardware: ObservedHardware?,
            profile: ProtocolProfile,
            firmwareVersion: Int?,
            stock: StockSummary
        ) {
            self.connectionMode = connectionMode
            self.model = hardware?.modelName ?? "none"
            self.family = hardware?.family?.rawValue ?? (hardware == nil ? "none" : "unknown")
            self.qualification = hardware?.qualification ?? .none
            self.readOnlyQualification = hardware?.readOnlyQualificationSummary
            self.protocolProfile = profile == .eSeries ? "e-series" : "g15"
            self.firmwareVersion = firmwareVersion
            self.stock = stock
        }
    }

    public struct StatusFlags: Codable, Equatable, Sendable {
        public let coverOpen: Bool
        public let noTape: Bool
        public let tapeReadError: Bool
        public let tapeUsedUp: Bool
        public let tapeNotRecognised: Bool
        public let lowBatteryFlag: Bool
        public let busy: Bool
        public let printing: Bool
        public let bufferFull: Bool
        public let charging: Bool
        public let headTooHot: Bool
        public let batteryBars: Int?

        public init(_ status: PrinterStatus) {
            self.coverOpen = status.coverOpen
            self.noTape = status.noTape
            self.tapeReadError = status.tapeReadError
            self.tapeUsedUp = status.tapeUsedUp
            self.tapeNotRecognised = status.tapeNotRecognised
            self.lowBatteryFlag = status.lowBatteryFlag
            self.busy = status.busy
            self.printing = status.printing
            self.bufferFull = status.bufferFull
            self.charging = status.charging
            self.headTooHot = status.headTooHot
            self.batteryBars = status.batteryLevel
        }
    }

    public struct TelemetrySummary: Codable, Equatable, Sendable {
        public let freshness: TelemetryFreshness
        public let ageSeconds: Int?
        public let bluetoothPermission: BluetoothPermissionState
        public let bluetoothPower: BluetoothPowerState
        public let statusFlags: StatusFlags?
    }

    public struct DiagnosticsSummary: Codable, Equatable, Sendable {
        public let condition: PrinterDoctorCondition
        public let severity: PrinterDoctorSeverity
        public let recommendedAction: String
        public let recentErrorCategory: PrinterErrorCategory
        public let recentErrorHistory: [PrinterErrorCategory]
    }

    public let schemaVersion: Int
    public let app: AppBuild
    public let platform: Platform
    public let printer: PrinterSummary
    public let telemetry: TelemetrySummary
    public let diagnostics: DiagnosticsSummary
    public let privacyNotice: String

    public init(
        app: AppBuild,
        platform: Platform = .current,
        input: PrinterDoctorInput,
        diagnosis: PrinterDoctorDiagnosis? = nil,
        profile: ProtocolProfile,
        firmwareVersion: Int?,
        recentErrorHistory: [PrinterErrorCategory] = []
    ) {
        let resolved = diagnosis ?? PrinterDoctor.diagnose(input)
        let mode: ConnectionMode
        if input.connected {
            mode = input.simulatedConnection ? .simulator : .bluetooth
        } else if input.useSimulator {
            mode = .simulator
        } else {
            mode = .disconnected
        }
        var history = recentErrorHistory.filter { $0 != .none }
        if resolved.effectiveErrorCategory != .none && history.last != resolved.effectiveErrorCategory {
            history.append(resolved.effectiveErrorCategory)
        }
        if history.count > 5 { history = Array(history.suffix(5)) }

        self.schemaVersion = Self.currentSchemaVersion
        self.app = app
        self.platform = platform
        self.printer = PrinterSummary(
            connectionMode: mode,
            hardware: resolved.effectiveHardware,
            profile: profile,
            firmwareVersion: input.connected ? firmwareVersion : nil,
            stock: StockSummary(
                selectedKind: input.selectedTape,
                tape: input.connected ? input.tape : nil,
                needsRecheck: input.connected && input.tapeNeedsRecheck
            )
        )
        self.telemetry = TelemetrySummary(
            freshness: resolved.telemetryFreshness,
            ageSeconds: resolved.telemetryAgeSeconds,
            bluetoothPermission: input.permission,
            bluetoothPower: input.bluetoothPower,
            statusFlags: input.connected ? input.status.map(StatusFlags.init) : nil
        )
        self.diagnostics = DiagnosticsSummary(
            condition: resolved.condition,
            severity: resolved.severity,
            recommendedAction: resolved.nextAction.identifier,
            recentErrorCategory: resolved.effectiveErrorCategory,
            recentErrorHistory: history
        )
        self.privacyNotice = Self.defaultPrivacyNotice
    }

    /// Deterministic, sorted-key JSON suitable for inspection before export.
    public func prettyJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        return String(decoding: data, as: UTF8.self)
    }

    /// Strict whitelist for version/build/commit/platform tokens so no path,
    /// username, whitespace or secret string can ever enter metadata fields.
    static func sanitiseToken(_ raw: String?, fallback: String) -> String {
        guard let raw else { return fallback }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return fallback }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-+")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return fallback }
        return trimmed
    }
}
