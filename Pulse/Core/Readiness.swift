import Foundation

/// A WHOOP/Oura-style readiness estimate from nightly HRV and resting HR against a personal baseline,
/// plus respiration and skin temperature when band history provides them (docs/WHOOP5_DATA_AND_SLEEP.md §4.11).
///
/// Uses ln(RMSSD) and lowest HR versus the mean and spread of up to 30 earlier nights
/// (the approach popularised by Plews et al. and HRV4Training). It is not WHOOP's formula.
struct Readiness: Equatable {
    static let minimumNights = 3
    /// Respiration and skin temperature only count once this many earlier nights have them.
    static let minimumExtraNights = 7
    static let historyNights = 30

    /// One night's inputs. `date` is only needed for `IllnessFlag`.
    struct Night: Equatable {
        var date: Date? = nil
        var rmssd: Double?
        var restingHR: Double?
        var respiratoryRate: Double? = nil
        var skinTempC: Double? = nil
    }

    var score: Int?
    var baselineNights: Int
    var hrvVsBaseline: Double?
    var restingHRVsBaseline: Double?
    /// Breaths per minute above (+) or below the baseline mean.
    var respiratoryRateVsBaseline: Double? = nil
    /// Skin temperature minus the baseline median, °C.
    var skinTempDeviation: Double? = nil

    static func compute(rmssd: Double?, restingHR: Double?, history: [(rmssd: Double?, restingHR: Double?)]) -> Readiness {
        compute(Night(rmssd: rmssd, restingHR: restingHR), history: history.map { Night(rmssd: $0.rmssd, restingHR: $0.restingHR) })
    }

    /// `history` is earlier nights, oldest first.
    static func compute(_ tonight: Night, history: [Night]) -> Readiness {
        let recent = Array(history.suffix(historyNights))
        let lnHistory = recent.compactMap(\.rmssd).filter { $0 > 0 }.map { log($0) }
        let rhrHistory = recent.compactMap(\.restingHR)
        let nights = min(lnHistory.count, rhrHistory.count)

        guard nights >= minimumNights, let rmssd = tonight.rmssd, rmssd > 0, let restingHR = tonight.restingHR,
              let lnMean = Stats.mean(lnHistory), let rhrMean = Stats.mean(rhrHistory) else {
            return Readiness(score: nil, baselineNights: nights, hrvVsBaseline: nil, restingHRVsBaseline: nil)
        }
        // Floors keep a short, very steady baseline from turning small changes into extreme
        // scores: real night-to-night spread is roughly 0.1–0.2 in ln(RMSSD) and 2–3 bpm.
        let lnSD = max(Stats.standardDeviation(lnHistory) ?? 0, 0.10)
        let rhrSD = max(Stats.standardDeviation(rhrHistory) ?? 0, 2.0)
        var terms: [(weight: Double, z: Double)] = [
            (0.55, (log(rmssd) - lnMean) / lnSD),
            (0.25, (rhrMean - restingHR) / rhrSD),
        ]

        var respDelta: Double?
        let respHistory = recent.compactMap(\.respiratoryRate)
        if let resp = tonight.respiratoryRate, respHistory.count >= minimumExtraNights, let mean = Stats.mean(respHistory) {
            // A faster breathing rate is worse; 0.5 breaths/min floor from NOOP's baselines.
            terms.append((0.10, (mean - resp) / max(Stats.standardDeviation(respHistory) ?? 0, 0.5)))
            respDelta = resp - mean
        }
        var tempDelta: Double?
        let tempHistory = recent.compactMap(\.skinTempC)
        if let temp = tonight.skinTempC, tempHistory.count >= minimumExtraNights, let base = Stats.median(tempHistory) {
            // Symmetric penalty, 1 °C ≈ 1 z (NOOP's skin-temperature scale).
            terms.append((0.10, -abs(temp - base) / 1.0))
            tempDelta = temp - base
        }

        let combined = terms.reduce(0) { $0 + $1.weight * $1.z } / terms.reduce(0) { $0 + $1.weight }
        let score = Int((60 + 15 * combined).rounded())
        return Readiness(
            score: min(100, max(1, score)),
            baselineNights: nights,
            hrvVsBaseline: rmssd / exp(lnMean) - 1,
            restingHRVsBaseline: restingHR - rhrMean,
            respiratoryRateVsBaseline: respDelta,
            skinTempDeviation: tempDelta
        )
    }
}

/// Possible-illness hint, shown apart from the readiness score. A signal holds when it is off on each
/// of the last two nights against a 28-day baseline ending 3 days before the latest night; the flag
/// is raised at two or more signals. Thresholds from NOOP's docs (docs/WHOOP5_DATA_AND_SLEEP.md §3.2).
struct IllnessFlag: Equatable {
    enum Signal: String, CaseIterable {
        case restingHR, hrv, skinTemp, respiratoryRate
    }

    var signals: Set<Signal>
    var isRaised: Bool { signals.count >= 2 }

    /// nil until there are two dated nights and at least one metric with a baseline.
    static func evaluate(_ nights: [Readiness.Night]) -> IllnessFlag? {
        let dated = nights.compactMap { n in n.date.map { ($0, n) } }.sorted { $0.0 < $1.0 }
        guard dated.count >= 2, let latest = dated.last?.0 else { return nil }
        let recent = dated.suffix(2).map(\.1)
        let baselineEnd = latest.addingTimeInterval(-3 * 86400)
        let baselineStart = baselineEnd.addingTimeInterval(-28 * 86400)
        let baseline = dated.filter { $0.0 >= baselineStart && $0.0 < baselineEnd }.map(\.1)

        var signals = Set<Signal>()
        var evaluated = 0
        func check(_ signal: Signal, _ key: KeyPath<Readiness.Night, Double?>, _ isOff: (Double, Double) -> Bool) {
            let values = baseline.compactMap { $0[keyPath: key] }
            guard values.count >= Readiness.minimumExtraNights, let base = Stats.median(values) else { return }
            evaluated += 1
            if recent.allSatisfy({ $0[keyPath: key].map { isOff($0, base) } ?? false }) { signals.insert(signal) }
        }
        check(.restingHR, \.restingHR) { $0 >= $1 + 5 }
        check(.hrv, \.rmssd) { $0 <= 0.8 * $1 }
        check(.skinTemp, \.skinTempC) { $0 >= $1 + 0.6 }
        check(.respiratoryRate, \.respiratoryRate) { $0 >= $1 + 1.5 }
        return evaluated > 0 ? IllnessFlag(signals: signals) : nil
    }
}

extension IllnessFlag.Signal {
    var label: String {
        switch self {
        case .restingHR: return "wyższe tętno spoczynkowe"
        case .hrv: return "niższe HRV"
        case .skinTemp: return "cieplejsza skóra"
        case .respiratoryRate: return "szybszy oddech"
        }
    }
}
