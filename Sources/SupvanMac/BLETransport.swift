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
    case disconnected

    public var description: String {
        switch self {
        case .poweredOff(let s): return "Bluetooth is not available (\(s))"
        case .notFound: return "Could not find the printer. Is it on, and is the phone app closed?"
        case .connectFailed(let s): return "Could not connect: \(s)"
        case .noSupvanService: return "The device does not offer a known Supvan Bluetooth service"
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
    guard let n = name?.uppercased() else { return false }
    return namePrefixes.contains { n.hasPrefix($0) }
}

/// One central, one printer. All CoreBluetooth callbacks run on `queue`.
public final class BLETransport: NSObject, ByteTransport, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    public var onReceive: (([UInt8]) -> Void)?
    public var onDisconnect: ((Error?) -> Void)?

    private let queue = DispatchQueue(label: "supvan-mac.ble")
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var withResponse = false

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

    public var connectedName: String? { peripheral?.name }
    public var connectedID: UUID? { peripheral?.identifier }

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
        peripherals[p.identifier] = p
        discovered[p.identifier] = DiscoveredPrinter(id: p.identifier, name: name ?? "Unnamed", rssi: RSSI.intValue)
    }

    /// Connect by identifier (remembered from a scan), else to the strongest printer found.
    public func connect(to id: UUID?) async throws {
        try await poweredOn()
        var target: CBPeripheral?
        if let id {
            target = queue.sync { peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first }
        }
        if target == nil {
            let found = try await scan(seconds: 5)
            let pick = id.flatMap { want in found.first { $0.id == want } } ?? found.first
            target = pick.flatMap { p in queue.sync { peripherals[p.id] } }
        }
        guard let p = target else { throw BLEError.notFound }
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
        writeChar = nil; notifyChar = nil
        for c in [connectCont, setupCont, writeCont].compactMap({ $0 }) { c.resume(throwing: BLEError.disconnected) }
        connectCont = nil; setupCont = nil; writeCont = nil
        readyCont?.resume(); readyCont = nil
        onDisconnect?(error)
    }

    public func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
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
        guard let layout = layouts.first(where: { $0.service == service.uuid }), let chars = service.characteristics,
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
        if let error { setupCont?.resume(throwing: BLEError.connectFailed(error.localizedDescription)) } else { setupCont?.resume() }
        setupCont = nil
    }

    public func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard let v = c.value, !v.isEmpty else { return }
        onReceive?([UInt8](v))
    }

    public func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        if let error { writeCont?.resume(throwing: BLEError.connectFailed(error.localizedDescription)) } else { writeCont?.resume() }
        writeCont = nil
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
