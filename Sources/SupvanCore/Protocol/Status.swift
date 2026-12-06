// Replies: INQUIRY_STA status, RETURN_MAT tape, READ_DPI, RD_DEV_NAME, READ_FWVER.
// Status bits: khromov parseE11Status (G15Print.getE11State / devE11CheckErrMsg)
// plus marco308 parse_status. Where they differ it is noted inline.

import Foundation

public struct PrinterStatus: Equatable, Sendable {
    public var raw: [UInt8]
    public var bufferFull: Bool
    public var busy: Bool
    public var printing: Bool
    public var coverOpen: Bool
    public var charging: Bool
    public var noTape: Bool
    public var tapeReadError: Bool
    public var tapeUsedUp: Bool
    public var lowBatteryFlag: Bool
    public var tapeNotRecognised: Bool
    /// marco308 only (b1 & 0x08). The vendor app ignores it on the E11 per khromov; shown as a warning.
    public var headTooHot: Bool
    public var pagesPrinted: Int
    public var batteryVolts: Double?
    public var batteryLevel: Int?
    public var errors: [String] = []
    public var warnings: [String] = []

    public static func parse(_ f: [UInt8]) -> PrinterStatus? {
        guard f.count >= 20, f[0] == 0x7E, f[1] == 0x5A, f[7] == Cmd.inquiryStatus else { return nil }
        let b = Array(f[14..<20])
        var s = PrinterStatus(
            raw: f,
            bufferFull: b[0] & 0x01 != 0,
            busy: b[1] & 0x04 != 0,
            printing: b[2] & 0x40 != 0,
            coverOpen: b[2] & 0x08 != 0,
            charging: b[2] & 0x10 != 0,
            noTape: b[3] & 0x01 != 0,
            tapeReadError: b[0] & 0x02 != 0,
            tapeUsedUp: b[0] & 0x04 != 0,
            lowBatteryFlag: b[0] & 0x40 != 0,
            tapeNotRecognised: b[0] & 0x08 != 0,
            headTooHot: b[1] & 0x08 != 0,
            pagesPrinted: Int(b[4]) | Int(b[5]) << 8
        )
        if let e = s.printError(sending: false) { s.errors.append(e) }
        if s.tapeNotRecognised { s.warnings.append("Label not recognized") }
        if f.count >= 26 {
            // Like the app, round to hundredths of a volt before comparing.
            let mv = Int(f[24]) | Int(f[25]) << 8
            let volts = (Double(mv) / 10).rounded(.toNearestOrAwayFromZero) / 100
            if volts > 0 {
                let (level, low) = battery(volts)
                s.batteryVolts = volts
                s.batteryLevel = level
                if low && s.errors.isEmpty { s.warnings.append("Low battery, please charge") }
            }
        }
        return s
    }

    /// devE11CheckErrMsg: what stops a job. While sending, the printer must also not have dropped out of printing.
    public func printError(sending: Bool) -> String? {
        if coverOpen { return "Cover is open" }
        if noTape { return "No label tape installed" }
        if tapeReadError { return "No label tape installed" }
        if tapeUsedUp { return "Labels used up" }
        if lowBatteryFlag { return "Low battery, please charge" }
        if sending && !busy && !printing { return E11Error.stopped.description }
        return nil
    }

    /// Everything worth showing, including bits the vendor flow ignores.
    public var displayWarnings: [String] {
        var w = warnings
        if headTooHot { w.append("Print head too hot (unverified status bit)") }
        return w
    }
}

/// Battery bars (0...4) and whether to warn (G15Print.getE11State). Picks the
/// scale by voltage rather than the app's name heuristic, as khromov does.
func battery(_ volts: Double) -> (Int, Bool) {
    if volts > 5 {
        let level = [6.8, 7.4, 7.6, 7.88].filter { volts > $0 }.count
        return (level, level == 0)
    }
    let level = [3.7, 3.8, 3.9, 3.95].filter { volts > $0 }.count
    return (level, level == 1)
}

public enum TapeKind: String, Codable, CaseIterable, Sendable {
    case continuous
    case dieCut
}

public struct TapeInfo: Equatable, Sendable {
    public var labelId: Int
    public var kind: TapeKind
    /// Catalog paper type: 1 die-cut, 0 continuous (khromov).
    public var paperType: Int { kind == .dieCut ? 1 : 0 }
    public var rawType: Int
    public var widthMM: Int
    public var lengthMM: Int
    public var gapMM: Int
    public var uuid: String
    public var remaining: Int?
    public var materialCode: String? = nil

    /// G15Print.getE11Material: UUID [22..28], code [29..36], serial [37..38],
    /// type [39], width [40] (at most 15), length [41], gap [42]. A tape without
    /// a chip reads as an all-zero code; nil then (the app keeps the old tape),
    /// unless the serial is the custom-tape code 21930.
    public static func parse(_ f: [UInt8]) -> TapeInfo? {
        guard f.count >= 43, f[7] == Cmd.returnMaterial else { return nil }
        let hexOf = { (from: Int, len: Int) in f[from..<(from + len)].map { String(format: "%02X", $0) }.joined() }
        let labelId = Int(f[37]) | Int(f[38]) << 8
        if hexOf(29, 8).hasPrefix("0000000000000") && labelId != 21930 { return nil }
        let type = Int(f[39])
        let gap = Int(f[42])
        var remaining: Int?
        if f.count >= 47 { remaining = Int(f[43]) | Int(f[44]) << 8 | Int(f[45]) << 16 | Int(f[46]) << 24 }
        return TapeInfo(labelId: labelId, kind: (type == 1 || type == 129) ? .dieCut : .continuous, rawType: type,
                        widthMM: min(15, Int(f[40])), lengthMM: Int(f[41]), gapMM: gap > 8 ? 3 : gap,
                        uuid: hexOf(22, 7), remaining: remaining, materialCode: hexOf(29, 8))
    }
}

public enum Replies {
    /// READ_DPI: hundredths of dots/mm at [22..23]; 8 unless within 7.00...8.00.
    public static func dotsPerMM(_ f: [UInt8]?) -> Float {
        reportedDotsPerMM(f) ?? 8
    }

    /// Diagnostics show the measured pitch only for a valid READ_DPI response.
    public static func reportedDotsPerMM(_ f: [UInt8]?) -> Float? {
        guard let f, f.count >= 24, f[7] == Cmd.readDPI else { return nil }
        let v = Int(f[22]) | Int(f[23]) << 8
        return (700...800).contains(v) ? Float(v) / 100 : nil
    }

    /// RD_DEV_NAME (marco308): ASCII at [22...], length field - 18. The E11 reports "G15".
    public static func deviceName(_ f: [UInt8]) -> String? {
        guard f.count >= 23, f[7] == Cmd.readDeviceName else { return nil }
        let n = (Int(f[2]) | Int(f[3]) << 8) - 18
        guard n > 0, f.count >= 22 + n else { return nil }
        let s = String(decoding: f[22..<(22 + n)].filter { $0 != 0 }, as: UTF8.self)
        return s.isEmpty ? nil : s
    }

    public static func firmware(_ f: [UInt8]) -> Int? {
        guard f.count >= 23, f[7] == Cmd.readFirmware else { return nil }
        return Int(f[22])
    }
}
