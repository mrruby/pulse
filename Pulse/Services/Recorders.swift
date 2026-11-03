import Foundation
import Observation

/// Records a run: phone GPS plus band heart rate, written to disk as it happens.
@Observable
final class RunRecorder {
    enum State {
        case idle
        case running
        case paused
    }

    private(set) var state: State = .idle
    private(set) var meta: SessionMeta?
    private(set) var meters: Double = 0
    private(set) var lastFix: LocationSample?
    private(set) var averageHR: Double?
    private(set) var zoneSeconds = [Double](repeating: 0, count: HRZones.lowerBounds.count)

    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private let sensor: SensorHub
    @ObservationIgnored private let location: LocationService
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var accumulator = DistanceAccumulator()
    @ObservationIgnored private var hrWriter: CSVAppender?
    @ObservationIgnored private var locationWriter: CSVAppender?
    @ObservationIgnored private var eventWriter: CSVAppender?
    @ObservationIgnored private var listener: UUID?
    @ObservationIgnored private var lastSample: HRSample?
    @ObservationIgnored private var hrSum = 0.0
    @ObservationIgnored private var hrCount = 0

    init(store: SessionStore, sensor: SensorHub, location: LocationService, settings: AppSettings) {
        self.store = store
        self.sensor = sensor
        self.location = location
        self.settings = settings
        location.onLocation = { [weak self] fix in self?.handle(fix) }
    }

    var isActive: Bool { state != .idle }

    func currentPace(now: Date) -> Double? {
        state == .running ? accumulator.recentPace(now: now) : nil
    }

    func movingSeconds(now: Date) -> Double {
        guard let meta else { return 0 }
        let paused = meta.pauses.reduce(0.0) { $0 + $1.duration } + (meta.pausedAt.map { now.timeIntervalSince($0) } ?? 0)
        return max(0, now.timeIntervalSince(meta.start) - paused)
    }

    func startPreview() { location.startPreview() }
    func stopPreview() { if state == .idle { location.stopPreview() } }

    func start() {
        guard state == .idle else { return }
        let session = store.create(kind: .run, start: Date(), deviceName: sensor.connection.label, rrUnit: settings.rrUnit, isDemo: settings.demoMode)
        store.activeSessionID = session.id
        attach(session)
        eventWriter?.append(SessionStore.eventLine("start"))
    }

    /// Picks up a run that was in progress when iOS terminated the app.
    func resume(_ session: SessionMeta) {
        accumulator = DistanceAccumulator()
        for fix in store.readLocations(session.id) { accumulator.add(fix) }
        meters = accumulator.total
        let hr = store.readHR(session.id).filter(\.contact.isUsable)
        hrSum = hr.reduce(0) { $0 + Double($1.bpm) }
        hrCount = hr.count
        averageHR = hrCount > 0 ? hrSum / Double(hrCount) : nil
        attach(session)
        eventWriter?.append(SessionStore.eventLine("resumed after relaunch"))
    }

    private func attach(_ session: SessionMeta) {
        meta = session
        state = session.pausedAt == nil ? .running : .paused
        hrWriter = store.hrWriter(session.id)
        locationWriter = store.locationWriter(session.id)
        eventWriter = store.eventWriter(session.id)
        listener = sensor.addListener(
            onSample: { [weak self] sample in self?.handle(sample) },
            onEvent: { [weak self] event in self?.handleEvent(event) }
        )
        location.startRecording()
    }

    func pause() {
        guard state == .running, var session = meta else { return }
        session.pausedAt = Date()
        meta = session
        store.save(session)
        state = .paused
        accumulator.breakTrack()
        eventWriter?.append(SessionStore.eventLine("pause"))
    }

    func resumeFromPause() {
        guard state == .paused, var session = meta, let pausedAt = session.pausedAt else { return }
        session.pauses.append(DateInterval(start: pausedAt, end: Date()))
        session.pausedAt = nil
        meta = session
        store.save(session)
        state = .running
        eventWriter?.append(SessionStore.eventLine("resume"))
    }

    /// Ends the run, analyses it and returns the saved session.
    func finish(restingHR: Int) -> SessionMeta? {
        guard var session = meta else { return nil }
        let end = Date()
        if let pausedAt = session.pausedAt {
            session.pauses.append(DateInterval(start: pausedAt, end: end))
            session.pausedAt = nil
        }
        session.end = end
        eventWriter?.append(SessionStore.eventLine("finish"))
        closeWriters()

        session.runSummary = RunAnalyzer.analyze(
            hr: store.readHR(session.id),
            locations: store.readLocations(session.id),
            pauses: session.pauses,
            start: session.start,
            end: end,
            maxHR: settings.maxHR,
            restingHR: restingHR,
            sex: settings.sex
        )
        store.save(session)
        store.activeSessionID = nil
        reset()
        location.startPreview()
        return session
    }

    func discard() {
        guard let session = meta else { return }
        closeWriters()
        store.delete(session.id)
        reset()
        location.startPreview()
    }

    private func closeWriters() {
        sensor.removeListener(listener)
        listener = nil
        hrWriter?.close()
        locationWriter?.close()
        eventWriter?.close()
        hrWriter = nil
        locationWriter = nil
        eventWriter = nil
        location.stopRecording()
    }

    private func reset() {
        meta = nil
        state = .idle
        meters = 0
        averageHR = nil
        hrSum = 0
        hrCount = 0
        lastSample = nil
        zoneSeconds = [Double](repeating: 0, count: HRZones.lowerBounds.count)
        accumulator = DistanceAccumulator()
    }

    private func handle(_ fix: LocationSample) {
        lastFix = fix
        guard state != .idle else { return }
        locationWriter?.append(SessionStore.line(fix))
        guard state == .running else { return }
        accumulator.add(fix)
        meters = accumulator.total
    }

    private func handle(_ sample: HRSample) {
        hrWriter?.append(SessionStore.line(sample))
        defer { lastSample = sample }
        guard state == .running, sample.contact.isUsable else { return }
        hrSum += Double(sample.bpm)
        hrCount += 1
        averageHR = hrSum / Double(hrCount)
        if let previous = lastSample {
            let dt = sample.t.timeIntervalSince(previous.t)
            if dt > 0, dt <= 5 {
                zoneSeconds[HRZones(maxHR: settings.maxHR).zone(for: previous.bpm)] += dt
            }
        }
    }

    private func handleEvent(_ event: String) {
        eventWriter?.append(SessionStore.eventLine(event))
        if event == "disconnected", var session = meta {
            session.disconnects += 1
            meta = session
            store.save(session)
        }
    }
}

/// Records a night of heart rate and RR intervals from the band.
@Observable
final class SleepRecorder {
    private(set) var meta: SessionMeta?
    private(set) var sampleCount = 0
    private(set) var beatCount = 0
    private(set) var lastSample: HRSample?

    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private let sensor: SensorHub
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var hrWriter: CSVAppender?
    @ObservationIgnored private var eventWriter: CSVAppender?
    @ObservationIgnored private var listener: UUID?

    init(store: SessionStore, sensor: SensorHub, settings: AppSettings) {
        self.store = store
        self.sensor = sensor
        self.settings = settings
    }

    var isRecording: Bool { meta != nil }

    func start() {
        guard meta == nil else { return }
        let session = store.create(kind: .sleep, start: Date(), deviceName: sensor.connection.label, rrUnit: settings.rrUnit, isDemo: settings.demoMode)
        store.activeSessionID = session.id
        attach(session)
        eventWriter?.append(SessionStore.eventLine("start"))
    }

    func resume(_ session: SessionMeta) {
        let existing = store.readHR(session.id)
        sampleCount = existing.count
        beatCount = existing.reduce(0) { $0 + $1.rrRaw.count }
        lastSample = existing.last
        attach(session)
        eventWriter?.append(SessionStore.eventLine("resumed after relaunch"))
    }

    private func attach(_ session: SessionMeta) {
        meta = session
        hrWriter = store.hrWriter(session.id)
        eventWriter = store.eventWriter(session.id)
        listener = sensor.addListener(
            onSample: { [weak self] sample in self?.handle(sample) },
            onEvent: { [weak self] event in self?.handleEvent(event) }
        )
    }

    /// Fraction of seconds since start that delivered a sample.
    func coverage(now: Date) -> Double {
        guard let meta else { return 0 }
        let elapsed = now.timeIntervalSince(meta.start)
        return elapsed > 5 ? min(1, Double(sampleCount) / elapsed) : 1
    }

    func stop() -> SessionMeta? {
        guard var session = meta else { return nil }
        let end = Date()
        session.end = end
        eventWriter?.append(SessionStore.eventLine("stop"))
        close()
        session.rrUnit = settings.rrUnit
        session.sleepSummary = SleepAnalyzer.analyze(samples: store.readHR(session.id), unit: session.rrUnit, start: session.start, end: end)
        store.save(session)
        store.activeSessionID = nil
        reset()
        return session
    }

    func discard() {
        guard let session = meta else { return }
        close()
        store.delete(session.id)
        reset()
    }

    private func close() {
        sensor.removeListener(listener)
        listener = nil
        hrWriter?.close()
        eventWriter?.close()
        hrWriter = nil
        eventWriter = nil
    }

    private func reset() {
        meta = nil
        sampleCount = 0
        beatCount = 0
        lastSample = nil
    }

    private func handle(_ sample: HRSample) {
        hrWriter?.append(SessionStore.line(sample))
        sampleCount += 1
        beatCount += sample.rrRaw.count
        lastSample = sample
    }

    private func handleEvent(_ event: String) {
        eventWriter?.append(SessionStore.eventLine(event))
        hrWriter?.flush()
        if event == "disconnected", var session = meta {
            session.disconnects += 1
            meta = session
            store.save(session)
        }
    }
}
