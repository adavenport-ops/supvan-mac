// The seam for the rest of the lineup. Each family gets its own driver type
// behind this protocol; the app and CLI only talk to the protocol.

import Foundation

public protocol LabelPrinterDriver: AnyObject {
    static var family: Family { get }
    var headDots: Int { get }
    var dotsPerMM: Double { get }
    func handshake(attempts: Int) async throws -> PrinterStatus
    func status() async throws -> PrinterStatus
    func info() async throws -> PrinterInfo
    func print(_ job: PrintJob, progress: (@Sendable (PrintProgress) -> Void)?) async throws
    func stop() async throws
}

extension E11Driver: LabelPrinterDriver {
    public static var family: Family { .e11 }
    public var headDots: Int { SupvanCore.headDots }
    public var dotsPerMM: Double { Double(SupvanCore.dotsPerMM) }
}

extension E12Driver: LabelPrinterDriver {
    public static var family: Family { .e12 }
    public var headDots: Int { E12.headDots }
    public var dotsPerMM: Double { 8 }
}

public enum Drivers {
    /// A driver for `family` on `channel`, or nil if the family is not implemented yet.
    public static func make(for family: Family, channel: FrameChannel) -> LabelPrinterDriver? {
        switch family {
        case .e11: return E11Driver(channel: channel)
        case .e12: return E12Driver(channel: channel)
        default: return nil
        }
    }
}
