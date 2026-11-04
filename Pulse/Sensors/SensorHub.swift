import CoreBluetooth
import Foundation
import Observation
import UIKit

enum SensorConnection: Equatable {
    case unavailable(String)
    case noDevice
    case disconnected(String)
    case connecting(String)
    case connected(String)
    case demo

    var label: String {
        switch self {
        case .unavailable(let reason): return reason
        case .noDevice: return "Nie wybrano opaski"
        case .disconnected(let name): return "\(name) · rozłączona"
        case .connecting(let name): return "\(name) · łączenie…"
        case .connected(let name): return name
        case .demo: return "Czujnik demo"
        }
    }

    var isLinked: Bool {
        switch self {
        case .connected, .demo: return true
        default: return false
        }
    }
}

struct LogLine: Identifiable {
    let id = UUID()
    let t: Date
    let text: String
}

/// One place that owns the heart-rate source (real band or demo) and fans samples out
/// to whoever is recording. Swapping the band for another sensor only touches this file.
@Observable
final class SensorHub {
    private(set) var connection: SensorConnection = .noDevice
    private(set) var latest: HRSample?
    private(set) var battery: Int?
    private(set) var devices: [DiscoveredDevice] = []
    private(set) var gatt: [String] = []
    private(set) var deviceInfo: [String: String] = [:]
    private(set) var lastPacketHex = ""
    private(set) var packetCount = 0
    private(set) var rrPacketCount = 0
    private(set) var calibrator = RRUnitCalibrator()
    private(set) var log: [LogLine] = []
    private(set) var isScanning = false

    // WHOOP 5.0/MG link
    private(set) var whoopPhase: Whoop5Session.Phase?
    private(set) var bandFirmware: String?
    private(set) var bandClockOffset: TimeInterval?
    private(set) var broadcastFlag: String?
    private(set) var history = Whoop5Session.HistoryStatus()
    private(set) var bandStoredRecords = 0
    private(set) var bandLastSync: Date?
    /// Where the latest live heart rate came from.
    private(set) var liveSource: String?

    @ObservationIgnored let bandHistory = BandHistoryStore()
    /// Called after a history round finished without errors. Opening the app starts a round right
    /// away (`appDidBecomeActive`), so last night is imported within seconds of her looking.
    @ObservationIgnored var onBandHistorySynced: (() -> Void)?
    @ObservationIgnored private var foregroundObserver: NSObjectProtocol?
    @ObservationIgnored private var lastStandardHRAt = Date.distantPast
    @ObservationIgnored private var realtimeCount = 0

    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored private let ble: BLEHeartRateController
    @ObservationIgnored private let demo = DemoHeartRateSource()
    @ObservationIgnored private var sampleListeners: [UUID: (HRSample) -> Void] = [:]
    @ObservationIgnored private var eventListeners: [UUID: (String) -> Void] = [:]
    @ObservationIgnored private var bluetoothState: CBManagerState = .unknown

    var demoScenario: DemoScenario {
        get { demo.scenario }
        set { demo.scenario = newValue }
    }

    init(settings: AppSettings) {
        self.settings = settings
        // Created at launch so iOS can hand back the restored connection overnight.
        ble = BLEHeartRateController(targetID: settings.demoMode ? nil : settings.deviceID, history: bandHistory)
        bandStoredRecords = bandHistory.state.totalRecords
        bandLastSync = bandHistory.state.lastSync
        wire()
        wireWhoop()
        if settings.demoMode {
            startDemo()
        } else if settings.deviceID != nil {
            connection = .disconnected(settings.deviceName ?? "Opaska")
        }
        foregroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.appDidBecomeActive()
        }
    }

    deinit {
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
    }

    /// She opened the app: fetch what the band recorded since the last round, so a night she just
    /// woke from shows up now instead of after the next 15-minute round.
    func appDidBecomeActive() {
        guard !settings.demoMode else { return }
        if ble.whoop.syncHistoryIfStale() { append("App opened: downloading band history") }
    }

    /// Adds a line to the Band-tab log and diagnostics.log (English, for debugging).
    func note(_ text: String) {
        append(text)
    }

    // MARK: - Listeners

    @discardableResult
    func addListener(onSample: @escaping (HRSample) -> Void, onEvent: @escaping (String) -> Void = { _ in }) -> UUID {
        let id = UUID()
        sampleListeners[id] = onSample
        eventListeners[id] = onEvent
        return id
    }

    func removeListener(_ id: UUID?) {
        guard let id else { return }
        sampleListeners[id] = nil
        eventListeners[id] = nil
    }

    // MARK: - Commands

    func startScan() {
        guard !settings.demoMode else { return }
        devices.removeAll()
        ble.startScan()
        isScanning = ble.isScanning
        if !isScanning { append("Bluetooth is not ready (\(Self.describe(bluetoothState)))") }
    }

    func stopScan() {
        ble.stopScan()
        isScanning = false
    }

    func choose(_ device: DiscoveredDevice) {
        settings.deviceID = device.id
        settings.deviceName = device.name
        resetDiagnostics()
        ble.connect(id: device.id)
        isScanning = false
    }

    func reconnect() {
        guard !settings.demoMode else { return }
        ble.reconnect()
    }

    func forgetDevice() {
        ble.forget()
        settings.deviceID = nil
        settings.deviceName = nil
        connection = .noDevice
        latest = nil
        battery = nil
        resetDiagnostics()
    }

    func setDemoMode(_ on: Bool) {
        guard on != settings.demoMode else { return }
        settings.demoMode = on
        latest = nil
        resetDiagnostics()
        if on {
            ble.disconnect()
            startDemo()
        } else {
            demo.stop()
            connection = settings.deviceID == nil ? .noDevice : .disconnected(settings.deviceName ?? "Opaska")
            if let id = settings.deviceID { ble.connect(id: id) }
            updateAvailability()
        }
    }

    /// After the user put the band into pairing mode (tap until it flashes blue).
    func pairBand() {
        guard !settings.demoMode else { return }
        if case .connected = connection {
            ble.whoop.retryPairing()
        } else {
            reconnect()
        }
    }

    func syncBandHistory() {
        ble.whoop.syncHistoryNow()
    }

    func restartRRDetection() {
        calibrator = RRUnitCalibrator()
        settings.detectedRRUnit = nil
        append("RR unit detection restarted; keep still for 5 minutes")
    }

    // MARK: - Wiring

    private func startDemo() {
        connection = .demo
        demo.onPacket = { [weak self] data, t in self?.handle(data, at: t) }
        demo.start()
        append("Demo sensor started")
    }

    private func wire() {
        ble.onStateChange = { [weak self] state in
            guard let self else { return }
            self.bluetoothState = state
            self.append("Bluetooth: \(Self.describe(state))")
            self.updateAvailability()
        }
        ble.onDiscover = { [weak self] device in
            guard let self else { return }
            if let i = self.devices.firstIndex(where: { $0.id == device.id }) {
                self.devices[i] = device
            } else {
                self.devices.append(device)
            }
            self.devices.sort { lhs, rhs in
                if lhs.isLikelyWhoop != rhs.isLikelyWhoop { return lhs.isLikelyWhoop }
                if lhs.advertisesHeartRate != rhs.advertisesHeartRate { return lhs.advertisesHeartRate }
                return lhs.rssi > rhs.rssi
            }
        }
        ble.onEvent = { [weak self] event in
            guard let self, !self.settings.demoMode else { return }
            switch event {
            case .connecting(let name):
                self.connection = .connecting(name)
                self.append("Connecting to \(name)")
            case .connected(let name):
                self.connection = .connected(name)
                self.append("Connected to \(name)")
                self.notify("connected")
            case .disconnected(let name, let error):
                self.connection = .disconnected(name)
                self.append("Disconnected from \(name)\(error.map { ": \($0.localizedDescription)" } ?? "")")
                self.notify("disconnected")
            case .failed(let name, let error):
                self.connection = .disconnected(name)
                self.append("Connection to \(name) failed\(error.map { ": \($0.localizedDescription)" } ?? "")")
            }
        }
        ble.onMeasurement = { [weak self] data, t in
            guard let self, !self.settings.demoMode else { return }
            self.handle(data, at: t)
        }
        ble.onBattery = { [weak self] level in self?.battery = level }
        ble.onInfo = { [weak self] key, value in self?.deviceInfo[key] = value }
        ble.onGATT = { [weak self] lines in self?.gatt = lines }
        ble.onLog = { [weak self] text in self?.append(text) }
    }

    private func wireWhoop() {
        let whoop = ble.whoop
        whoop.onLog = { [weak self] text in self?.append(text) }
        whoop.onPhase = { [weak self] phase in self?.whoopPhase = phase == .idle ? nil : phase }
        whoop.onHello = { [weak self] hello in
            self?.bandFirmware = hello.firmware
            self?.battery = Int(hello.batteryPercent.rounded())
        }
        whoop.onClockOffset = { [weak self] offset in self?.bandClockOffset = offset }
        whoop.onBroadcastFlag = { [weak self] value in self?.broadcastFlag = value }
        whoop.onHistory = { [weak self] status in
            guard let self else { return }
            let finished = self.history.running && !status.running && status.lastError == nil
            self.history = status
            self.bandLastSync = self.bandHistory.state.lastSync
            if finished { self.onBandHistorySynced?() }
        }
        whoop.onHistoryStored = { [weak self] total in self?.bandStoredRecords = total }
        whoop.onBonded = { [weak self] in self?.ble.readBattery() }
        whoop.onRealtime = { [weak self] bpm, rr, t in
            guard let self, !self.settings.demoMode else { return }
            // Prefer the standard 0x2A37 stream; use the WHOOP stream only when that is silent.
            guard t.timeIntervalSince(self.lastStandardHRAt) > 3 else { return }
            self.realtimeCount += 1
            if self.realtimeCount <= 3 { self.append("WHOOP live HR \(self.realtimeCount): \(bpm) bpm, RR \(rr)") }
            self.liveSource = "strumień WHOOP"
            self.deliver(HRSample(t: t, bpm: bpm, contact: .detected, rrRaw: rr))
        }
    }

    private func updateAvailability() {
        guard !settings.demoMode else { return }
        switch bluetoothState {
        case .poweredOn:
            if case .unavailable = connection {
                connection = settings.deviceID == nil ? .noDevice : .disconnected(settings.deviceName ?? "Opaska")
            }
        case .unknown, .resetting:
            break
        default:
            connection = .unavailable(Self.userDescription(bluetoothState))
        }
    }

    private func handle(_ data: Data, at t: Date) {
        lastPacketHex = data.map { String(format: "%02X", $0) }.joined(separator: " ")
        guard let m = HeartRateParser.parse(data) else {
            append("Could not parse packet \(lastPacketHex)")
            return
        }
        packetCount += 1
        if !m.rrRaw.isEmpty { rrPacketCount += 1 }
        calibrator.add(timestamp: t, rrRaw: m.rrRaw, contact: m.contact)
        if settings.rrUnitSetting == .auto, settings.detectedRRUnit == nil, let unit = calibrator.detectedUnit {
            settings.detectedRRUnit = unit
            append(String(format: "RR unit detected: %@ (ratio %.4f)", unit.label, calibrator.ratio ?? 0))
        }
        if packetCount <= 3 {
            append("Packet \(packetCount): \(lastPacketHex) → \(m.bpm) bpm, contact \(m.contact.rawValue), RR \(m.rrRaw)")
        }
        if !settings.demoMode {
            lastStandardHRAt = t
            liveSource = "standardowy pomiar tętna"
        }
        deliver(HRSample(t: t, bpm: m.bpm, contact: m.contact, rrRaw: m.rrRaw))
    }

    private func deliver(_ sample: HRSample) {
        latest = sample
        ble.whoop.noteHeartRate()
        if case .connected = connection {} else if !settings.demoMode, let name = settings.deviceName {
            connection = .connected(name)
        }
        for listener in sampleListeners.values { listener(sample) }
    }

    private func notify(_ event: String) {
        for listener in eventListeners.values { listener(event) }
    }

    private func resetDiagnostics() {
        packetCount = 0
        rrPacketCount = 0
        lastPacketHex = ""
        gatt = []
        deviceInfo = [:]
        calibrator = RRUnitCalibrator()
    }

    private func append(_ text: String) {
        let line = LogLine(t: Date(), text: text)
        log.append(line)
        if log.count > 300 { log.removeFirst(log.count - 300) }
        diagnostics.write(line)
    }

    @ObservationIgnored private let diagnostics = DiagnosticsFile()

    /// For the log (English).
    static func describe(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "on"
        case .poweredOff: return "Bluetooth is off"
        case .unauthorized: return "Bluetooth permission denied"
        case .unsupported: return "Bluetooth unsupported here"
        case .resetting: return "resetting"
        default: return "unknown"
        }
    }

    /// Shown in the connection badge when Bluetooth can't be used.
    static func userDescription(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "Bluetooth włączony"
        case .poweredOff: return "Bluetooth jest wyłączony"
        case .unauthorized: return "Brak zgody na Bluetooth"
        case .unsupported: return "Ten telefon nie obsługuje Bluetooth"
        case .resetting: return "Bluetooth się restartuje"
        default: return "Bluetooth nie jest jeszcze gotowy"
        }
    }
}


/// Mirrors the Band-tab log to Documents/diagnostics.log so it can be pulled from the phone
/// (Files app, or `devicectl device copy from`) when something doesn't work.
final class DiagnosticsFile {
    private let url: URL
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init() {
        url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("diagnostics.log")
        // Keep the file small: start over when it passes 1 MB.
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 1_000_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
    }

    func write(_ line: LogLine) {
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data("\(formatter.string(from: line.t)) \(line.text)\n".utf8))
    }
}
