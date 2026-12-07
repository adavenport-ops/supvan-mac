// CoreBluetooth link to the E11: GATT service FEE7, characteristic FEC1 for
// both write (without response) and notify. The two fallback layouts are the
// other ones the vendor app probes for (marco308 printer.py GATT_LAYOUTS).
// The printer takes one BLE connection: close the phone app first.

#if canImport(CoreBluetooth)
// CBPeripheral and CBCharacteristic are not Sendable; every use is confined
// to the central manager's queue, so the warnings are suppressed here.
@preconcurrency import CoreBluetooth
import SupvanCore
import Foundation

public struct DiscoveredPrinter: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int
}

public enum BLEError: Error, CustomStringConvertible {
    case poweredOff(String)
    case notFound
    case connectFailed(String)
    case noSupvanService
    case incompatibleModel(String, Family)
    case disconnected

    public var description: String {
        switch self {
        case .poweredOff(let s): return "Bluetooth is not available (\(s))"
        case .notFound: return "Could not find the printer. Is it on, and is the phone app closed?"
        case .connectFailed(let s): return "Could not connect: \(s)"
        case .noSupvanService: return "The device does not offer a known Supvan Bluetooth service"
        case .incompatibleModel(let model, let family): return "\(model) was found. This print workspace supports the \(family.rawValue.uppercased())."
        case .disconnected: return "The printer disconnected"
        }
    }
}

private struct GattLayout {
    let service: CBUUID, notify: CBUUID, write: CBUUID
}

private let layouts = [
    GattLayout(service: CBUUID(string: "FEE7"), notify: CBUUID(string: "FEC1"), write: CBUUID(string: "FEC1")),
    GattLayout(service: CBUUID(string: "0000E0FF-3C17-D293-8E48-14FE2E4DA212"), notify: CBUUID(string: "FFE1"), write: CBUUID(string: "FFE9")),
    GattLayout(service: CBUUID(string: "FF00"), notify: CBUUID(string: "FF01"), write: CBUUID(string: "FF02")),
]

private let namePrefixes = ["T0", "E1", "SUPVAN", "KATASYMBOL"]

public func looksLikePrinter(name: String?, services: [CBUUID]) -> Bool {
    if services.contains(where: { s in layouts.contains { $0.service == s } }) { return true }
    if Lineup.identify(bluetoothName: name) != nil { return true }
    guard let n = name?.uppercased() else { return false }
    return namePrefixes.contains { n.hasPrefix($0) }
}

/// One central, one printer. All CoreBluetooth callbacks run on `queue`.
public final class BLETransport: NSObject, ByteTransport, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    public var onReceive: (([UInt8]) -> Void)?
    public var onDisconnect: ((Error?) -> Void)?
    public var onStateChange: ((CBManagerState) -> Void)?

    private let queue = DispatchQueue(label: "supvan-mac.ble")
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var withResponse = false
    private var advertisements: [UUID: [BluetoothField]] = [:]
    private var inspection: BluetoothInspection?
    private var inspectionTimedOut = false
    private var lastInspection: BluetoothDetails?

    private var stateWaiters: [CheckedContinuation<Void, Error>] = []
    private var discovered: [UUID: DiscoveredPrinter] = [:]
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var connectCont: CheckedContinuation<Void, Error>?
    private var setupCont: CheckedContinuation<Void, Error>?
    private var writeCont: CheckedContinuation<Void, Error>?
    private var readyCont: CheckedContinuation<Void, Never>?

    public override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: queue)
    }

    public var connectedName: String? { queue.sync { peripheral?.name } }
    public var connectedID: UUID? { queue.sync { peripheral?.identifier } }
    public var managerState: CBManagerState { queue.sync { central.state } }

    private func linkDetails() -> BluetoothDetails? {
        guard let p = peripheral, p.state == .connected, let w = writeChar, let n = notifyChar else { return nil }
        let link = [
            BluetoothField(name: "Print service", value: w.service?.uuid.uuidString ?? "Unavailable"),
            BluetoothField(name: "Write characteristic", value: w.uuid.uuidString),
            BluetoothField(name: "Notification characteristic", value: n.uuid.uuidString),
            BluetoothField(name: "Write mode", value: withResponse ? "With response" : "Without response"),
            BluetoothField(name: "Maximum write", value: "\(p.maximumWriteValueLength(for: withResponse ? .withResponse : .withoutResponse)) bytes")
        ]
        return BluetoothDetails(identifier: p.identifier, link: link, advertisement: advertisements[p.identifier] ?? [])
    }

    public var connectionDetails: BluetoothDetails? { queue.sync { linkDetails() } }

    /// Optional, read-only GATT inventory. A missing diagnostic callback cannot hold up printing.
    public func inspectBluetooth(_ scope: BluetoothReadScope = .standardInformation) async -> BluetoothDetails? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard let p = self.peripheral, var report = self.linkDetails() else {
                    continuation.resume(returning: nil)
                    return
                }
                guard self.inspection == nil, !self.inspectionTimedOut else {
                    if self.inspectionTimedOut, let previous = self.lastInspection {
                        continuation.resume(returning: previous)
                    } else {
                        report.inspectionNotes = ["Bluetooth discovery is in progress."]
                        continuation.resume(returning: report)
                    }
                    return
                }
                let reserved = [self.writeChar, self.notifyChar].compactMap { c -> BluetoothAttribute? in
                    guard let c, let service = c.service else { return nil }
                    return BluetoothAttribute(service: service.uuid.uuidString, characteristic: c.uuid.uuidString)
                }
                guard reserved.count == 2 else {
                    report.inspectionNotes = ["The print service changed. Reconnect to inspect Bluetooth values."]
                    continuation.resume(returning: report)
                    return
                }
                let request = BluetoothInspection(report: report, scope: scope, reserved: Set(reserved),
                    discover: { p.discoverCharacteristics(nil, for: $0) }, read: { p.readValue(for: $0) },
                    discoverDescriptors: { p.discoverDescriptors(for: $0) }, readDescriptor: { p.readValue(for: $0) },
                    readSignal: { p.readRSSI() }) { [weak self] result in
                        self?.inspection = nil
                        self?.lastInspection = result
                        continuation.resume(returning: result)
                    }
                self.inspection = request
                p.discoverServices(nil)
                self.checkProgress(of: request)
            }
        }
    }

    private func checkProgress(of request: BluetoothInspection) {
        let progress = request.progress
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak request] in
            guard let self, let request, self.inspection === request else { return }
            if progress != request.progress { self.checkProgress(of: request); return }
            // Do not start another discovery on this connection while a late callback is possible.
            self.inspectionTimedOut = true
            request.finishWith("Bluetooth discovery timed out. Reconnect to inspect again.")
        }
    }

    private func poweredOn() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                switch self.central.state {
                case .poweredOn: c.resume()
                case .unknown, .resetting: self.stateWaiters.append(c)
                case .unauthorized: c.resume(throwing: BLEError.poweredOff("not authorised; allow Bluetooth in System Settings > Privacy & Security"))
                case .unsupported: c.resume(throwing: BLEError.poweredOff("unsupported"))
                default: c.resume(throwing: BLEError.poweredOff("off"))
                }
            }
        }
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        onStateChange?(central.state)
        let waiters = stateWaiters
        stateWaiters.removeAll()
        for w in waiters {
            if central.state == .poweredOn { w.resume() } else { w.resume(throwing: BLEError.poweredOff("state \(central.state.rawValue)")) }
        }
    }

    /// Scan for `seconds` and return printers, strongest first.
    public func scan(seconds: Double = 5) async throws -> [DiscoveredPrinter] {
        try await poweredOn()
        queue.sync {
            discovered.removeAll()
            advertisements.removeAll()
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        return queue.sync {
            central.stopScan()
            return discovered.values.sorted { $0.rssi > $1.rssi }
        }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? p.name
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        guard looksLikePrinter(name: name, services: services) else { return }
        advertisements[p.identifier] = BluetoothDetails.advertisement(advertisementData, rssi: RSSI.intValue)
        peripherals[p.identifier] = p
        discovered[p.identifier] = DiscoveredPrinter(id: p.identifier, name: name ?? "Unnamed", rssi: RSSI.intValue)
    }

    /// The explicit selection wins. Automatic selection favours a known supported printer, then an unclassified one.
    static func select(from printers: [DiscoveredPrinter], id: UUID?, family: Family?) -> DiscoveredPrinter? {
        if let id { return printers.first { $0.id == id } }
        guard let family else { return printers.first }
        return printers.first { Lineup.identify(bluetoothName: $0.name)?.family == family }
            ?? printers.first { Lineup.identify(bluetoothName: $0.name) == nil } ?? printers.first
    }

    static func checkFamily(_ family: Family, advertisedName: String?, peripheralName: String?) throws {
        let identity = Lineup.identify(bluetoothName: advertisedName) ?? Lineup.identify(bluetoothName: peripheralName)
        if let identity, identity.family != family { throw BLEError.incompatibleModel(identity.model, family) }
    }

    /// Connect by identifier (remembered from a scan), else to the strongest printer found.
    public func connect(to id: UUID?, requiringFamily family: Family? = nil) async throws {
        try await poweredOn()
        var target: CBPeripheral?
        if let id {
            target = queue.sync { peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first }
        }
        if target == nil {
            let found = try await scan(seconds: 5)
            let pick = Self.select(from: found, id: id, family: family)
            target = pick.flatMap { p in queue.sync { peripherals[p.id] } }
        }
        guard let p = target else { throw BLEError.notFound }
        if let family {
            try queue.sync { try Self.checkFamily(family, advertisedName: discovered[p.identifier]?.name, peripheralName: p.name) }
        }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                self.peripheral = p
                p.delegate = self
                self.connectCont = c
                self.central.connect(p, options: nil)
            }
        }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                guard self.peripheral === p, p.state == .connected else { c.resume(throwing: BLEError.disconnected); return }
                self.setupCont = c
                p.discoverServices(layouts.map(\.service))
            }
        }
    }

    public func disconnect() {
        queue.sync {
            if let p = peripheral { central.cancelPeripheralConnection(p) }
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectCont?.resume(); connectCont = nil
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        connectCont?.resume(throwing: BLEError.connectFailed(error?.localizedDescription ?? "unknown")); connectCont = nil
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral === peripheral else { return }
        inspection?.finishWith("Printer disconnected during Bluetooth discovery.")
        inspectionTimedOut = false
        lastInspection = nil
        self.peripheral = nil
        writeChar = nil; notifyChar = nil
        for c in [connectCont, setupCont, writeCont].compactMap({ $0 }) { c.resume(throwing: BLEError.disconnected) }
        connectCont = nil; setupCont = nil; writeCont = nil
        readyCont?.resume(); readyCont = nil
        onDisconnect?(error)
    }

    public func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === peripheral else { return }
        if let inspection { inspection.didFindServices(p.services, error: error); return }
        guard setupCont != nil else { return }
        guard error == nil, let services = p.services else {
            setupCont?.resume(throwing: BLEError.connectFailed(error?.localizedDescription ?? "no services")); setupCont = nil
            return
        }
        guard let (svc, layout) = layouts.lazy.compactMap({ l in services.first { $0.uuid == l.service }.map { ($0, l) } }).first else {
            setupCont?.resume(throwing: BLEError.noSupvanService); setupCont = nil
            return
        }
        p.discoverCharacteristics([layout.notify, layout.write], for: svc)
    }

    public func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard p === peripheral else { return }
        if let inspection { inspection.didFindCharacteristics(in: service, error: error); return }
        guard setupCont != nil else { return }
        guard error == nil, let layout = layouts.first(where: { $0.service == service.uuid }), let chars = service.characteristics,
              let n = chars.first(where: { $0.uuid == layout.notify }), let w = chars.first(where: { $0.uuid == layout.write }) else {
            setupCont?.resume(throwing: BLEError.noSupvanService); setupCont = nil
            return
        }
        notifyChar = n
        writeChar = w
        withResponse = !w.properties.contains(.writeWithoutResponse)
        p.setNotifyValue(true, for: n)
    }

    public func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard p === peripheral, c === notifyChar else { return }
        if let error { setupCont?.resume(throwing: BLEError.connectFailed(error.localizedDescription)) } else { setupCont?.resume() }
        setupCont = nil
    }

    public func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard p === peripheral else { return }
        guard let n = notifyChar, c.uuid == n.uuid, c.service?.uuid == n.service?.uuid else {
            inspection?.didRead(c, error: error)
            return
        }
        guard error == nil, let v = c.value, !v.isEmpty else { return }
        onReceive?([UInt8](v))
    }

    public func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        if let error { writeCont?.resume(throwing: BLEError.connectFailed(error.localizedDescription)) } else { writeCont?.resume() }
        writeCont = nil
    }

    public func peripheral(_ p: CBPeripheral, didDiscoverDescriptorsFor c: CBCharacteristic, error: Error?) {
        guard p === peripheral else { return }
        inspection?.didFindDescriptors(for: c, error: error)
    }

    public func peripheral(_ p: CBPeripheral, didUpdateValueFor descriptor: CBDescriptor, error: Error?) {
        guard p === peripheral else { return }
        inspection?.didReadDescriptor(descriptor, error: error)
    }

    public func peripheral(_ p: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard p === peripheral else { return }
        inspection?.didReadSignal(RSSI.intValue, error: error)
    }

    public func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
        readyCont?.resume(); readyCont = nil
    }

    /// One GATT write per call; the driver already splits data frames into 128-byte pieces.
    public func write(_ data: [UInt8]) async throws {
        // queue.sync would deadlock if write were ever called on the BLE queue itself.
        dispatchPrecondition(condition: .notOnQueue(queue))
        let (peer, char) = queue.sync { (peripheral, writeChar) }
        guard let p = peer, let w = char else { throw BLEError.disconnected }
        if withResponse {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                queue.async {
                    self.writeCont = c
                    p.writeValue(Data(data), for: w, type: .withResponse)
                }
            }
        } else {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                queue.async {
                    if p.canSendWriteWithoutResponse { c.resume() } else { self.readyCont = c }
                }
            }
            queue.async { p.writeValue(Data(data), for: w, type: .withoutResponse) }
        }
    }
}
#endif
