import CoreBluetooth
import Foundation

enum GATT {
    static let heartRateService = CBUUID(string: "180D")
    static let heartRateMeasurement = CBUUID(string: "2A37")
    static let batteryService = CBUUID(string: "180F")
    static let batteryLevel = CBUUID(string: "2A19")
    static let manufacturerName = CBUUID(string: "2A29")
    static let modelNumber = CBUUID(string: "2A24")
    static let firmwareRevision = CBUUID(string: "2A26")
    static let hardwareRevision = CBUUID(string: "2A27")

    /// Safety allowlists for the standard services. Writes go only to the WHOOP command
    /// characteristic, and only frames built by `Whoop5Command` (itself an allowlist that has
    /// no erase, trim, reboot, forget-bonds, firmware, certificate or lock commands).
    static let notifyAllowlist: Set<CBUUID> = [heartRateMeasurement, batteryLevel]
    static let readAllowlist: Set<CBUUID> = [batteryLevel, manufacturerName, modelNumber, firmwareRevision, hardwareRevision]

    /// English name, for the log.
    static func name(_ uuid: CBUUID) -> String {
        switch uuid {
        case heartRateService: return "Heart Rate"
        case heartRateMeasurement: return "HR Measurement"
        case batteryService: return "Battery"
        case batteryLevel: return "Battery Level"
        case CBUUID(string: "180A"): return "Device Information"
        case manufacturerName: return "Manufacturer"
        case modelNumber: return "Model"
        case firmwareRevision: return "Firmware"
        case hardwareRevision: return "Hardware"
        default: return uuid.uuidString
        }
    }

    /// Polish name, for the service list and device details on screen.
    static func label(_ uuid: CBUUID) -> String {
        switch uuid {
        case heartRateService: return "Tętno"
        case heartRateMeasurement: return "Pomiar tętna"
        case batteryService: return "Bateria"
        case batteryLevel: return "Poziom baterii"
        case CBUUID(string: "180A"): return "Informacje o urządzeniu"
        case manufacturerName: return "Producent"
        case modelNumber: return "Model"
        case firmwareRevision: return "Oprogramowanie"
        case hardwareRevision: return "Wersja sprzętu"
        default: return uuid.uuidString
        }
    }
}

struct DiscoveredDevice: Identifiable, Equatable {
    var id: UUID
    var name: String
    var rssi: Int
    var advertisesHeartRate: Bool
    var alreadyConnected: Bool
    var lastSeen: Date

    var isLikelyWhoop: Bool { name.lowercased().contains("whoop") }
}

enum BLEEvent {
    case connecting(String)
    case connected(String)
    case disconnected(String, Error?)
    case failed(String, Error?)
}

/// Thin CoreBluetooth wrapper for a standard BLE heart-rate sensor.
///
/// - Scans without a service filter, because a WHOOP 5.0/MG may not advertise 0x180D.
/// - Keeps a pending connection to the chosen device. iOS never times these out, so the
///   band reconnects by itself when back in range, also while the app is in the background.
/// - Uses state restoration so iOS can relaunch the app for BLE events overnight.
final class BLEHeartRateController: NSObject {
    static let restoreIdentifier = "pl.urbas.pulse.central"

    var onStateChange: ((CBManagerState) -> Void)?
    var onDiscover: ((DiscoveredDevice) -> Void)?
    var onEvent: ((BLEEvent) -> Void)?
    var onMeasurement: ((Data, Date) -> Void)?
    var onBattery: ((Int) -> Void)?
    var onInfo: ((String, String) -> Void)?
    var onGATT: (([String]) -> Void)?
    var onLog: ((String) -> Void)?

    /// WHOOP 5.0/MG proprietary link (pairing, live HR, history). Idle for other sensors.
    let whoop: Whoop5Session

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var seen: [UUID: CBPeripheral] = [:]
    private var gattLines: [String] = []

    private(set) var targetID: UUID?
    private(set) var wantsConnection: Bool

    init(targetID: UUID?, history: BandHistoryStore) {
        self.targetID = targetID
        self.wantsConnection = targetID != nil
        self.whoop = Whoop5Session(store: history)
        super.init()
        central = CBCentralManager(
            delegate: self,
            queue: nil,
            options: [
                CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier,
                CBCentralManagerOptionShowPowerAlertKey: true,
            ]
        )
    }

    var state: CBManagerState { central.state }
    var isScanning: Bool { central.isScanning }

    func startScan() {
        guard central.state == .poweredOn else { return }
        // A band already connected to this phone (for example by another app) doesn't advertise.
        for p in central.retrieveConnectedPeripherals(withServices: [GATT.heartRateService]) {
            seen[p.identifier] = p
            onDiscover?(DiscoveredDevice(id: p.identifier, name: p.name ?? "Bez nazwy", rssi: 0, advertisesHeartRate: true, alreadyConnected: true, lastSeen: Date()))
        }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        onLog?("Scanning")
    }

    func stopScan() {
        if central.isScanning {
            central.stopScan()
            onLog?("Scan stopped")
        }
    }

    func connect(id: UUID) {
        stopScan()
        if let current = peripheral, current.identifier != id {
            central.cancelPeripheralConnection(current)
        }
        targetID = id
        wantsConnection = true
        guard let p = seen[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first else {
            onLog?("Device \(id) not known to iOS yet; scan first")
            return
        }
        attach(p)
        onEvent?(.connecting(p.name ?? "Opaska"))
        central.connect(p)
    }

    /// Stop holding the connection (the chosen device is kept).
    func disconnect() {
        wantsConnection = false
        if let p = peripheral { central.cancelPeripheralConnection(p) }
    }

    func forget() {
        disconnect()
        targetID = nil
        peripheral = nil
    }

    func reconnect() {
        wantsConnection = targetID != nil
        reconnectIfWanted()
    }

    private func attach(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
    }

    private func reconnectIfWanted() {
        guard wantsConnection, central.state == .poweredOn, let id = targetID else { return }
        guard let p = peripheral ?? central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        attach(p)
        switch p.state {
        case .connected:
            p.discoverServices(nil)
        case .connecting:
            break
        default:
            onEvent?(.connecting(p.name ?? "Opaska"))
            central.connect(p)
        }
    }
}

extension BLEHeartRateController: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        onStateChange?(central.state)
        if central.state == .poweredOn { reconnectIfWanted() }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        onLog?("iOS restored Bluetooth state (\(restored.count) device(s))")
        if let p = restored.first(where: { $0.identifier == targetID }) ?? restored.first {
            attach(p)
            targetID = p.identifier
            wantsConnection = true
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        guard let name, !name.isEmpty else { return }
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        if seen[peripheral.identifier] == nil, name.lowercased().contains("whoop") {
            let maker = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)?.map { String(format: "%02X", $0) }.joined() ?? "-"
            onLog?("Found \(name) RSSI \(RSSI) advertising [\(services.map(\.uuidString).joined(separator: ", "))] manufacturer \(maker)")
        }
        seen[peripheral.identifier] = peripheral
        onDiscover?(DiscoveredDevice(
            id: peripheral.identifier,
            name: name,
            rssi: RSSI.intValue,
            advertisesHeartRate: services.contains(GATT.heartRateService),
            alreadyConnected: false,
            lastSeen: Date()
        ))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        onEvent?(.connected(peripheral.name ?? "Opaska"))
        gattLines = []
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        onEvent?(.failed(peripheral.name ?? "Opaska", error))
        if wantsConnection, peripheral.identifier == targetID { central.connect(peripheral) }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        whoop.reset()
        onEvent?(.disconnected(peripheral.name ?? "Opaska", error))
        // Re-arm a pending connection; iOS completes it whenever the band is reachable again.
        if wantsConnection, peripheral.identifier == targetID { central.connect(peripheral) }
    }
}

extension BLEHeartRateController: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error { onLog?("Service discovery failed: \(error.localizedDescription)") }
        for service in peripheral.services ?? [] {
            peripheral.discoverCharacteristics(nil, for: service)
        }
        if peripheral.services?.contains(where: { $0.uuid == GATT.heartRateService }) != true {
            onLog?("No standard Heart Rate service found on this device")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let characteristics = service.characteristics ?? []
        func properties(_ c: CBCharacteristic) -> String {
            var props: [String] = []
            if c.properties.contains(.read) { props.append("read") }
            if c.properties.contains(.write) { props.append("write") }
            if c.properties.contains(.writeWithoutResponse) { props.append("writeNR") }
            if c.properties.contains(.notify) { props.append("notify") }
            if c.properties.contains(.indicate) { props.append("indicate") }
            return props.joined(separator: ",")
        }
        gattLines.append(GATT.label(service.uuid))
        gattLines.append(contentsOf: characteristics.map { "  \(GATT.label($0.uuid)) [\(properties($0))]" })
        onGATT?(gattLines)
        onLog?("Service \(GATT.name(service.uuid)): \(characteristics.map { "\(GATT.name($0.uuid)) [\(properties($0))]" }.joined(separator: "; "))")

        if service.uuid == CBUUID(string: Whoop5.serviceUUID) {
            let notifyIDs = Set(Whoop5.notifyUUIDs.map { CBUUID(string: $0) })
            if let command = characteristics.first(where: { $0.uuid == CBUUID(string: Whoop5.commandUUID) }) {
                whoop.attach(peripheral: peripheral, command: command, notify: characteristics.filter { notifyIDs.contains($0.uuid) })
            }
            return
        }

        // A WHOOP 5/MG refuses the battery read until paired; it's read after pairing instead.
        let isWhoop = peripheral.services?.contains { $0.uuid == CBUUID(string: Whoop5.serviceUUID) } == true
        for c in characteristics {
            if GATT.notifyAllowlist.contains(c.uuid), c.properties.contains(.notify) {
                peripheral.setNotifyValue(true, for: c)
            }
            if GATT.readAllowlist.contains(c.uuid), c.properties.contains(.read), !(isWhoop && c.uuid == GATT.batteryLevel) {
                peripheral.readValue(for: c)
            }
        }
    }

    /// Reads the standard battery level (WHOOP: only after pairing).
    func readBattery() {
        guard let peripheral, peripheral.state == .connected else { return }
        let battery = peripheral.services?.first { $0.uuid == GATT.batteryService }?.characteristics?.first { $0.uuid == GATT.batteryLevel }
        if let battery { peripheral.readValue(for: battery) }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        whoop.didWrite(characteristic, error: error)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        whoop.didUpdateNotificationState(characteristic, error: error)
        if let error {
            onLog?("Subscribe to \(GATT.name(characteristic.uuid)) failed: \(error.localizedDescription)")
        } else {
            onLog?("\(GATT.name(characteristic.uuid)) notifications \(characteristic.isNotifying ? "on" : "off")")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let value = characteristic.value else { return }
        switch characteristic.uuid {
        case GATT.heartRateMeasurement:
            onMeasurement?(value, Date())
        case GATT.batteryLevel:
            if let level = value.first { onBattery?(Int(level)) }
        case GATT.manufacturerName, GATT.modelNumber, GATT.firmwareRevision, GATT.hardwareRevision:
            onInfo?(GATT.label(characteristic.uuid), String(decoding: value, as: UTF8.self))
        default:
            if characteristic.service?.uuid == CBUUID(string: Whoop5.serviceUUID) {
                whoop.didReceive(value, from: characteristic)
            }
        }
    }
}
