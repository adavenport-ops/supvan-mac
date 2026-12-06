// The Supvan lineup: which printer is which family, and which families this
// project can drive. Data ported from khromov/supvan-katasymbol-printer-web-ui@fd7b53e
// src/lib/printer/devices.ts, itself taken from the vendor apps' device tables.
//
// Adding a family: implement `LabelPrinterDriver` for it, flip its `support`,
// add its golden scenarios, and write an ADR. See docs/ADDING-A-PRINTER.md.

import Foundation

public enum Family: String, CaseIterable, Codable, Sendable {
    case e11, e12, t15, t5080, g, sp, tp, tp86a, e16

    public var displayName: String {
        switch self {
        case .e11: return "E11 label maker (Bluetooth)"
        case .e12: return "E12 label maker (Bluetooth)"
        case .t15: return "E10 / T10 label makers (Bluetooth)"
        case .t5080: return "T50 / T80 label printers (USB, Bluetooth)"
        case .g: return "G series label printers (USB)"
        case .sp: return "SP sign printers (USB)"
        case .tp: return "TP wire marker printers (USB)"
        case .tp86a: return "TP86A / TP80A wire marker printers (USB)"
        case .e16: return "E16 / T16 / A16 (Bluetooth)"
        }
    }

    public enum Support: String, Sendable {
        /// A driver ships in this project.
        case supported
        /// A driver ships, checked only against reference vectors; no hardware report yet.
        case experimental
        /// A reverse-engineered reference exists (see `reference`); no driver here yet.
        case referenceAvailable
        /// Protocol unknown to every reference.
        case unknown
    }

    public var support: Support {
        switch self {
        case .e11: return .supported
        case .e12: return .experimental
        case .e16: return .unknown
        default: return .referenceAvailable
        }
    }

    /// Where the protocol for this family is documented in code.
    public var reference: String {
        switch self {
        case .e11: return "marco308/supvan-e11-mcp, khromov families/e11.ts"
        case .e12: return "khromov families/e12.ts"
        case .t15: return "khromov families/t15.ts; heeen/supvan-cups docs/E10-PROTOCOL.md"
        case .t5080: return "khromov families/t5080.ts, t5080-bt.ts; heeen/supvan-cups docs/PROTOCOL.md"
        case .g: return "khromov families/g.ts"
        case .sp: return "khromov families/sp.ts"
        case .tp, .tp86a: return "khromov families/tp.ts"
        case .e16: return "none"
        }
    }

    public var transports: [String] {
        switch self {
        case .e11, .e12, .e16: return ["BLE"]
        case .t15: return ["BLE", "Bluetooth Classic (SPP)"]
        case .t5080: return ["USB HID", "BLE", "Bluetooth Classic (SPP)"]
        default: return ["USB HID"]
        }
    }
}

public struct USBModel: Sendable, Equatable {
    public let productId: UInt16
    public let name: String
    public let family: Family
    public let dotsPerMM: Double
    public let headDots: Int
    public let listedByVendor: Bool
}

public struct BluetoothPrefix: Sendable, Equatable {
    public let prefix: String
    public let model: String
    public let family: Family
}

public struct Identification: Sendable, Equatable {
    public let family: Family
    public let model: String
}

public enum Lineup {
    public static let supvanVendorID: UInt16 = 0x1820

    /// Family and model from a Bluetooth advertised name ("T0138E2507010001") or,
    /// failing that, from the RD_DEV_NAME answer. The prefix tables win: the E11
    /// answers RD_DEV_NAME with "G15", which the vendor app also maps to the E12.
    public static func identify(bluetoothName name: String?) -> Identification? {
        guard let name, !name.isEmpty else { return nil }
        for f: Family in [.t15, .e11, .e12, .t5080, .e16] {
            if let p = bluetoothPrefixes.first(where: { $0.family == f && name.hasPrefix($0.prefix) }) {
                return Identification(family: f, model: p.model)
            }
        }
        let upper = name.uppercased()
        if upper.hasPrefix("E10") || upper.hasPrefix("T10") || upper.hasPrefix("T11") || upper.hasPrefix("T12") || upper.hasPrefix("A10") || upper == "T1" {
            return Identification(family: .t15, model: name)
        }
        if upper.hasPrefix("E11") { return Identification(family: .e11, model: "E11") }
        // devices.ts E12_MODEL_NAMES = /^(E12|G15$)/i: the E12 firmware answers RD_DEV_NAME with "G15".
        if upper.hasPrefix("E12") || upper == "G15" { return Identification(family: .e12, model: "E12") }
        if upper.hasPrefix("E16") || upper.hasPrefix("T16") || upper.hasPrefix("A16") { return Identification(family: .e16, model: name) }
        return nil
    }

    public static func usbModel(productId: UInt16) -> USBModel? {
        usbModels.first { $0.productId == productId }
    }

    // Generated from khromov/supvan-katasymbol-printer-web-ui@fd7b53e src/lib/printer/devices.ts DEVICE_MODELS.
    public static let usbModels: [USBModel] = [
        USBModel(productId: 0x2072, name: "T50M Plus", family: .t5080, dotsPerMM: 8, headDots: 384, listedByVendor: true),
        USBModel(productId: 0x2074, name: "T50S", family: .t5080, dotsPerMM: 8, headDots: 384, listedByVendor: true),
        USBModel(productId: 0x2073, name: "T50M Pro", family: .t5080, dotsPerMM: 8, headDots: 384, listedByVendor: true),
        USBModel(productId: 0x2076, name: "T50M Pro", family: .t5080, dotsPerMM: 8, headDots: 384, listedByVendor: true),
        USBModel(productId: 0x2077, name: "T50i", family: .t5080, dotsPerMM: 8, headDots: 384, listedByVendor: true),
        USBModel(productId: 0x2075, name: "T80M", family: .t5080, dotsPerMM: 8, headDots: 576, listedByVendor: true),
        USBModel(productId: 0x207a, name: "T80M Pro", family: .t5080, dotsPerMM: 8, headDots: 576, listedByVendor: true),
        USBModel(productId: 0x2071, name: "T50 Max", family: .t5080, dotsPerMM: 8, headDots: 384, listedByVendor: false),
        USBModel(productId: 0x2078, name: "T80M Pro", family: .t5080, dotsPerMM: 8, headDots: 576, listedByVendor: false),
        USBModel(productId: 0x207f, name: "T50M Pro", family: .t5080, dotsPerMM: 8, headDots: 384, listedByVendor: false),
        USBModel(productId: 0x207d, name: "T50 Max", family: .t5080, dotsPerMM: 8, headDots: 384, listedByVendor: false),
        USBModel(productId: 0x2170, name: "T50 Max", family: .t5080, dotsPerMM: 8, headDots: 384, listedByVendor: false),
        USBModel(productId: 0x2070, name: "T50M", family: .t5080, dotsPerMM: 8, headDots: 384, listedByVendor: false),
        USBModel(productId: 0x2079, name: "A80 Pro", family: .t5080, dotsPerMM: 8, headDots: 576, listedByVendor: false),
        USBModel(productId: 0x207e, name: "T80 Max", family: .t5080, dotsPerMM: 8, headDots: 576, listedByVendor: false),
        USBModel(productId: 0x203e, name: "SP650", family: .sp, dotsPerMM: 11.8, headDots: 672, listedByVendor: true),
        USBModel(productId: 0x203d, name: "SP350", family: .sp, dotsPerMM: 11.8, headDots: 672, listedByVendor: false),
        USBModel(productId: 0x203f, name: "SP650E", family: .sp, dotsPerMM: 11.8, headDots: 672, listedByVendor: false),
        USBModel(productId: 0x20a0, name: "SP750", family: .sp, dotsPerMM: 11.8, headDots: 672, listedByVendor: false),
        USBModel(productId: 0x4011, name: "CS603 (SP650)", family: .sp, dotsPerMM: 11.8, headDots: 672, listedByVendor: false),
        USBModel(productId: 0x4012, name: "XS606 (SP650)", family: .sp, dotsPerMM: 11.8, headDots: 672, listedByVendor: false),
        USBModel(productId: 0x3103, name: "K68", family: .sp, dotsPerMM: 11.8, headDots: 672, listedByVendor: false),
        USBModel(productId: 0x202f, name: "TP86A", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: true),
        USBModel(productId: 0x2081, name: "TP86A", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: true),
        USBModel(productId: 0x202e, name: "TP80A", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: true),
        USBModel(productId: 0x2080, name: "TP80A", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: true),
        USBModel(productId: 0x202c, name: "TP76i", family: .tp, dotsPerMM: 11.3, headDots: 144, listedByVendor: true),
        USBModel(productId: 0x208a, name: "TP96", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x400b, name: "XT806 (TP96)", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x400e, name: "CT803 (TP96)", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x402a, name: "XT807 (TP96)", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x2085, name: "TP56", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x2086, name: "TP66i", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x2063, name: "TP76E", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x209c, name: "TP76E", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x2062, name: "TP86E", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x2087, name: "TP76i", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x2088, name: "TP76i", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x400a, name: "XT706 (TP76i)", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x400d, name: "CT703 (TP76i)", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x402b, name: "XT707 (TP76i)", family: .tp86a, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x202d, name: "TP76i", family: .tp, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x2082, name: "TP76E", family: .tp, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x2083, name: "TP66i", family: .tp, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x2084, name: "TP90", family: .tp, dotsPerMM: 11.3, headDots: 144, listedByVendor: false),
        USBModel(productId: 0x2090, name: "G11 Pro", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: true),
        USBModel(productId: 0x2096, name: "G11 Pro", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: false),
        USBModel(productId: 0x2092, name: "G15 Pro", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: true),
        USBModel(productId: 0x2093, name: "G15 MPro", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: true),
        USBModel(productId: 0x2091, name: "G18 Pro", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: true),
        USBModel(productId: 0x2097, name: "G18 Pro", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: false),
        USBModel(productId: 0x4008, name: "CG113 (G18 Pro)", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: false),
        USBModel(productId: 0x4009, name: "XG116 (G18 Pro)", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: false),
        USBModel(productId: 0x2094, name: "G21", family: .g, dotsPerMM: 8, headDots: 176, listedByVendor: false),
        USBModel(productId: 0x2095, name: "G28", family: .g, dotsPerMM: 11.8, headDots: 246, listedByVendor: false),
        USBModel(productId: 0x2098, name: "G25", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x209a, name: "Q15 Pro", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: false),
        USBModel(productId: 0x20a2, name: "G15 Max", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: false),
        USBModel(productId: 0x20a1, name: "G15 MPro", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: false),
        USBModel(productId: 0x4000, name: "CG103 (G15 Pro)", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: false),
        USBModel(productId: 0x4001, name: "XG106 (G15 Pro)", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: false),
        USBModel(productId: 0x401f, name: "XG116 (G11 Pro)", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: false),
        USBModel(productId: 0x4023, name: "XG107 (G18 Pro)", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: false),
        USBModel(productId: 0x4024, name: "XG117 (G15 Pro)", family: .g, dotsPerMM: 8, headDots: 96, listedByVendor: false),
        USBModel(productId: 0x4019, name: "CG213 (G21)", family: .g, dotsPerMM: 8, headDots: 192, listedByVendor: false),
        USBModel(productId: 0x401a, name: "XG216 (G21)", family: .g, dotsPerMM: 8, headDots: 192, listedByVendor: false),
        USBModel(productId: 0x4025, name: "XG217 (G21)", family: .g, dotsPerMM: 8, headDots: 192, listedByVendor: false),
        USBModel(productId: 0x2099, name: "G25M", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x209d, name: "G21 Pro", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x209e, name: "G28 Pro", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x209f, name: "G21 Plus", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x20a3, name: "G28 Plus", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x20a4, name: "Q25", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x20a5, name: "G25 Plus", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x20a6, name: "Q25 Plus", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x20a7, name: "G25 Plus", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x20a8, name: "Q25 Plus", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x20a9, name: "G25M Plus", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x4020, name: "CG203 (G25)", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x4021, name: "XG206 (G25)", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
        USBModel(productId: 0x4026, name: "XG207 (G25)", family: .g, dotsPerMM: 11.8, headDots: 288, listedByVendor: false),
    ]
    // Bluetooth name prefixes, same source (BT_NAME_PREFIXES, T15_NAME_PREFIXES, E12/E11/UNSUPPORTED).
    public static let bluetoothPrefixes: [BluetoothPrefix] = [
        BluetoothPrefix(prefix: "T0138", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0139", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0181", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0182", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0183", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0184", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0224", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0225", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0216", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0217", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0218", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0219", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0226", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0227", model: "E11", family: .e11),
        BluetoothPrefix(prefix: "T0187", model: "E12", family: .e12),
        BluetoothPrefix(prefix: "T0188", model: "E12", family: .e12),
        BluetoothPrefix(prefix: "T0189", model: "E12", family: .e12),
        BluetoothPrefix(prefix: "T0190", model: "E12", family: .e12),
        BluetoothPrefix(prefix: "T0228", model: "E12", family: .e12),
        BluetoothPrefix(prefix: "T0229", model: "E12", family: .e12),
        BluetoothPrefix(prefix: "T0194", model: "E12", family: .e12),
        BluetoothPrefix(prefix: "T0195", model: "E12", family: .e12),
        BluetoothPrefix(prefix: "T0196", model: "E12", family: .e12),
        BluetoothPrefix(prefix: "T0197", model: "E12", family: .e12),
        BluetoothPrefix(prefix: "T0230", model: "E12", family: .e12),
        BluetoothPrefix(prefix: "T0231", model: "E12", family: .e12),
        BluetoothPrefix(prefix: "T0010", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0026", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0035", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0039", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0043", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0065", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0060", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0126", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0127", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0011", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0028", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0059", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0066", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0036", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0040", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0044", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0071", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0075", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0012", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0027", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0058", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0067", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0037", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0041", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0045", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0061", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0068", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0078", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0073", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0077", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0007", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0025", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0034", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0038", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0042", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0057", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0064", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0017", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0072", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0082", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0087", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0092", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0131", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0135", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0144", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0177", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0180", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0207", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0208", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0222", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0081", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0086", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0091", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0124", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0125", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0132", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0136", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0143", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0176", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0179", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0209", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0210", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0223", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0084", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0089", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0094", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0085", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0090", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0095", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0098", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0133", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0137", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0083", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0088", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0093", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0130", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0134", model: "E10", family: .t15),
        BluetoothPrefix(prefix: "T0001", model: "T10", family: .t15),
        BluetoothPrefix(prefix: "T0002", model: "T10", family: .t15),
        BluetoothPrefix(prefix: "T0003", model: "T10", family: .t15),
        BluetoothPrefix(prefix: "T0004", model: "T10", family: .t15),
        BluetoothPrefix(prefix: "T0005", model: "T10", family: .t15),
        BluetoothPrefix(prefix: "T0008", model: "T10", family: .t15),
        BluetoothPrefix(prefix: "T0009", model: "T10", family: .t15),
        BluetoothPrefix(prefix: "T0074", model: "T10", family: .t15),
        BluetoothPrefix(prefix: "T0006", model: "T11", family: .t15),
        BluetoothPrefix(prefix: "T0032", model: "T12", family: .t15),
        BluetoothPrefix(prefix: "T0232", model: "T1", family: .t15),
        BluetoothPrefix(prefix: "T0236", model: "T10", family: .t15),
        BluetoothPrefix(prefix: "T0070", model: "T10 Plus", family: .t15),
        BluetoothPrefix(prefix: "T0076", model: "T10 Pro", family: .t15),
        BluetoothPrefix(prefix: "T0140", model: "T10 Pro", family: .t15),
        BluetoothPrefix(prefix: "T0079", model: "A10 Plus", family: .t15),
        BluetoothPrefix(prefix: "T0080", model: "A10 Pro", family: .t15),
        BluetoothPrefix(prefix: "T0141", model: "A10 Pro", family: .t15),
        BluetoothPrefix(prefix: "T0096A", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0117A", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0118A", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0129A", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0147B", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0148", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0170", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0178", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0205", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0211", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0212", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0213", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0221", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0162B", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0163B", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0112A", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0101A", model: "T50M Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0046A", model: "T50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0149B", model: "T50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0159B", model: "T50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0200", model: "T50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0100A", model: "T50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0145B", model: "T50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0150B", model: "T50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0201", model: "T50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0151B", model: "T50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0113A", model: "T50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0152B", model: "T50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0160B", model: "T50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0202", model: "T50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0097A", model: "A50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0153B", model: "A50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0161B", model: "A50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0206", model: "A50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0154B", model: "A50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0114A", model: "A50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0146B", model: "A50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0155B", model: "A50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0115A", model: "A50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0156B", model: "A50 Pro", family: .t5080),
        BluetoothPrefix(prefix: "T0053", model: "E16", family: .e16),
        BluetoothPrefix(prefix: "T0105", model: "E16", family: .e16),
        BluetoothPrefix(prefix: "T0054", model: "E16", family: .e16),
        BluetoothPrefix(prefix: "T0107", model: "E16", family: .e16),
        BluetoothPrefix(prefix: "T0055", model: "E16", family: .e16),
        BluetoothPrefix(prefix: "T0106", model: "E16", family: .e16),
        BluetoothPrefix(prefix: "T0122", model: "E16", family: .e16),
        BluetoothPrefix(prefix: "T0123", model: "E16", family: .e16),
        BluetoothPrefix(prefix: "T0047", model: "T16", family: .e16),
        BluetoothPrefix(prefix: "T0052", model: "T16", family: .e16),
        BluetoothPrefix(prefix: "T0056", model: "A16", family: .e16),
        BluetoothPrefix(prefix: "T0069", model: "A16", family: .e16),
    ]
}
