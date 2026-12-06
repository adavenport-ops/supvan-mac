#if canImport(CoreBluetooth)
@preconcurrency import CoreBluetooth
import Foundation
import SupvanCore

public enum BluetoothReadScope: Sendable { case standardInformation, allReadable }

struct BluetoothAttribute: Hashable {
    let service: String
    let characteristic: String
}

public struct BluetoothField: Sendable, Equatable {
    public let name: String
    public let value: String
}

public struct BluetoothCharacteristic: Sendable {
    public let name: String
    public let value: String
    public let descriptors: [BluetoothField]
    public let descriptorIssue: String?
}

public struct BluetoothService: Sendable {
    public let uuid: String
    public let characteristics: [BluetoothCharacteristic]
}

public struct BluetoothDetails: Sendable {
    public let identifier: UUID
    public var link: [BluetoothField]
    public let advertisement: [BluetoothField]
    public var services: [BluetoothService] = []
    public var inspectionNotes: [String] = []

    static func advertisement(_ data: [String: Any], rssi: Int) -> [BluetoothField] {
        var fields: [BluetoothField] = []
        func add(_ name: String, _ value: String?) {
            if let value { fields.append(BluetoothField(name: name, value: value)) }
        }
        add("Signal at scan", rssi == 127 ? "Unavailable" : "\(rssi) dBm")
        add("Advertised name", data[CBAdvertisementDataLocalNameKey] as? String)
        add("Transmit power", (data[CBAdvertisementDataTxPowerLevelKey] as? NSNumber).map { "\($0) dBm" })
        add("Accepts connections", (data[CBAdvertisementDataIsConnectable] as? NSNumber).map { $0.boolValue ? "Yes" : "No" })
        for (key, name) in [(CBAdvertisementDataServiceUUIDsKey, "Advertised services"),
                            (CBAdvertisementDataOverflowServiceUUIDsKey, "Overflow services"),
                            (CBAdvertisementDataSolicitedServiceUUIDsKey, "Solicited services")] {
            add(name, (data[key] as? [CBUUID])?.map(\.uuidString).joined(separator: ", "))
        }
        add("Manufacturer data", (data[CBAdvertisementDataManufacturerDataKey] as? Data).map { hex(Array($0), separator: " ") })
        for (uuid, bytes) in (data[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] ?? [:]).sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            add("Service data \(uuid.uuidString)", hex(Array(bytes), separator: " "))
        }
        return fields
    }
}

// Bluetooth SIG Assigned Numbers, Device Information Service 1.2 §3 and Battery Service 1.1 §3.
// Values outside these standard information fields are shown as raw bytes on explicit request.
enum StandardBluetoothField {
    static let textFields = ["2A29": "Manufacturer", "2A24": "Model number", "2A25": "Serial number",
                             "2A27": "Hardware revision", "2A26": "Firmware revision", "2A28": "Software revision"]
    static let deviceFields = textFields.merging(["2A23": "System ID", "2A2A": "Regulatory certification",
                                                  "2A50": "Plug and Play ID", "2BFF": "Unique device identification"]) { first, _ in first }
    static let batteryFields = ["2A19": "Battery level", "2BED": "Battery level status", "2BEF": "Estimated service date",
                                "2BE9": "Battery critical status", "2BF0": "Battery energy status", "2BEE": "Battery time status",
                                "2BEA": "Battery health status", "2BEB": "Battery health information", "2BEC": "Battery information"]

    static func name(service: String, characteristic: String) -> String? {
        switch service {
        case "180A": return deviceFields[characteristic]
        case "180F": return batteryFields[characteristic]
        default: return nil
        }
    }

    static func display(_ data: Data, characteristic: String) -> String {
        if data.isEmpty { return "Empty value" }
        if characteristic == "2A19", data.count == 1, let n = data.first, n <= 100 { return "\(n)%" }
        if textFields[characteristic] != nil, let value = String(data: data, encoding: .utf8),
           !value.isEmpty, value.rangeOfCharacter(from: .controlCharacters) == nil { return value }
        return hex(Array(data), separator: " ")
    }

    static func properties(_ p: CBCharacteristicProperties) -> String {
        let flags: [(CBCharacteristicProperties, String)] = [
            (.broadcast, "broadcast"), (.read, "read"), (.writeWithoutResponse, "write without response"),
            (.write, "write"), (.notify, "notify"), (.indicate, "indicate"),
            (.authenticatedSignedWrites, "signed writes"), (.extendedProperties, "extended properties"),
            (.notifyEncryptionRequired, "encrypted notify"), (.indicateEncryptionRequired, "encrypted indicate")
        ]
        return (flags.compactMap { p.contains($0.0) ? $0.1 : nil } + [String(format: "0x%04X", p.rawValue)]).joined(separator: ", ")
    }
}

/// Runs on the transport's serial delegate queue. Exactly one discovery or read is outstanding.
final class BluetoothInspection {
    private let scope: BluetoothReadScope
    private let reserved: Set<BluetoothAttribute>
    private let discover: (CBService) -> Void
    private let read: (CBCharacteristic) -> Void
    private let discoverDescriptors: (CBCharacteristic) -> Void
    private let readDescriptor: (CBDescriptor) -> Void
    private let readSignal: () -> Void
    private var report: BluetoothDetails
    private let completion: (BluetoothDetails) -> Void
    private enum Phase { case services, characteristics, value, descriptors, descriptorValue, signal, finished }
    private var phase = Phase.services
    private(set) var progress = 0
    private var discovered: [CBService] = []
    private var services: ArraySlice<CBService> = []
    private var currentService: CBService?
    private var characteristics: ArraySlice<CBCharacteristic> = []
    private var currentCharacteristic: CBCharacteristic?
    private var readResults: [ObjectIdentifier: String] = [:]
    private var discoveredDescriptors: [ObjectIdentifier: [CBDescriptor]] = [:]
    private var descriptorIssues: [ObjectIdentifier: String] = [:]
    private var descriptors: ArraySlice<CBDescriptor> = []
    private var currentDescriptor: CBDescriptor?
    private var descriptorResults: [ObjectIdentifier: String] = [:]

    init(report: BluetoothDetails, scope: BluetoothReadScope, reserved: Set<BluetoothAttribute>,
         discover: @escaping (CBService) -> Void, read: @escaping (CBCharacteristic) -> Void,
         discoverDescriptors: @escaping (CBCharacteristic) -> Void, readDescriptor: @escaping (CBDescriptor) -> Void,
         readSignal: @escaping () -> Void,
         completion: @escaping (BluetoothDetails) -> Void) {
        self.report = report
        self.scope = scope
        self.reserved = reserved
        self.discover = discover
        self.read = read
        self.discoverDescriptors = discoverDescriptors
        self.readDescriptor = readDescriptor
        self.readSignal = readSignal
        self.completion = completion
    }

    func didFindServices(_ result: [CBService]?, error: Error?) {
        guard phase == .services else { return }
        progress += 1
        if let error { finishWith(error.localizedDescription); return }
        discovered = result ?? []
        services = discovered[...]
        nextService()
    }

    private func nextService() {
        currentService = services.popFirst()
        guard let currentService else {
            phase = .signal
            readSignal()
            return
        }
        phase = .characteristics
        discover(currentService)
    }

    func didFindCharacteristics(in service: CBService, error: Error?) {
        guard phase == .characteristics, service === currentService else { return }
        progress += 1
        if let error {
            report.inspectionNotes.append("\(service.uuid.uuidString): \(error.localizedDescription)")
            characteristics = []
        } else {
            characteristics = (service.characteristics ?? []).filter { characteristic in
                if scope == .allReadable { return !isReserved(characteristic, in: service) }
                return valueSkipReason(for: characteristic, service: service) == nil
            }[...]
        }
        nextCharacteristic()
    }

    private func isReserved(_ characteristic: CBCharacteristic, in service: CBService) -> Bool {
        reserved.contains(BluetoothAttribute(service: service.uuid.uuidString, characteristic: characteristic.uuid.uuidString))
    }

    private func valueSkipReason(for characteristic: CBCharacteristic, service: CBService) -> String? {
        if isReserved(characteristic, in: service) { return "Reserved for the print connection" }
        guard characteristic.properties.contains(.read) else { return "Read unavailable" }
        if scope == .standardInformation, StandardBluetoothField.name(service: service.uuid.uuidString, characteristic: characteristic.uuid.uuidString) == nil {
            return "Value not requested"
        }
        return nil
    }

    private func nextCharacteristic() {
        currentCharacteristic = characteristics.popFirst()
        guard let currentCharacteristic else { nextService(); return }
        if currentCharacteristic.properties.contains(.read) {
            phase = .value
            read(currentCharacteristic)
        } else {
            // A descriptor has its own permissions, independently of its characteristic value.
            beginDescriptors(for: currentCharacteristic)
        }
    }

    private func beginDescriptors(for characteristic: CBCharacteristic) {
        phase = .descriptors
        discoverDescriptors(characteristic)
    }

    private func finish() {
        guard phase != .finished else { return }
        phase = .finished
        report.services = discovered.map { service in
            let fields = (service.characteristics ?? []).map { c in
                let id = c.uuid.uuidString
                let name = StandardBluetoothField.name(service: service.uuid.uuidString, characteristic: id).map { "\($0) (\(id))" } ?? id
                let capabilities = StandardBluetoothField.properties(c.properties)
                let key = ObjectIdentifier(c)
                let skipped = valueSkipReason(for: c, service: service)
                let result = readResults[key] ?? skipped ?? "Read incomplete"
                let children = (discoveredDescriptors[key] ?? []).map { d in
                    BluetoothField(name: d.uuid.uuidString, value: descriptorResults[ObjectIdentifier(d)] ?? "Read incomplete")
                }
                var issue = descriptorIssues[key]
                if issue == nil, scope == .allReadable, !isReserved(c, in: service), discoveredDescriptors[key] == nil {
                    issue = "Descriptor discovery incomplete"
                }
                return BluetoothCharacteristic(name: name, value: "\(result) · \(capabilities)", descriptors: children, descriptorIssue: issue)
            }
            return BluetoothService(uuid: service.uuid.uuidString, characteristics: fields)
        }
        completion(report)
    }

    func didRead(_ c: CBCharacteristic, error: Error?) {
        guard phase == .value, c === currentCharacteristic, let service = currentService else { return }
        progress += 1
        let isStandard = StandardBluetoothField.name(service: service.uuid.uuidString, characteristic: c.uuid.uuidString) != nil
        let value = c.value.map { data in
            if data.isEmpty { return "Empty value" }
            return isStandard ? StandardBluetoothField.display(data, characteristic: c.uuid.uuidString) : hex(Array(data), separator: " ")
        } ?? "No value returned"
        readResults[ObjectIdentifier(c)] = error.map { "Read failed: \($0.localizedDescription)" } ?? value
        if scope == .allReadable {
            beginDescriptors(for: c)
        } else { nextCharacteristic() }
    }

    func didFindDescriptors(for c: CBCharacteristic, error: Error?) {
        guard phase == .descriptors, c === currentCharacteristic else { return }
        progress += 1
        if let error {
            descriptorIssues[ObjectIdentifier(c)] = "Descriptor discovery failed: \(error.localizedDescription)"
            nextCharacteristic()
            return
        }
        let found = c.descriptors ?? []
        discoveredDescriptors[ObjectIdentifier(c)] = found
        descriptors = found[...]
        nextDescriptor()
    }

    private func nextDescriptor() {
        currentDescriptor = descriptors.popFirst()
        guard let currentDescriptor else { nextCharacteristic(); return }
        phase = .descriptorValue
        readDescriptor(currentDescriptor)
    }

    func didReadDescriptor(_ descriptor: CBDescriptor, error: Error?) {
        guard phase == .descriptorValue, descriptor === currentDescriptor else { return }
        progress += 1
        let value: String
        if let error { value = "Read failed: \(error.localizedDescription)" }
        else {
            // CBDescriptor.value exposes a type specific to the descriptor (Apple CBUUID documentation).
            switch descriptor.value {
            case let bytes as Data: value = bytes.isEmpty ? "Empty value" : hex(Array(bytes), separator: " ")
            case let text as String: value = text.isEmpty ? "Empty value" : text
            case let number as NSNumber: value = number.stringValue
            case let items as [CBDescriptor]: value = items.map { $0.uuid.uuidString }.joined(separator: ", ")
            case nil: value = "No value returned"
            default: value = "Unrecognised descriptor value"
            }
        }
        descriptorResults[ObjectIdentifier(descriptor)] = value
        nextDescriptor()
    }

    func didReadSignal(_ rssi: Int, error: Error?) {
        guard phase == .signal else { return }
        let value = error?.localizedDescription ?? (rssi == 127 ? "Unavailable" : "\(rssi) dBm")
        report.link.append(BluetoothField(name: "Connected signal", value: value))
        finish()
    }

    func finishWith(_ message: String) {
        report.inspectionNotes.append(message)
        finish()
    }
}
#endif
