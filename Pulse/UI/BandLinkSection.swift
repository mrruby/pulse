import SwiftUI

/// Status of the WHOOP 5.0/MG proprietary link: pairing, live heart rate, history download.
struct BandLinkSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sensor = model.sensor
        if let phase = sensor.whoopPhase {
            Section {
                LabeledContent("Status", value: phase.rawValue)
                if phase == .needsPairing || phase == .bonding {
                    pairingHelp
                    Button("Pair band") { sensor.pairBand() }
                }
                if let source = sensor.liveSource {
                    LabeledContent("Live heart rate from", value: source)
                }
                if let firmware = sensor.bandFirmware {
                    LabeledContent("Firmware", value: firmware)
                }
                if let offset = sensor.bandClockOffset {
                    LabeledContent("Band clock", value: abs(offset) <= 2 ? "OK" : String(format: "%+.0f s", offset))
                }
                historyRows
                if phase == .ready {
                    Button(sensor.history.running ? "Downloading…" : "Download history now") { sensor.syncBandHistory() }
                        .disabled(sensor.history.running)
                }
            } header: {
                Text("WHOOP link")
            } footer: {
                Text("The band records heart rate, beat-to-beat intervals, wrist movement and skin temperature every second, even when the phone is away. Pulse downloads it and saves it before telling the band it may free the space.")
            }
        }
    }

    @ViewBuilder
    private var historyRows: some View {
        let sensor = model.sensor
        if sensor.history.running {
            LabeledContent("History", value: "downloading… \(sensor.history.recordsThisRound) s of data")
        } else if let error = sensor.history.lastError {
            LabeledContent("History", value: "stopped: \(error)")
        }
        if let pages = sensor.history.backlogPages, pages > 0 {
            LabeledContent("Waiting on the band", value: "≈ \(Int((Double(pages) * 13.6 / 3600).rounded())) h of data")
        }
        LabeledContent("Stored on this phone", value: Format.hoursMinutes(Double(sensor.bandStoredRecords) / 60))
        if let last = sensor.bandLastSync {
            LabeledContent("Last download", value: last.formatted(date: .abbreviated, time: .shortened))
        }
    }

    private var pairingHelp: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("To pair the band with this iPhone:").font(.subheadline.weight(.semibold))
            Text("1. On any other iPhone that used this band: Settings → Bluetooth → WHOOP → Forget This Device (or turn Bluetooth off).")
            Text("2. On this iPhone: Settings → Bluetooth → if a WHOOP entry is listed, Forget This Device.")
            Text("3. Take the band off and tap it firmly until the lights flash blue.")
            Text("4. Tap Pair band below and accept the iOS pairing request.")
        }
        .font(.footnote)
    }
}
