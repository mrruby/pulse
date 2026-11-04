import Foundation

extension AppModel {
    private static let importCursorKey = "bandImportCursor"
    /// Night keys (`BandNights.Night.key`) that got a session once, so a night she deleted stays deleted.
    private static let importedNightsKey = "bandImportedNights"
    private static var importInFlight = false
    private static var importRequested = false

    /// Turns downloaded band history into one sleep session per night (noon to noon), so she
    /// doesn't have to start or stop anything. A night is added as soon as the band shows she got up
    /// (`BandNights.isFinished`); if she goes back to sleep, the same session grows. Nights are
    /// analysed and their files written off the main thread.
    func importBandNights() {
        guard !Self.importInFlight else {
            // A round finished while the previous import ran: go again with the new data afterwards.
            Self.importRequested = true
            return
        }
        let history = sensor.bandHistory
        guard let newest = history.state.newestSampleTime else { return }
        let calendar = Calendar.current
        Self.rewindCursorOnceAfterUpdate(calendar: calendar)
        let cursor = UserDefaults.standard.object(forKey: Self.importCursorKey) as? Date
        guard let firstDay = cursor ?? history.storedDays.first.flatMap(Self.dayStart),
              var noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: firstDay) else { return }
        if let cursor { noon = max(noon, cursor) } else { noon = calendar.date(byAdding: .day, value: -1, to: noon) ?? noon }
        let stored = sessions.compactMap { meta -> BandNights.Stored? in
            guard meta.sleepSummary?.source == "band", let end = meta.end else { return nil }
            return BandNights.Stored(id: meta.id, start: meta.start, end: end)
        }
        let importedKeys = Set((UserDefaults.standard.array(forKey: Self.importedNightsKey) as? [Double] ?? []).map(Date.init(timeIntervalSince1970:)))
        let deviceName = settings.deviceName ?? "WHOOP"
        let store = self.store
        let sensor = self.sensor
        let startNoon = noon
        Self.importInFlight = true

        Task.detached(priority: .utility) {
            var created: [SessionMeta] = []
            var updated: [(id: String, window: DateInterval, summary: SleepSummary)] = []
            var notes: [String] = []
            var stored = stored, keys = importedKeys
            var window = startNoon
            var processedUntil: Date?
            let newestDate = Date(timeIntervalSince1970: newest)
            while window < newestDate {
                guard let windowEnd = calendar.date(byAdding: .day, value: 1, to: window) else { break }
                // Half a day either side, so a night that crosses noon isn't cut.
                let samples = history.samples(from: window.addingTimeInterval(-12 * 3600), to: windowEnd.addingTimeInterval(12 * 3600))
                let key = calendar.startOfDay(for: window)
                for night in BandNights.nights(samples, calendar: calendar) where night.key == key {
                    guard BandNights.isFinished(night, samples: samples, newest: newest) else { continue }
                    // Remember nights saved by older versions too, so deleting one is final.
                    if BandNights.storedNight(for: night, in: stored, calendar: calendar) != nil { keys.insert(night.key) }
                    guard let action = BandNights.action(for: night, stored: stored, importedKeys: keys, calendar: calendar) else { continue }
                    let w = action.window
                    let inNight = samples.filter { $0.t >= w.start.timeIntervalSince1970 && $0.t < w.end.timeIntervalSince1970 }
                    guard inNight.filter({ $0.hr != nil }).count >= 1800 else { continue } // ≥ 30 min of heart rate
                    let summary = SleepAnalyzer.analyze(band: inNight, start: w.start, end: w.end)
                    let rows = inNight.map(HRSample.init(band:))
                    switch action {
                    case .create:
                        var meta = store.create(kind: .sleep, start: w.start, deviceName: deviceName, rrUnit: .milliseconds, isDemo: false)
                        meta.end = w.end
                        meta.sleepSummary = summary
                        // Same CSV as live nights, so export and sharing work the same way.
                        store.writeAll(rows, id: meta.id)
                        store.save(meta)
                        created.append(meta)
                        stored.append(BandNights.Stored(id: meta.id, start: w.start, end: w.end))
                        keys.insert(night.key)
                        notes.append("Band night added: \(w.start) – \(w.end), \(Int(summary.asleepMinutes)) min asleep")
                    case .update(let id, _):
                        store.writeAll(rows, id: id) // atomic; meta.json is updated on the main actor
                        updated.append((id, w, summary))
                        if let i = stored.firstIndex(where: { $0.id == id }) { stored[i] = BandNights.Stored(id: id, start: w.start, end: w.end) }
                        notes.append("Band night \(id) extended to \(w.start) – \(w.end), \(Int(summary.asleepMinutes)) min asleep")
                    }
                }
                // Nothing keyed to this window can change once the band is half a day past it.
                if newestDate >= windowEnd.addingTimeInterval(12 * 3600) { processedUntil = windowEnd }
                window = windowEnd
            }

            await MainActor.run { [created, updated, notes, keys, processedUntil] in
                Self.importInFlight = false
                notes.forEach(sensor.note)
                for meta in created { self.autoSave(meta) }
                var grown: [SessionMeta] = []
                for change in updated {
                    guard var meta = store.load(change.id) else { continue }
                    meta.start = change.window.start
                    meta.end = change.window.end
                    meta.sleepSummary = change.summary
                    store.save(meta)
                    grown.append(meta)
                    // HealthService.saveSleep replaces what it saved for this night before.
                    self.autoSave(meta)
                }
                if let processedUntil { UserDefaults.standard.set(processedUntil, forKey: Self.importCursorKey) }
                UserDefaults.standard.set(Array(keys.map(\.timeIntervalSince1970).sorted().suffix(120)), forKey: Self.importedNightsKey)
                if !created.isEmpty || !grown.isEmpty {
                    self.reload()
                    self.message = Self.importMessage(created: created, updated: grown)
                }
                if Self.importRequested {
                    Self.importRequested = false
                    self.importBandNights()
                }
            }
        }
    }

    /// Older versions closed a night's window 30 minutes after she woke, so a return to sleep was
    /// never looked at again. Step back one window once, so the latest night can grow.
    private static func rewindCursorOnceAfterUpdate(calendar: Calendar) {
        let flag = "bandImportCursorRewoundV2"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: flag) else { return }
        defaults.set(true, forKey: flag)
        guard let cursor = defaults.object(forKey: importCursorKey) as? Date,
              let earlier = calendar.date(byAdding: .day, value: -1, to: cursor) else { return }
        defaults.set(earlier, forKey: importCursorKey)
    }

    /// The banner after an import.
    static func importMessage(created: [SessionMeta], updated: [SessionMeta], now: Date = Date()) -> String? {
        if created.count == 1, let summary = created[0].sleepSummary {
            let recent = created[0].end.map { now.timeIntervalSince($0) < 18 * 3600 } ?? false
            return "Barbara dopisała \(recent ? "ostatnią noc" : "noc z opaski"). Spałaś \(Format.hoursMinutes(summary.asleepMinutes))."
        }
        if created.count > 1 {
            let verb = Format.pluralForm(created.count) == .few ? "doszły" : "doszło"
            return "Z opaski \(verb) \(Format.plural(created.count, one: "noc", few: "noce", many: "nocy"))."
        }
        if let summary = updated.last?.sleepSummary {
            return "Zasnęłaś jeszcze raz, więc noc się wydłużyła: \(Format.hoursMinutes(summary.asleepMinutes)) snu."
        }
        return nil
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
                    self.message = "Aplikacja Zdrowie nie zapisała tętna: \(error.localizedDescription)"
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
