import CoreLocation
import Foundation
import HealthKit

/// Writes runs and nights to Apple Health so they sit next to her other data.
final class HealthService {
    private let store = HKHealthStore()

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var shareTypes: Set<HKSampleType> {
        [
            HKObjectType.workoutType(),
            HKSeriesType.workoutRoute(),
            HKQuantityType(.heartRate),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.heartRateVariabilitySDNN),
            HKQuantityType(.restingHeartRate),
            HKCategoryType(.sleepAnalysis),
        ]
    }

    func requestAuthorization() async throws {
        guard isAvailable else { throw HealthError.unavailable }
        try await store.requestAuthorization(toShare: shareTypes, read: [])
    }

    private static let bpm = HKUnit.count().unitDivided(by: .minute())

    func saveRun(_ meta: SessionMeta, summary: RunSummary) async throws {
        guard let end = meta.end else { return }
        try await requestAuthorization()

        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .running
        configuration.locationType = .outdoor
        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: .local())
        try await builder.beginCollection(at: meta.start)

        var samples: [HKSample] = summary.hrSeries.compactMap { point in
            let sampleEnd = min(point.t.addingTimeInterval(5), end)
            guard point.t >= meta.start, sampleEnd > point.t else { return nil }
            return HKQuantitySample(type: HKQuantityType(.heartRate), quantity: HKQuantity(unit: Self.bpm, doubleValue: point.v), start: point.t, end: sampleEnd)
        }
        samples += distanceSamples(summary.track, end: end)
        if !samples.isEmpty { try await builder.addSamples(samples) }

        let events = meta.pauses.flatMap { pause in
            [
                HKWorkoutEvent(type: .pause, dateInterval: DateInterval(start: pause.start, duration: 0), metadata: nil),
                HKWorkoutEvent(type: .resume, dateInterval: DateInterval(start: pause.end, duration: 0), metadata: nil),
            ]
        }
        if !events.isEmpty { try await builder.addWorkoutEvents(events) }

        try await builder.endCollection(at: end)
        guard let workout = try await builder.finishWorkout() else { throw HealthError.workoutNotSaved }

        if summary.track.count >= 2 {
            let routeBuilder = HKWorkoutRouteBuilder(healthStore: store, device: .local())
            let locations = summary.track.map { fix in
                CLLocation(
                    coordinate: CLLocationCoordinate2D(latitude: fix.lat, longitude: fix.lon),
                    altitude: fix.alt,
                    horizontalAccuracy: fix.hAcc,
                    verticalAccuracy: fix.vAcc,
                    course: -1,
                    speed: fix.speed,
                    timestamp: fix.t
                )
            }
            try await routeBuilder.insertRouteData(locations)
            _ = try await routeBuilder.finishRoute(with: workout, metadata: nil)
        }
    }

    /// Distance in one-minute buckets so Health can chart pace.
    private func distanceSamples(_ track: [LocationSample], end: Date) -> [HKSample] {
        guard track.count >= 2, let first = track.first else { return [] }
        var buckets: [Int: (start: Date, end: Date, meters: Double)] = [:]
        for (a, b) in zip(track, track.dropFirst()) {
            let key = Int(b.t.timeIntervalSince(first.t) / 60)
            let d = Geo.distance(a, b)
            if var bucket = buckets[key] {
                bucket.end = b.t
                bucket.meters += d
                buckets[key] = bucket
            } else {
                buckets[key] = (a.t, b.t, d)
            }
        }
        return buckets.values.compactMap { bucket in
            let bucketEnd = min(bucket.end, end)
            guard bucket.meters > 0, bucketEnd > bucket.start else { return nil }
            return HKQuantitySample(type: HKQuantityType(.distanceWalkingRunning), quantity: HKQuantity(unit: .meter(), doubleValue: bucket.meters), start: bucket.start, end: bucketEnd)
        }
    }

    /// One-minute heart-rate samples. The sync identifier makes Apple Health replace rather
    /// than duplicate a minute that is sent twice.
    func saveHeartRateMinutes(_ points: [TimePoint]) async throws {
        guard !points.isEmpty else { return }
        try await requestAuthorization()
        let type = HKQuantityType(.heartRate)
        let samples: [HKObject] = points.map { point in
            HKQuantitySample(
                type: type,
                quantity: HKQuantity(unit: Self.bpm, doubleValue: point.v.rounded()),
                start: point.t,
                end: point.t.addingTimeInterval(60),
                metadata: [
                    HKMetadataKeySyncIdentifier: "pulse-hr-\(Int(point.t.timeIntervalSince1970))",
                    HKMetadataKeySyncVersion: 1,
                ]
            )
        }
        for start in stride(from: 0, to: samples.count, by: 2000) {
            try await store.save(Array(samples[start..<min(start + 2000, samples.count)]))
        }
    }

    func saveSleep(_ meta: SessionMeta, summary: SleepSummary, includeHeartRate: Bool = true) async throws {
        try await requestAuthorization()
        // A night can grow after it was first saved (she went back to sleep), so replace rather
        // than add: drop what Pulse saved earlier inside this night, then save the new version.
        try await deleteOwnSleepSamples(from: summary.inBedStart, to: summary.inBedEnd)
        var objects: [HKObject] = []
        let sleepType = HKCategoryType(.sleepAnalysis)

        objects.append(HKCategorySample(type: sleepType, value: HKCategoryValueSleepAnalysis.inBed.rawValue, start: summary.inBedStart, end: summary.inBedEnd))
        if let onset = summary.sleepOnset, let wake = summary.finalWake {
            for segment in summary.segments where segment.start >= onset && segment.end <= wake && segment.end > segment.start {
                switch segment.state {
                case .asleep:
                    objects.append(HKCategorySample(type: sleepType, value: HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue, start: segment.start, end: segment.end))
                case .awake:
                    objects.append(HKCategorySample(type: sleepType, value: HKCategoryValueSleepAnalysis.awake.rawValue, start: segment.start, end: segment.end))
                case .unknown:
                    break
                }
            }
            let middle = onset.addingTimeInterval(wake.timeIntervalSince(onset) / 2)
            if let sdnn = summary.sdnn {
                objects.append(HKQuantitySample(type: HKQuantityType(.heartRateVariabilitySDNN), quantity: HKQuantity(unit: .secondUnit(with: .milli), doubleValue: sdnn), start: middle, end: middle))
            }
            if let resting = summary.lowestHR {
                objects.append(HKQuantitySample(type: HKQuantityType(.restingHeartRate), quantity: HKQuantity(unit: Self.bpm, doubleValue: resting.rounded()), start: onset, end: wake))
            }
        }
        for point in summary.hrPerMinute where includeHeartRate {
            objects.append(HKQuantitySample(type: HKQuantityType(.heartRate), quantity: HKQuantity(unit: Self.bpm, doubleValue: point.v), start: point.t, end: point.t.addingTimeInterval(60)))
        }
        try await store.save(objects)
    }

    /// Sleep stages, HRV and resting heart rate that this app saved entirely inside the interval.
    /// Heart-rate minutes are left alone: band nights get them from the all-day export.
    private func deleteOwnSleepSamples(from start: Date, to end: Date) async throws {
        guard end > start else { return }
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: start, end: end, options: [.strictStartDate, .strictEndDate]),
            HKQuery.predicateForObjects(from: HKSource.default()),
        ])
        let types: [HKObjectType] = [
            HKCategoryType(.sleepAnalysis),
            HKQuantityType(.heartRateVariabilitySDNN),
            HKQuantityType(.restingHeartRate),
        ]
        for type in types {
            _ = try await store.deleteObjects(of: type, predicate: predicate)
        }
    }

    enum HealthError: LocalizedError {
        case unavailable
        case workoutNotSaved

        var errorDescription: String? {
            switch self {
            case .unavailable: return "Aplikacja Zdrowie nie działa na tym urządzeniu."
            case .workoutNotSaved: return "Aplikacja Zdrowie nie zwróciła zapisanego treningu."
            }
        }
    }
}
