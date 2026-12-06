#if canImport(CoreBluetooth)
import CoreBluetooth
@testable import SupvanMac
import XCTest

final class BluetoothDetailsTests: XCTestCase {
    func testStandardInformationFieldsMatchTheirAssignedServices() {
        XCTAssertEqual(StandardBluetoothField.name(service: "180A", characteristic: "2A26"), "Firmware revision")
        XCTAssertEqual(StandardBluetoothField.name(service: "180F", characteristic: "2A19"), "Battery level")
        XCTAssertNil(StandardBluetoothField.name(service: "FEE7", characteristic: "2A19"))
        XCTAssertNil(StandardBluetoothField.name(service: "180F", characteristic: "FEC1"))
        XCTAssertNil(StandardBluetoothField.name(service: "180A", characteristic: "2A19"))
    }

    func testUnknownBatteryOrMalformedTextRetainsBytes() {
        XCTAssertEqual(StandardBluetoothField.display(Data([100]), characteristic: "2A19"), "100%")
        XCTAssertEqual(StandardBluetoothField.display(Data([255]), characteristic: "2A19"), "ff")
        XCTAssertEqual(StandardBluetoothField.display(Data([99, 99]), characteristic: "2A19"), "63 63")
        XCTAssertEqual(StandardBluetoothField.display(Data([0, 0xff]), characteristic: "2A24"), "00 ff")
        XCTAssertEqual(StandardBluetoothField.display(Data("E11".utf8), characteristic: "2A24"), "E11")
    }

    func testInspectionSerialisesReadsAndKeepsPrintChannelsReserved() throws {
        let make = { (id: String, value: UInt8) in
            CBMutableCharacteristic(type: CBUUID(string: id), properties: .read, value: Data([value]), permissions: .readable)
        }
        let vendor = CBMutableService(type: CBUUID(string: "FEE7"), primary: true)
        let reserved = make("FEC1", 0x01)
        let custom = make("2A19", 82) // Same characteristic ID as battery, different service.
        let descriptor = CBMutableDescriptor(type: CBUUID(string: "2901"), value: "Tape")
        let denied = CBMutableDescriptor(type: CBUUID(string: "2904"), value: Data([0x02, 0, 0, 0, 0, 0, 0]))
        custom.descriptors = [descriptor, denied]
        let readError = NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Access denied"])
        let writeOnly = CBMutableCharacteristic(type: CBUUID(string: "FFF1"), properties: .write, value: nil, permissions: .writeable)
        let notifyOnly = CBMutableCharacteristic(type: CBUUID(string: "FFF2"), properties: .notify, value: nil, permissions: [])
        let writeName = CBMutableDescriptor(type: CBUUID(string: "2901"), value: "Control")
        let notifyName = CBMutableDescriptor(type: CBUUID(string: "2901"), value: "Updates")
        writeOnly.descriptors = [writeName]
        notifyOnly.descriptors = [notifyName]
        vendor.characteristics = [reserved, custom, writeOnly, notifyOnly]
        let battery = CBMutableService(type: CBUUID(string: "180F"), primary: true)
        let charge = make("2A19", 82)
        battery.characteristics = [charge]

        for scope in [BluetoothReadScope.standardInformation, .allReadable] {
            var discovered: [String] = []
            var reads: [CBCharacteristic] = []
            var descriptorDiscoveries: [CBCharacteristic] = []
            var descriptorReads: [CBDescriptor] = []
            var results: [BluetoothDetails] = []
            var signalRequests = 0
            let initial = BluetoothDetails(identifier: UUID(), link: [], advertisement: [])
            let request = BluetoothInspection(report: initial, scope: scope,
                reserved: [BluetoothAttribute(service: "FEE7", characteristic: "FEC1")],
                discover: { discovered.append($0.uuid.uuidString) }, read: { reads.append($0) },
                discoverDescriptors: { descriptorDiscoveries.append($0) }, readDescriptor: { descriptorReads.append($0) },
                readSignal: { signalRequests += 1 }, completion: { results.append($0) })
            request.didFindServices([vendor, battery], error: nil)
            XCTAssertEqual(discovered, ["FEE7"])
            request.didFindCharacteristics(in: vendor, error: nil)
            if scope == .allReadable {
                XCTAssertEqual(reads, [custom])
                request.didRead(charge, error: nil) // An unsolicited callback cannot advance the read.
                XCTAssertEqual(discovered, ["FEE7"])
                request.didRead(custom, error: nil)
                XCTAssertEqual(descriptorDiscoveries, [custom])
                XCTAssertEqual(discovered, ["FEE7"])
                request.didFindDescriptors(for: custom, error: nil)
                XCTAssertEqual(descriptorReads, [descriptor])
                request.didReadDescriptor(denied, error: nil)
                XCTAssertEqual(descriptorReads, [descriptor])
                request.didReadDescriptor(descriptor, error: nil)
                XCTAssertEqual(descriptorReads, [descriptor, denied])
                request.didReadDescriptor(denied, error: readError)
                XCTAssertEqual(descriptorDiscoveries, [custom, writeOnly])
                request.didFindDescriptors(for: writeOnly, error: nil)
                XCTAssertEqual(descriptorReads.last, writeName)
                request.didReadDescriptor(writeName, error: nil)
                XCTAssertEqual(descriptorDiscoveries, [custom, writeOnly, notifyOnly])
                request.didRead(notifyOnly, error: nil) // Unsolicited notification during descriptor discovery.
                request.didFindDescriptors(for: notifyOnly, error: nil)
                XCTAssertEqual(descriptorReads.last, notifyName)
                request.didReadDescriptor(notifyName, error: nil)
            } else {
                XCTAssertTrue(reads.isEmpty)
            }
            XCTAssertEqual(discovered, ["FEE7", "180F"])
            request.didFindCharacteristics(in: battery, error: nil)
            XCTAssertTrue(reads.last === charge)
            request.didRead(charge, error: nil)
            if scope == .allReadable {
                XCTAssertEqual(descriptorDiscoveries, [custom, writeOnly, notifyOnly, charge])
                XCTAssertEqual(signalRequests, 0)
                request.didFindDescriptors(for: charge, error: readError)
            } else { XCTAssertTrue(descriptorDiscoveries.isEmpty) }
            XCTAssertEqual(reads, scope == .allReadable ? [custom, charge] : [charge])
            XCTAssertEqual(signalRequests, 1)
            XCTAssertTrue(results.isEmpty)
            request.didReadSignal(-52, error: nil)
            request.finishWith("late callback")
            XCTAssertEqual(results.count, 1)
            let result = try XCTUnwrap(results.first)
            XCTAssertEqual(result.link.last?.value, "-52 dBm")
            XCTAssertEqual(result.services.map(\.uuid), ["FEE7", "180F"])
            XCTAssertTrue(result.services[0].characteristics[0].value.contains("Reserved"))
            XCTAssertTrue(result.services[0].characteristics[1].value.hasPrefix(scope == .allReadable ? "52 ·" : "Value not requested"))
            for (offset, name) in [(2, "Control"), (3, "Updates")] {
                let characteristic = result.services[0].characteristics[offset]
                XCTAssertTrue(characteristic.value.contains("Read unavailable"))
                XCTAssertEqual(characteristic.descriptors.map(\.value), scope == .allReadable ? [name] : [])
                XCTAssertNil(characteristic.descriptorIssue)
            }
            XCTAssertTrue(result.services[1].characteristics[0].value.hasPrefix("82%"))
            let values = result.services[0].characteristics[1].descriptors.map(\.value)
            XCTAssertEqual(values, scope == .allReadable ? ["Tape", "Read failed: Access denied"] : [])
            XCTAssertEqual(result.services[1].characteristics[0].descriptorIssue, scope == .allReadable ? "Descriptor discovery failed: Access denied" : nil)
        }
    }

    func testInterruptedInspectionIncludesDiscoveredServicesAndCompletesOnce() throws {
        let service = CBMutableService(type: CBUUID(string: "180A"), primary: true)
        let name = CBMutableCharacteristic(type: CBUUID(string: "2A24"), properties: .read, value: nil, permissions: .readable)
        service.characteristics = [name]
        var results: [BluetoothDetails] = []
        let request = BluetoothInspection(report: BluetoothDetails(identifier: UUID(), link: [], advertisement: []),
            scope: .standardInformation, reserved: [], discover: { _ in }, read: { _ in },
            discoverDescriptors: { _ in }, readDescriptor: { _ in }, readSignal: {}, completion: { results.append($0) })
        request.didFindServices([service], error: nil)
        request.didFindCharacteristics(in: service, error: nil)
        request.finishWith("Disconnected")
        request.didRead(name, error: nil)
        let report = try XCTUnwrap(results.first)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(report.inspectionNotes, ["Disconnected"])
        XCTAssertTrue(report.services.first?.characteristics.first?.value.contains("Read incomplete") == true)
    }

    func testCompatiblePrinterSelectionPreservesExplicitChoiceAndAdvertisingIdentity() throws {
        let unsupported = DiscoveredPrinter(id: UUID(), name: "T0187abc", rssi: -20)
        let generic = DiscoveredPrinter(id: UUID(), name: "Supvan", rssi: -35)
        let supported = DiscoveredPrinter(id: UUID(), name: "T0138abc", rssi: -50)
        let nearby = [unsupported, generic, supported]
        XCTAssertEqual(BLETransport.select(from: nearby, id: nil, family: .e11), supported)
        XCTAssertEqual(BLETransport.select(from: [unsupported, generic], id: nil, family: .e11), generic)
        XCTAssertEqual(BLETransport.select(from: nearby, id: unsupported.id, family: .e11), unsupported)
        XCTAssertNil(BLETransport.select(from: nearby, id: UUID(), family: .e11))
        XCTAssertThrowsError(try BLETransport.checkFamily(.e11, advertisedName: unsupported.name, peripheralName: supported.name))
        XCTAssertThrowsError(try BLETransport.checkFamily(.e11, advertisedName: nil, peripheralName: "E16"))
        XCTAssertNoThrow(try BLETransport.checkFamily(.e11, advertisedName: supported.name, peripheralName: "G15"))
        XCTAssertNoThrow(try BLETransport.checkFamily(.e11, advertisedName: generic.name, peripheralName: nil))
    }

    func testAdvertisementPreservesRawDataAndDistinguishesMissingRSSI() {
        let fields = BluetoothDetails.advertisement([
            CBAdvertisementDataLocalNameKey: "T0138",
            CBAdvertisementDataServiceDataKey: [CBUUID(string: "FEE7"): Data([0x01, 0xff])],
            CBAdvertisementDataIsConnectable: NSNumber(value: false)
        ], rssi: 127)
        XCTAssertEqual(fields.first { $0.name == "Service data FEE7" }?.value, "01 ff")
        XCTAssertEqual(fields.first { $0.name == "Signal at scan" }?.value, "Unavailable")
        XCTAssertEqual(fields.first { $0.name == "Accepts connections" }?.value, "No")
        XCTAssertFalse(fields.contains { $0.name == "Transmit power" })
    }
}
#endif
