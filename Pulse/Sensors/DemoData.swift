import Foundation

/// Deterministic RNG so demo data and tests are reproducible.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func gaussian() -> Double {
        let u1 = max(Double.leastNonzeroMagnitude, Double.random(in: 0..<1, using: &self))
        let u2 = Double.random(in: 0..<1, using: &self)
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}

/// Generates beats for a target heart rate, packaged as 1 Hz notifications like a real strap.
struct BeatGenerator {
    var rng: SeededRandom
    private var msUntilNextBeat: Double = 800
    private var phase: Double = 0

    init(seed: UInt64) { rng = SeededRandom(seed: seed) }

    /// RR intervals (ms) for one second at `bpm`, with `variability` as a fraction (0.03 ≈ RMSSD 25–40 ms at rest).
    mutating func second(bpm: Double, variability: Double) -> [UInt16] {
        var budget = 1000.0
        var rr: [UInt16] = []
        while msUntilNextBeat <= budget {
            budget -= msUntilNextBeat
            phase += 1
            // Respiratory sinus arrhythmia (~4.5 beats per breath) plus beat-to-beat noise.
            let base = 60000 / max(bpm, 30)
            let interval = base * (1 + variability * sin(phase * 2 * .pi / 4.5) + variability * 0.6 * rng.gaussian())
            let clamped = min(1900, max(320, interval))
            rr.append(UInt16(clamped.rounded()))
            msUntilNextBeat = clamped
        }
        msUntilNextBeat -= budget
        return rr
    }
}

enum DemoData {
    /// A synthetic night: 18 min awake in bed, sleep with ~90-minute cycles and slowly falling
    /// HR, one 12-minute awakening at 3h10, a 6-minute Bluetooth dropout at 4h30, and
    /// 15 minutes awake at the end. `hrvScale` shifts nightly HRV so several nights differ.
    static func night(start: Date, duration: TimeInterval = 7 * 3600 + 55 * 60, seed: UInt64 = 1, hrvScale: Double = 1, hrOffset: Double = 0) -> [HRSample] {
        var gen = BeatGenerator(seed: seed)
        var noise = SeededRandom(seed: seed &* 31)
        var samples: [HRSample] = []
        let seconds = Int(duration)
        let wakeAt = seconds - 15 * 60
        samples.reserveCapacity(seconds)

        for s in 0..<seconds {
            let minute = Double(s) / 60
            let isGap = (270 * 60..<276 * 60).contains(s)
            let awake = s < 18 * 60 || (190 * 60..<202 * 60).contains(s) || s >= wakeAt

            var bpm: Double
            var variability: Double
            if awake {
                bpm = 69 + hrOffset
                variability = 0.025
            } else {
                // Falls from 58 to 52 across the night; REM-like bumps late in each 90-min cycle.
                let progress = minute / (Double(wakeAt) / 60)
                bpm = 58 - 6 * progress + hrOffset
                let cycle = (minute - 18).truncatingRemainder(dividingBy: 90)
                if cycle > 70 { bpm += 4 }
                variability = (cycle < 45 ? 0.055 : 0.04) * hrvScale
            }
            bpm += 1.5 * noise.gaussian()

            let rr = gen.second(bpm: bpm, variability: variability)
            if isGap { continue }
            samples.append(HRSample(
                t: start.addingTimeInterval(Double(s)),
                bpm: Int(bpm.rounded()),
                contact: .detected,
                rrRaw: rr
            ))
        }
        return samples
    }
}

enum DemoScenario: String, CaseIterable, Identifiable {
    case resting
    case running
    var id: String { rawValue }
    var label: String {
        switch self {
        case .resting: return "Spoczynek"
        case .running: return "Bieg"
        }
    }
}

/// Live fake sensor for the simulator (which has no Bluetooth). It encodes real
/// 0x2A37 packets so the same parser and pipeline are exercised.
final class DemoHeartRateSource {
    var scenario: DemoScenario = .resting {
        didSet { if scenario != oldValue { scenarioStart = Date() } }
    }
    var onPacket: ((Data, Date) -> Void)?

    private var timer: Timer?
    private var generator = BeatGenerator(seed: UInt64(Date().timeIntervalSince1970))
    private var noise = SeededRandom(seed: 7)
    private var scenarioStart = Date()

    var isRunning: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        scenarioStart = Date()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let elapsed = Date().timeIntervalSince(scenarioStart)
        let bpm: Double
        let variability: Double
        switch scenario {
        case .resting:
            bpm = 61 + 2 * noise.gaussian()
            variability = 0.04
        case .running:
            // Warm up over 3 minutes, then hover around 155 with slow drift.
            let warm = min(1, elapsed / 180)
            bpm = 95 + 60 * warm + 6 * sin(elapsed / 90) + 2 * noise.gaussian()
            variability = 0.01
        }
        let rr = generator.second(bpm: bpm, variability: variability)
        onPacket?(Self.encode(bpm: Int(bpm.rounded()), rr: rr), Date())
    }

    static func encode(bpm: Int, rr: [UInt16]) -> Data {
        // Flags: UInt8 HR, contact supported + detected (0b110), RR present (0x10).
        var bytes: [UInt8] = [0x16, UInt8(clamping: bpm)]
        for value in rr {
            bytes.append(UInt8(value & 0xFF))
            bytes.append(UInt8(value >> 8))
        }
        return Data(bytes)
    }
}
