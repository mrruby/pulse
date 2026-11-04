import SwiftUI

/// Status of the WHOOP 5.0/MG proprietary link: pairing, live heart rate, history download.
struct BandLinkSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sensor = model.sensor
        if let phase = sensor.whoopPhase {
            Section {
                LabeledContent("Stan", value: phase.rawValue)
                if phase == .needsPairing || phase == .bonding {
                    pairingHelp
                    Button("Sparuj opaskę") { sensor.pairBand() }
                }
                if let source = sensor.liveSource {
                    LabeledContent("Źródło tętna na żywo", value: source)
                }
                if let firmware = sensor.bandFirmware {
                    LabeledContent("Oprogramowanie", value: firmware)
                }
                if let offset = sensor.bandClockOffset {
                    LabeledContent("Zegar opaski", value: abs(offset) <= 2 ? "w porządku" : "\(PL.signed(offset, 0)) s")
                }
                historyRows
                if phase == .ready {
                    Button(sensor.history.running ? "Pobieram…" : "Pobierz dane z opaski teraz") { sensor.syncBandHistory() }
                        .disabled(sensor.history.running)
                }
            } header: {
                SectionEyebrow("Połączenie z WHOOP")
            } footer: {
                Text("Opaska co sekundę zapisuje tętno, odstępy między uderzeniami, ruch nadgarstka i temperaturę skóry, także gdy telefonu nie ma w pobliżu. Aplikacja pobiera te dane i zapisuje je, zanim pozwoli opasce zwolnić miejsce.")
            }
            .listRowBackground(Brand.surface)
        }
    }

    @ViewBuilder
    private var historyRows: some View {
        let sensor = model.sensor
        if sensor.history.running {
            LabeledContent("Dane z opaski", value: "pobieranie… \(PL.hoursMinutes(Double(sensor.history.recordsThisRound) / 60))")
        } else if let error = sensor.history.lastError {
            LabeledContent("Dane z opaski", value: "przerwane: \(error)")
        }
        if let pages = sensor.history.backlogPages, pages > 0 {
            LabeledContent("Czeka w opasce", value: "ok. \(PL.int(Double(pages) * 13.6 / 3600)) godz. danych")
        }
        LabeledContent("Zapisane w telefonie", value: PL.hoursMinutes(Double(sensor.bandStoredRecords) / 60))
        if let last = sensor.bandLastSync {
            LabeledContent("Ostatnie pobranie", value: PL.dateTime(last))
        }
    }

    private var pairingHelp: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Jak sparować opaskę z tym iPhone'em:").font(.outfit(15, .semibold, relativeTo: .subheadline))
            Text("1. Na każdym innym iPhonie, który używał tej opaski: Ustawienia → Bluetooth → WHOOP → Zapomnij to urządzenie (albo wyłącz Bluetooth).")
            Text("2. Na tym iPhonie: Ustawienia → Bluetooth. Jeśli jest tam WHOOP, wybierz Zapomnij to urządzenie.")
            Text("3. Zdejmij opaskę i stuknij w nią mocno, aż światełka mrugną na niebiesko.")
            Text("4. Dotknij Sparuj opaskę poniżej i zaakceptuj prośbę iOS o parowanie.")
        }
        .font(.brandFootnote)
    }
}
