import Foundation

extension AppModel {
    private static let importCursorKey = "bandImportCursor"
    private static var importInFlight = false

    /// Turns downloaded band history into one sleep session per night (noon to noon), so she
    /// doesn't have to start or stop anything. Nights are analysed off the main thread.
    func importBandNights() {
        guard !Self.importInFlight else { return }
        let history = sensor.bandHistory
        guard let newest = history.state.newestSampleTime else { return }
        // A night counts as finished once the band has recorded 30 minutes past its end.
        let settled = Date(timeIntervalSince1970: newest).addingTimeInterval(-30 * 60)
        let calendar = Calendar.current
        let cursor = UserDefaults.standard.object(forKey: Self.importCursorKey) as? Date
        guard let firstDay = cursor ?? history.storedDays.first.flatMap(Self.dayStart),
              var noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: firstDay) else { return }
        if let cursor { noon = max(noon, cursor) } else { noon = calendar.date(byAdding: .day, value: -1, to: noon) ?? noon }
        let existing = sessions.filter { $0.sleepSummary?.source == "band" }.map(\.start)
        let deviceName = settings.deviceName ?? "WHOOP"
        let startNoon = noon
        Self.importInFlight = true

        Task.detached(priority: .utility) {
            var nights: [(DateInterval, SleepSummary, [BandSample])] = []
            var window = startNoon
            var processedUntil: Date?
            while window < settled {
                guard let windowEnd = calendar.date(byAdding: .day, value: 1, to: window) else { break }
                let samples = history.samples(from: window, to: windowEnd)
                for night in BandNights.detect(samples, calendar: calendar) where night.end <= settled {
                    guard !existing.contains(where: { abs($0.timeIntervalSince(night.start)) < 3 * 3600 }) else { continue }
                    let lower = night.start.timeIntervalSince1970, upper = night.end.timeIntervalSince1970
                    let inNight = samples.filter { $0.t >= lower && $0.t < upper }
                    guard inNight.filter({ $0.hr != nil }).count >= 1800 else { continue } // ≥ 30 min of heart rate
                    nights.append((night, SleepAnalyzer.analyze(band: inNight, start: night.start, end: night.end), inNight))
                }
                if windowEnd <= settled { processedUntil = windowEnd }
                window = windowEnd
            }
            await MainActor.run { [nights, processedUntil] in
                Self.importInFlight = false
                for (night, summary, samples) in nights {
                    var meta = self.store.create(kind: .sleep, start: night.start, deviceName: deviceName, rrUnit: .milliseconds, isDemo: false)
                    meta.end = night.end
                    meta.sleepSummary = summary
                    // Same CSV as live nights, so export and sharing work the same way.
                    self.store.writeAll(samples.map(HRSample.init(band:)), id: meta.id)
                    self.store.save(meta)
                    self.autoSave(meta)
                }
                if let processedUntil { UserDefaults.standard.set(processedUntil, forKey: Self.importCursorKey) }
                if !nights.isEmpty {
                    self.reload()
                    self.message = nights.count == 1 ? "Added last night from the band" : "Added \(nights.count) nights from the band"
                }
            }
        }
    }

    private static var heartRateExportInFlight = false

    /// Sends newly downloaded all-day heart rate to Apple Health, one sample per minute.
    func exportBandHeartRate() {
        guard settings.exportAllDayHeartRate, !settings.demoMode, !Self.heartRateExportInFlight,
              let newest = sensor.bandHistory.state.newestSampleTime else { return }
        let history = sensor.bandHistory
        // Only complete minutes.
        let until = Date(timeIntervalSince1970: ((newest - 60) / 60).rounded(.down) * 60)
        let from = settings.heartRateExportedUntil.map { Date(timeIntervalSince1970: $0) }
            ?? history.storedDays.first.flatMap(Self.dayStart)
            ?? until.addingTimeInterval(-86400)
        guard until > from else { return }
        let runs = sessions.filter { $0.kind == .run }.compactMap { meta in meta.end.map { DateInterval(start: meta.start, end: $0) } }
        let health = self.health
        Self.heartRateExportInFlight = true

        Task.detached(priority: .utility) {
            var points: [TimePoint] = []
            var cursor = from
            while cursor < until {
                let next = min(cursor.addingTimeInterval(86400), until)
                points += HeartRateMinutes.aggregate(history.samples(from: cursor, to: next), excluding: runs)
                cursor = next
            }
            do {
                try await health.saveHeartRateMinutes(points)
                await MainActor.run {
                    Self.heartRateExportInFlight = false
                    self.settings.heartRateExportedUntil = until.timeIntervalSince1970
                }
            } catch {
                await MainActor.run {
                    Self.heartRateExportInFlight = false
                    self.message = "Apple Health (heart rate): \(error.localizedDescription)"
                }
            }
        }
    }

    private static func dayStart(_ day: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: day)
    }
}

extension HRSample {
    init(band s: BandSample) {
        self.init(t: s.date, bpm: s.hr ?? 0, contact: s.hr == nil ? .notDetected : .detected, rrRaw: s.rrMs)
    }
}
