import Foundation
import Observation

/// User profile and preferences, persisted in UserDefaults.
@Observable
final class AppSettings {
    @ObservationIgnored private let defaults: UserDefaults

    var birthYear: Int { didSet { defaults.set(birthYear, forKey: "birthYear") } }
    var sex: BiologicalSex { didSet { defaults.set(sex.rawValue, forKey: "sex") } }
    /// 0 means "estimate from age".
    var maxHROverride: Int { didSet { defaults.set(maxHROverride, forKey: "maxHROverride") } }
    /// 0 means "use recent nights" (falls back to 60).
    var restingHROverride: Int { didSet { defaults.set(restingHROverride, forKey: "restingHROverride") } }
    var rrUnitSetting: RRUnitSetting { didSet { defaults.set(rrUnitSetting.rawValue, forKey: "rrUnitSetting") } }
    var detectedRRUnit: RRUnit? { didSet { defaults.set(detectedRRUnit?.rawValue, forKey: "detectedRRUnit") } }
    var demoMode: Bool { didSet { defaults.set(demoMode, forKey: "demoMode") } }
    var autoSaveToHealth: Bool { didSet { defaults.set(autoSaveToHealth, forKey: "autoSaveToHealth") } }
    /// Send the band's all-day heart rate (one sample per minute) to Apple Health.
    var exportAllDayHeartRate: Bool { didSet { defaults.set(exportAllDayHeartRate, forKey: "exportAllDayHeartRate") } }
    /// Unix time up to which all-day heart rate has been sent.
    var heartRateExportedUntil: Double? { didSet { defaults.set(heartRateExportedUntil, forKey: "heartRateExportedUntil") } }
    var deviceID: UUID? { didSet { defaults.set(deviceID?.uuidString, forKey: "deviceID") } }
    var deviceName: String? { didSet { defaults.set(deviceName, forKey: "deviceName") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        birthYear = defaults.object(forKey: "birthYear") as? Int ?? 1992
        sex = BiologicalSex(rawValue: defaults.string(forKey: "sex") ?? "") ?? .female
        maxHROverride = defaults.integer(forKey: "maxHROverride")
        restingHROverride = defaults.integer(forKey: "restingHROverride")
        rrUnitSetting = RRUnitSetting(rawValue: defaults.string(forKey: "rrUnitSetting") ?? "") ?? .auto
        detectedRRUnit = RRUnit(rawValue: defaults.string(forKey: "detectedRRUnit") ?? "")
        #if targetEnvironment(simulator)
        demoMode = defaults.object(forKey: "demoMode") as? Bool ?? true
        #else
        demoMode = defaults.object(forKey: "demoMode") as? Bool ?? false
        #endif
        autoSaveToHealth = defaults.object(forKey: "autoSaveToHealth") as? Bool ?? true
        exportAllDayHeartRate = defaults.object(forKey: "exportAllDayHeartRate") as? Bool ?? true
        heartRateExportedUntil = defaults.object(forKey: "heartRateExportedUntil") as? Double
        deviceID = defaults.string(forKey: "deviceID").flatMap(UUID.init(uuidString:))
        deviceName = defaults.string(forKey: "deviceName")
    }

    var age: Int {
        let year = Calendar.current.component(.year, from: Date())
        return max(10, year - birthYear)
    }

    var maxHR: Int { maxHROverride > 0 ? maxHROverride : Physiology.estimatedMaxHR(age: age) }

    var rrUnit: RRUnit {
        switch rrUnitSetting {
        case .auto: return detectedRRUnit ?? .milliseconds
        case .milliseconds: return .milliseconds
        case .bluetooth1024: return .bluetooth1024
        }
    }
}
