import CoreBluetooth
import Foundation

/// Talks WHOOP 5.0/MG's own protocol over service FD4B0001, following NOOP's verified iOS order
/// (docs/WHOOP5_PROTOCOL.md §3, §10):
/// 1. write CLIENT_HELLO with response → iOS pairs ("bonds") with the band
/// 2. only then subscribe to the band's notify characteristics
/// 3. GET_HELLO (firmware, battery, clock) → fix the clock if it's off → read the broadcast flag
/// 4. TOGGLE_REALTIME_HR(on) → the band starts sending live heart rate
/// 5. history rounds: records are stored durably, then ACKed so the band can free them
///
/// Only `Whoop5Command` frames can be written, and that enum is the allowlist.
final class Whoop5Session {
    /// The raw value is the status shown to her.
    enum Phase: String {
        case idle = "Brak połączenia"
        case bonding = "Parowanie…"
        case subscribing = "Przygotowuję połączenie…"
        case handshaking = "Łączę się z opaską…"
        case ready = "Połączona"
        case needsPairing = "Opaska odmówiła parowania"
    }

    struct HistoryStatus: Equatable {
        var running = false
        var recordsThisRound = 0
        var backlogPages: UInt32?
        /// Why the last round stopped, in words for her (nil if it finished).
        var lastError: String?
    }

    var onLog: ((String) -> Void)?
    var onPhase: ((Phase) -> Void)?
    var onRealtime: ((Int, [UInt16], Date) -> Void)?
    var onHello: ((Whoop5Hello) -> Void)?
    var onClockOffset: ((TimeInterval) -> Void)?
    var onBroadcastFlag: ((String) -> Void)?
    var onHistory: ((HistoryStatus) -> Void)?
    var onHistoryStored: ((Int) -> Void)?
    var onBonded: (() -> Void)?

    private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { onPhase?(phase) } }
    }

    private let store: BandHistoryStore
    private weak var peripheral: CBPeripheral?
    private var commandCharacteristic: CBCharacteristic?
    private var notifyCharacteristics: [CBCharacteristic] = []
    private var awaitingSubscription: Set<CBUUID> = []
    private var reassemblers: [CBUUID: Whoop5Reassembler] = [:]

    private enum Completion {
        /// Done when the ATT write is acknowledged.
        case write
        /// Done when a matching COMMAND_RESPONSE with a final result arrives.
        case response
    }

    private struct Pending {
        var command: Whoop5Command
        var sequence: UInt8
        var completion: Completion
        var timeout: TimeInterval
        var done: ((Whoop5Packet.Response?) -> Void)?
    }

    private var queue: [Pending] = []
    private var inFlight: Pending?
    private var inFlightTimer: DispatchWorkItem?
    private var nextSequence: UInt8 = 2

    private var history = HistoryStatus()
    private var historyWatchdog: DispatchWorkItem?
    private var historyTimer: Timer?
    private var keepAliveTimer: Timer?
    private var lastAckedToken: [UInt8]?
    private var lastHeartRateAt = Date.distantPast
    private(set) var bondRefusals = 0

    static let historyInterval: TimeInterval = 15 * 60
    /// Opening the app starts a round unless one ended this recently.
    static let foregroundSyncGap: TimeInterval = 60
    /// A round that brought at least this many records is followed by another one a few seconds later,
    /// because a big backlog comes in several rounds. Fewer only means the band recorded a few seconds
    /// during the round: rounds 3 s apart kept finding 3–4 new records, so continuing on any record
    /// ran a round every 3 s for almost two hours (3 Nov, 18:51–20:36).
    static let continueAfterRecords = 60

    /// When the last history round ended, with or without an error.
    private(set) var lastRoundEndedAt: Date?

    init(store: BandHistoryStore) {
        self.store = store
    }

    // MARK: - Lifecycle

    /// Called once the FD4B characteristics are discovered on a fresh connection.
    func attach(peripheral: CBPeripheral, command: CBCharacteristic, notify: [CBCharacteristic]) {
        reset()
        self.peripheral = peripheral
        commandCharacteristic = command
        notifyCharacteristics = notify
        bond()
    }

    /// Retry after the user put the band into pairing mode.
    func retryPairing() {
        guard peripheral?.state == .connected, commandCharacteristic != nil else { return }
        bondRefusals = 0
        bond()
    }

    func reset() {
        queue.removeAll()
        inFlight = nil
        inFlightTimer?.cancel()
        historyWatchdog?.cancel()
        historyTimer?.invalidate()
        keepAliveTimer?.invalidate()
        reassemblers.removeAll()
        awaitingSubscription.removeAll()
        lastAckedToken = nil
        if history.running {
            store.discardPending()
            history.running = false
            onHistory?(history)
        }
        phase = .idle
    }

    /// The hub tells us when any live heart rate arrived (0x2A37 or type 40), for the keep-alive.
    func noteHeartRate() { lastHeartRateAt = Date() }

    func syncHistoryNow() {
        guard phase == .ready else {
            onLog?("History sync needs a paired, connected band")
            return
        }
        startHistoryRound()
    }

    /// For when the app comes to the foreground: starts a round if the band is ready, none is
    /// running and the last one ended more than `foregroundSyncGap` ago. Returns whether it did.
    @discardableResult
    func syncHistoryIfStale(now: Date = Date()) -> Bool {
        guard Self.shouldSyncOnForeground(phase: phase, running: history.running, lastRoundEnd: lastRoundEndedAt, now: now) else { return false }
        startHistoryRound()
        return true
    }

    static func shouldSyncOnForeground(phase: Phase, running: Bool, lastRoundEnd: Date?, now: Date) -> Bool {
        guard phase == .ready, !running else { return false }
        guard let last = lastRoundEnd else { return true }
        return now.timeIntervalSince(last) > foregroundSyncGap
    }

    // MARK: - Bonding

    private func bond() {
        guard let peripheral, let command = commandCharacteristic else { return }
        phase = .bonding
        onLog?("Pairing: writing CLIENT_HELLO (iOS may ask to pair)")
        peripheral.writeValue(Data(Whoop5Command.clientHello), for: command, type: .withResponse)
    }

    func didWrite(_ characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == commandCharacteristic?.uuid else { return }
        if phase == .bonding {
            if let error {
                bondRefusals += 1
                phase = .needsPairing
                onLog?("Pairing refused (\(error.localizedDescription)). Put the band in pairing mode: take it off and tap it until it flashes blue, then tap Pair band.")
                return
            }
            onLog?("Paired with the band")
            phase = .subscribing
            onBonded?()
            subscribe()
            return
        }
        guard var pending = inFlight else { return }
        if let error {
            onLog?("\(pending.command.name) write failed: \(error.localizedDescription)")
            finishInFlight(nil)
        } else if pending.completion == .write {
            pending.done?(nil)
            pending.done = nil
            inFlight = pending
            finishInFlight(nil)
        }
    }

    private func subscribe() {
        guard let peripheral else { return }
        awaitingSubscription = Set(notifyCharacteristics.map(\.uuid))
        for c in notifyCharacteristics {
            peripheral.setNotifyValue(true, for: c)
        }
        // Don't hang if the optional diagnostics channel never confirms.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.phase == .subscribing else { return }
            self.onLog?("Continuing without confirmation for \(self.awaitingSubscription.count) channel(s)")
            self.startHandshake()
        }
    }

    func didUpdateNotificationState(_ characteristic: CBCharacteristic, error: Error?) {
        guard awaitingSubscription.contains(characteristic.uuid) else { return }
        awaitingSubscription.remove(characteristic.uuid)
        if let error { onLog?("Channel \(characteristic.uuid.uuidString.prefix(8)) failed: \(error.localizedDescription)") }
        if awaitingSubscription.isEmpty, phase == .subscribing { startHandshake() }
    }

    // MARK: - Handshake

    private func startHandshake() {
        guard phase == .subscribing else { return }
        phase = .handshaking
        send(.getHello, timeout: 6) { [weak self] response in
            guard let self else { return }
            if let body = response?.body, let hello = Whoop5Hello(body: body) {
                self.onHello?(hello)
                self.onLog?(String(format: "Band firmware %@, battery %.1f%%, broadcast byte %d, wrist %@", hello.firmware, hello.batteryPercent, hello.broadcastByte, hello.wristOn ? "on" : "off"))
                self.checkClock(hello.clock)
            } else {
                self.onLog?("No hello reply; continuing")
                self.checkClock(nil)
            }
        }
    }

    private func checkClock(_ bandClock: Date?) {
        let offset = bandClock.map { $0.timeIntervalSinceNow }
        if let offset { onClockOffset?(offset) }
        if let offset, abs(offset) <= 2 {
            finishHandshake()
            return
        }
        // An un-clocked WHOOP 5 discards sensor data, so set it before anything else.
        onLog?(offset.map { String(format: "Band clock is %.0f s off; setting it", $0) } ?? "Band clock unknown; setting it")
        send(.setClock(Date()), timeout: 4) { [weak self] _ in
            self?.send(.getClock, timeout: 4) { response in
                guard let self else { return }
                if let body = response?.body, body.count >= 4 {
                    let offset = Double(body.u32(0)) - Date().timeIntervalSince1970
                    self.onClockOffset?(offset)
                    self.onLog?(String(format: "Band clock now %.0f s off", offset))
                }
                self.finishHandshake()
            }
        }
    }

    private func finishHandshake() {
        send(.getBroadcastFlag, timeout: 4) { [weak self] response in
            if let body = response?.body, body.count >= 34, response?.result == 1 {
                let value = String(decoding: body[33...].prefix { $0 != 0 }, as: UTF8.self)
                self?.onBroadcastFlag?(value)
                self?.onLog?("Broadcast flag: \(value.isEmpty ? "(empty)" : value)")
            }
        }
        startRealtime()
        phase = .ready
        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.keepAlive() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.startHistoryRound() }
        historyTimer = Timer.scheduledTimer(withTimeInterval: Self.historyInterval, repeats: true) { [weak self] _ in
            self?.startHistoryRound()
        }
    }

    private func startRealtime() {
        send(.toggleRealtimeHR(true), timeout: 3) { [weak self] response in
            self?.onLog?("Live heart rate requested (result \(response.map { String($0.result) } ?? "none"))")
        }
    }

    private func keepAlive() {
        guard phase == .ready else { return }
        if Date().timeIntervalSince(lastHeartRateAt) > 60 {
            onLog?("No heart rate for 60 s; asking the band again")
            startRealtime()
        }
    }

    // MARK: - History

    private func startHistoryRound() {
        guard phase == .ready, !history.running else { return }
        history = HistoryStatus(running: true, recordsThisRound: 0, backlogPages: history.backlogPages, lastError: nil)
        onHistory?(history)
        send(.getDataRange, timeout: 4) { [weak self] response in
            guard let self else { return }
            if let body = response?.body, let range = Whoop5DataRange(body: body) {
                self.history.backlogPages = range.backlogPages
                self.onHistory?(self.history)
                self.onLog?("Band holds \(range.backlogPages) page(s) of history to download")
            }
            self.send(.sendHistory, completion: .write, timeout: 5) { _ in }
            self.armHistoryWatchdog()
        }
    }

    private func armHistoryWatchdog() {
        historyWatchdog?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.history.running else { return }
            self.onLog?("History stalled; aborting this round (nothing is deleted)")
            self.store.discardPending()
            self.send(.abortHistory, completion: .write, timeout: 3) { _ in }
            self.endHistoryRound(error: "opaska przestała wysyłać dane", scheduleSoon: false)
        }
        historyWatchdog = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: item)
    }

    private func handleHistoryEnd(token: [UInt8]) {
        guard history.running else { return }
        // The band repeats an END until it is ACKed; ACK each token once.
        if token == lastAckedToken { return }
        // Store first, ACK second: an ACK lets the band free the data.
        guard store.commit() else {
            onLog?("Could not save history; not confirming it to the band")
            send(.abortHistory, completion: .write, timeout: 3) { _ in }
            endHistoryRound(error: "nie udało się zapisać danych w telefonie", scheduleSoon: false)
            return
        }
        onHistoryStored?(store.state.totalRecords)
        lastAckedToken = token
        send(.historyAck(token: token), completion: .write, timeout: 5) { _ in }
    }

    private func endHistoryRound(error: String?, scheduleSoon: Bool) {
        historyWatchdog?.cancel()
        lastRoundEndedAt = Date()
        history.running = false
        history.lastError = error
        onHistory?(history)
        if error == nil { store.markSynced() }
        if scheduleSoon {
            // Big backlogs come in several rounds; keep going while there's data.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.startHistoryRound() }
        }
    }

    // MARK: - Incoming data

    func didReceive(_ data: Data, from characteristic: CBCharacteristic) {
        var reassembler = reassemblers[characteristic.uuid] ?? Whoop5Reassembler()
        let frames = reassembler.feed([UInt8](data))
        reassemblers[characteristic.uuid] = reassembler
        for frame in frames { handle(Whoop5Packet.decode(frame)) }
    }

    private func handle(_ packet: Whoop5Packet) {
        switch packet {
        case .response(let r):
            guard let pending = inFlight, pending.completion == .response,
                  r.command == pending.command.id, r.originSequence == pending.sequence else { return }
            if r.result == 2 {
                armInFlightTimeout(pending.timeout) // still pending; keep waiting
                return
            }
            finishInFlight(r)

        case .realtime(_, let hr, let rr):
            guard hr > 0 else { return }
            onRealtime?(hr, rr, Date())

        case .history(let layout, let frame):
            guard history.running else { return }
            armHistoryWatchdog()
            if layout == BandSample.layout, let sample = BandSample(frame: frame) {
                store.add(sample)
                history.recordsThisRound += 1
                if history.recordsThisRound % 500 == 0 { onHistory?(history) }
            }

        case .metadata(let meta):
            guard history.running else { return }
            armHistoryWatchdog()
            switch meta {
            case .historyStart: break
            case .historyEnd(let token, _): handleHistoryEnd(token: token)
            case .historyComplete:
                let got = history.recordsThisRound
                onLog?("History round done: \(got) new record(s)")
                endHistoryRound(error: nil, scheduleSoon: got >= Self.continueAfterRecords)
            case .other: break
            }

        case .event(let id):
            if history.running { armHistoryWatchdog() }
            switch id {
            case 33: onLog?("Band: live heart rate on")
            case 34: onLog?("Band: live heart rate off")
            case 9: onLog?("Band: on wrist")
            case 10: onLog?("Band: off wrist")
            case 7: onLog?("Band: charging")
            case 8: onLog?("Band: not charging")
            case 13: onLog?("⚠️ Band: clock lost")
            case 18: onLog?("Band: pairing mode")
            case 26, 27: onLog?("⚠️ Band reported a full data trim (event \(id))")
            default: break
            }

        case .console(let text):
            if history.running { armHistoryWatchdog() }
            // Watch for the 45-day certificate / lock (docs/WHOOP5_PROTOCOL.md §7).
            let lower = text.lowercased()
            if lower.contains("lock") || lower.contains("certificate") || lower.contains("rtc") {
                onLog?("Band log: \(text)")
            }

        case .other:
            break
        }
    }

    // MARK: - Command queue (one in flight at a time)

    private func send(_ command: Whoop5Command, completion: Completion = .response, timeout: TimeInterval, done: ((Whoop5Packet.Response?) -> Void)? = nil) {
        queue.append(Pending(command: command, sequence: 0, completion: completion, timeout: timeout, done: done))
        pump()
    }

    private func pump() {
        guard inFlight == nil, !queue.isEmpty, let peripheral, let characteristic = commandCharacteristic,
              peripheral.state == .connected else { return }
        var next = queue.removeFirst()
        next.sequence = nextSequence
        nextSequence = nextSequence == 255 ? 2 : nextSequence + 1
        guard let frame = next.command.frame(sequence: next.sequence) else {
            next.done?(nil)
            pump()
            return
        }
        inFlight = next
        armInFlightTimeout(next.timeout)
        peripheral.writeValue(Data(frame), for: characteristic, type: .withResponse)
    }

    private func armInFlightTimeout(_ seconds: TimeInterval) {
        inFlightTimer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, let pending = self.inFlight else { return }
            if pending.completion == .response { self.onLog?("\(pending.command.name): no reply") }
            self.finishInFlight(nil)
        }
        inFlightTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func finishInFlight(_ response: Whoop5Packet.Response?) {
        inFlightTimer?.cancel()
        let done = inFlight?.done
        inFlight = nil
        done?(response)
        pump()
    }
}
