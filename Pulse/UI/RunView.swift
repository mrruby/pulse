import SwiftUI

struct RunView: View {
    @Environment(AppModel.self) private var model
    @State private var finished: SessionMeta?
    @State private var confirmFinish = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    ScreenHeader(eyebrow: "Bieg", lead: "Czas na", accent: "bieg")
                    SensorBadge()
                    if model.run.isActive {
                        activeRun
                    } else {
                        idleRun
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .brandScreen()
            .navigationTitle("Bieg")
            .onAppear { model.run.startPreview() }
            .onDisappear { model.run.stopPreview() }
            .sheet(item: $finished) { meta in
                NavigationStack {
                    SessionDetailView(sessionID: meta.id, celebrate: true)
                        .toolbar { Button("Gotowe") { finished = nil } }
                }
            }
            .confirmationDialog("Zakończyć bieg?", isPresented: $confirmFinish, titleVisibility: .visible) {
                Button("Zapisz bieg") { finished = model.finishRun() }
                Button("Odrzuć bieg", role: .destructive) { model.run.discard() }
                Button("Biegnę dalej", role: .cancel) {}
            }
        }
    }

    // MARK: - Idle

    private var idleRun: some View {
        VStack(spacing: 18) {
            VStack(spacing: 14) {
                Kapibara(mood: .running)
                    .frame(maxWidth: 230)
                    .padding(.top, 6)
                Text("Barbara już rozgrzewa łapki")
                    .font(.brandTitle3)
                    .foregroundStyle(Brand.ink)
                gpsStatus
                    .font(.outfit(14, .medium, relativeTo: .subheadline))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Brand.surface.opacity(0.85), in: Capsule())
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .padding(.horizontal, 16)
            .background(Brand.softGradient, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Brand.line, lineWidth: 1))

            Button {
                model.run.start()
            } label: {
                Label("Zacznij bieg", systemImage: "figure.run")
            }
            .buttonStyle(.pill(.primary, large: true))
            .disabled(model.sleep.isRecording)
            if model.sleep.isRecording {
                note("Trwa nagrywanie snu. Zakończ je w karcie Sen, zanim zaczniesz bieg.")
            } else if !model.sensor.connection.isLinked {
                note("Opaska nie jest połączona. Bieg i tak nagra się z GPS.")
            }

            Card(title: "Strefy tętna", eyebrow: "Twoje tętno") {
                let zones = HRZones(maxHR: model.settings.maxHR)
                VStack(spacing: 8) {
                    ForEach((1..<HRZones.names.count).reversed(), id: \.self) { zone in
                        HStack(spacing: 10) {
                            ZoneSwatch(zone: zone)
                            Text(HRZones.names[zone])
                                .font(.brandSubheadline)
                            Spacer()
                            Text("\(zones.range(of: zone).lowerBound)–\(zones.range(of: zone).upperBound) ud./min")
                                .font(.outfit(14, .medium, relativeTo: .subheadline).monospacedDigit())
                                .foregroundStyle(Brand.ink2)
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 10)
                        .background(Brand.surfaceSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                Text("Tętno maks. \(model.settings.maxHR), spoczynkowe \(model.restingHR). Zmienisz je w karcie Opaska, w sekcji Profil.")
                    .font(.brandCaption)
                    .foregroundStyle(Brand.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.brandFootnote)
            .foregroundStyle(Brand.ink2)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var gpsStatus: some View {
        if let fix = model.run.lastFix {
            let good = fix.hAcc > 0 && fix.hAcc <= 10
            let ok = fix.hAcc > 0 && fix.hAcc <= DistanceAccumulator.maxAccuracy
            let accuracy = "±\(Int(fix.hAcc)) m"
            Label(
                good ? "Dobry sygnał GPS (\(accuracy))" : (ok ? "Sygnał GPS wystarczy (\(accuracy))" : "Słaby sygnał GPS (\(accuracy)), poczekaj chwilę"),
                systemImage: "location.fill"
            )
            .foregroundStyle(good ? Brand.purpleText : (ok ? Brand.orangeText : Brand.pinkText))
        } else {
            Label("Czekam na GPS. Na zewnątrz złapie szybciej.", systemImage: "location.slash")
                .foregroundStyle(Brand.ink2)
        }
    }

    // MARK: - Active

    private var activeRun: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let run = model.run
            let zones = HRZones(maxHR: model.settings.maxHR)
            let bpm = model.sensor.latest.flatMap { context.date.timeIntervalSince($0.t) < 5 ? $0.bpm : nil }
            VStack(spacing: 18) {
                VStack(spacing: 4) {
                    Kapibara(mood: run.state == .paused ? .chill : .running)
                        .frame(width: 130)
                    if run.state == .paused {
                        Chip(text: "PAUZA")
                    }
                    Text(Format.duration(run.movingSeconds(now: context.date)))
                        .font(.outfit(64, .bold, relativeTo: .largeTitle).monospacedDigit())
                        .foregroundStyle(Brand.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Brand.softGradient, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                TileRow {
                    MetricTile(title: "Dystans", value: PL.km(run.meters), unit: "km")
                    MetricTile(title: "Tempo", value: Format.pace(run.currentPace(now: context.date)), unit: "/km")
                }
                .fixedSize(horizontal: false, vertical: true)
                TileRow {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Tętno")
                            .font(.outfit(13, .medium, relativeTo: .caption))
                            .foregroundStyle(Brand.ink2)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(bpm.map(String.init) ?? "–")
                                .font(.outfit(24, .semibold, relativeTo: .title2).monospacedDigit())
                            Text("ud./min").font(.brandCaption).foregroundStyle(Brand.ink2)
                        }
                        if let bpm {
                            let zone = zones.zone(for: bpm)
                            HStack(spacing: 6) {
                                ZoneSwatch(zone: zone)
                                Text(HRZones.names[zone]).font(.brandCaption)
                            }
                        }
                    }
                    .foregroundStyle(Brand.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(14)
                    .background(Brand.panelPink, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .accessibilityElement(children: .combine)
                    MetricTile(
                        title: "Śr. tempo · tętno",
                        value: Format.pace(run.meters > 50 ? run.movingSeconds(now: context.date) / run.meters * 1000 : nil),
                        unit: run.averageHR.map { "/km · \(PL.int($0)) ud./min" } ?? "/km"
                    )
                }
                .fixedSize(horizontal: false, vertical: true)
                Card(title: "Czas w strefach") {
                    ZoneBars(seconds: run.zoneSeconds, maxHR: model.settings.maxHR)
                }
                HStack(spacing: 12) {
                    if run.state == .running {
                        Button { run.pause() } label: {
                            Label("Pauza", systemImage: "pause.fill")
                        }
                        .buttonStyle(.pill(.soft, large: true))
                    } else {
                        Button { run.resumeFromPause() } label: {
                            Label("Wznów", systemImage: "play.fill")
                        }
                        .buttonStyle(.pill(.primary, large: true))
                    }
                    Button { confirmFinish = true } label: {
                        Label("Zakończ", systemImage: "stop.fill")
                    }
                    .buttonStyle(.pill(.secondary, large: true))
                }
                note("Możesz zablokować telefon. GPS i tętno nagrywają się dalej.")
            }
        }
    }
}
