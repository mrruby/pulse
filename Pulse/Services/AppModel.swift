import Foundation
import Observation

@Observable
final class AppModel {
    let settings: AppSettings
    let sensor: SensorHub
    let run: RunRecorder
    let sleep: SleepRecorder
    @ObservationIgnored let store: SessionStore
    @ObservationIgnored let health = HealthService()
    @ObservationIgnored let location: LocationService
    let strava = StravaService()

    private(set) var sessions: [SessionMeta] = []
    var message: String?

    init() {
        let settings = AppSettings()
        let store = SessionStore()
        let sensor = SensorHub(settings: settings)
        let location = LocationService()
        self.settings = settings
        self.store = store
        self.sensor = sensor
        self.location = location
        run = RunRecorder(store: store, sensor: sensor, location: location, settings: settings)
        sleep = SleepRecorder(store: store, sensor: sensor, settings: settings)
        resumeActiveSession()
        reload()
        sensor.onBandHistorySynced = { [weak self] in
            self?.importBandNights()
            self?.exportBandHeartRate()
        }
        importBandNights()
        exportBandHeartRate()
    }

    func reload() {
        sessions = store.loadAll().filter { $0.end != nil }
    }

    /// If iOS killed the app mid-session, carry on recording into the same files.
    private func resumeActiveSession() {
        guard let id = store.activeSessionID, let meta = store.load(id), meta.end == nil else {
            store.activeSessionID = nil
            return
        }
        switch meta.kind {
        case .run: run.resume(meta)
        case .sleep: sleep.resume(meta)
        }
    }

    // MARK: - Derived values

    /// Nights with a summary. A night the band recorded wins over a live recording of the same night.
    var sleepSessions: [SessionMeta] {
        let all = sessions.filter { $0.kind == .sleep && $0.sleepSummary != nil }
        let band = all.filter { $0.sleepSummary?.source == "band" }
        return all.filter { meta in
            guard meta.sleepSummary?.source != "band", let end = meta.end else { return true }
            return !band.contains { other in
                guard let otherEnd = other.end else { return false }
                let overlap = min(end, otherEnd).timeIntervalSince(max(meta.start, other.start))
                return overlap > 0.5 * end.timeIntervalSince(meta.start)
            }
        }
    }

    /// Override, else the median lowest HR of the last 7 nights, else 60.
    var restingHR: Int {
        if settings.restingHROverride > 0 { return settings.restingHROverride }
        let recent = sleepSessions.filter { $0.isDemo == settings.demoMode }.prefix(7).compactMap { $0.sleepSummary?.lowestHR }
        return Stats.median(Array(recent)).map { Int($0.rounded()) } ?? 60
    }

    func readiness(for meta: SessionMeta) -> Readiness {
        let earlier = sleepSessions
            .filter { $0.isDemo == meta.isDemo && $0.start < meta.start }
            .sorted { $0.start < $1.start }
            .map(Self.night)
        return Readiness.compute(Self.night(meta), history: earlier)
    }

    /// Raised when two or more of HRV, resting HR, skin temperature and breathing rate are off.
    var illnessFlag: IllnessFlag? {
        IllnessFlag.evaluate(sleepSessions.filter { !$0.isDemo }.sorted { $0.start < $1.start }.map(Self.night))
    }

    static func night(_ meta: SessionMeta) -> Readiness.Night {
        let s = meta.sleepSummary
        return Readiness.Night(date: meta.start, rmssd: s?.rmssd, restingHR: s?.lowestHR, respiratoryRate: s?.respiratoryRate, skinTempC: s?.skinTempC)
    }

    // MARK: - Actions

    func finishRun() -> SessionMeta? {
        guard let meta = run.finish(restingHR: restingHR) else { return nil }
        reload()
        autoSave(meta)
        autoUploadToStrava(meta)
        return meta
    }

    func stopSleep() -> SessionMeta? {
        guard let meta = sleep.stop() else { return nil }
        reload()
        autoSave(meta)
        return meta
    }

    func autoSave(_ meta: SessionMeta) {
        guard settings.autoSaveToHealth, !meta.isDemo else { return }
        Task { await saveToHealth(meta) }
    }

    @MainActor
    func saveToHealth(_ meta: SessionMeta) async {
        do {
            if let summary = meta.runSummary {
                try await health.saveRun(meta, summary: summary)
            } else if let summary = meta.sleepSummary {
                // Band nights get their heart rate from the all-day export instead.
                let coveredByAllDay = summary.source == "band" && settings.exportAllDayHeartRate
                try await health.saveSleep(meta, summary: summary, includeHeartRate: !coveredByAllDay)
            }
            // Reload so a Strava upload that finished meanwhile isn't overwritten.
            var updated = store.load(meta.id) ?? meta
            updated.savedToHealth = true
            store.save(updated)
            reload()
            message = "Zapisano w aplikacji Zdrowie"
        } catch {
            message = "Zdrowie: \(error.localizedDescription)"
        }
    }

    /// Re-runs the analysis, e.g. after the RR unit was detected or changed.
    func reanalyze(_ meta: SessionMeta) {
        guard let end = meta.end else { return }
        var updated = meta
        let hr = store.readHR(meta.id)
        switch meta.kind {
        case .sleep where meta.sleepSummary?.source == "band":
            updated.sleepSummary = SleepAnalyzer.analyze(band: sensor.bandHistory.samples(from: meta.start, to: end), start: meta.start, end: end)
        case .sleep:
            updated.rrUnit = settings.rrUnit
            updated.sleepSummary = SleepAnalyzer.analyze(samples: hr, unit: updated.rrUnit, start: meta.start, end: end)
        case .run:
            updated.runSummary = RunAnalyzer.analyze(hr: hr, locations: store.readLocations(meta.id), pauses: meta.pauses, start: meta.start, end: end, maxHR: settings.maxHR, restingHR: restingHR, sex: settings.sex)
        }
        store.save(updated)
        reload()
    }

    func delete(_ meta: SessionMeta) {
        store.delete(meta.id)
        reload()
    }

    func gpxURL(for meta: SessionMeta) -> URL? {
        guard let summary = meta.runSummary else { return nil }
        let url = store.folder(meta.id).appendingPathComponent("run-\(meta.id).gpx")
        let gpx = GPXExporter.gpx(name: "Bieg \(meta.start.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: "pl_PL"))))", track: summary.track, hr: store.readHR(meta.id))
        try? gpx.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func csvURL(for meta: SessionMeta) -> URL { store.hrURL(meta.id) }

    /// Five synthetic nights so the sleep and readiness screens can be tried without the band.
    func createDemoHistory() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        for night in 1...5 {
            guard let day = calendar.date(byAdding: .day, value: -night, to: today),
                  let start = calendar.date(bySettingHour: 23, minute: 5 * night, second: 0, of: day) else { continue }
            let samples = DemoData.night(start: start, seed: UInt64(night), hrvScale: night == 1 ? 0.8 : 1 + 0.05 * Double(night % 3), hrOffset: night == 1 ? 3 : 0)
            guard let last = samples.last else { continue }
            var meta = store.create(kind: .sleep, start: start, deviceName: "Czujnik demo", rrUnit: .milliseconds, isDemo: true)
            store.writeAll(samples, id: meta.id)
            let end = last.t.addingTimeInterval(1)
            meta.end = end
            meta.sleepSummary = SleepAnalyzer.analyze(samples: samples, unit: .milliseconds, start: start, end: end)
            store.save(meta)
        }
        reload()
        message = "Dodano 5 nocy demo"
    }

    func deleteDemoData() {
        for meta in store.loadAll() where meta.isDemo && meta.end != nil {
            store.delete(meta.id)
        }
        reload()
    }
}
