import SwiftUI

struct RunView: View {
    @Environment(AppModel.self) private var model
    @State private var finished: SessionMeta?
    @State private var confirmFinish = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    SensorBadge()
                    if model.run.isActive {
                        activeRun
                    } else {
                        idleRun
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Run")
            .onAppear { model.run.startPreview() }
            .onDisappear { model.run.stopPreview() }
            .sheet(item: $finished) { meta in
                NavigationStack {
                    SessionDetailView(sessionID: meta.id)
                        .toolbar { Button("Done") { finished = nil } }
                }
            }
            .confirmationDialog("Finish run?", isPresented: $confirmFinish, titleVisibility: .visible) {
                Button("Save run") { finished = model.finishRun() }
                Button("Discard run", role: .destructive) { model.run.discard() }
                Button("Keep running", role: .cancel) {}
            }
        }
    }

    // MARK: - Idle

    private var idleRun: some View {
        VStack(spacing: 16) {
            Card(title: "GPS") {
                gpsStatus
            }
            Card(title: "Heart rate zones") {
                let zones = HRZones(maxHR: model.settings.maxHR)
                ForEach((1..<HRZones.names.count).reversed(), id: \.self) { zone in
                    HStack {
                        Circle().fill(Palette.zones[zone]).frame(width: 10, height: 10)
                        Text(HRZones.names[zone])
                        Spacer()
                        Text("\(zones.range(of: zone).lowerBound)–\(zones.range(of: zone).upperBound) bpm")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
                Text("Max HR \(model.settings.maxHR) · resting HR \(model.restingHR). Change in Band → Profile.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                model.run.start()
            } label: {
                Label("Start run", systemImage: "figure.run")
                    .font(.title2.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 64)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(model.sleep.isRecording)
            if model.sleep.isRecording {
                Text("Sleep tracking is on. Stop it on the Sleep tab before starting a run.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if !model.sensor.connection.isLinked {
                Text("The band isn't connected. The run will still record GPS.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var gpsStatus: some View {
        if let fix = model.run.lastFix {
            let good = fix.hAcc > 0 && fix.hAcc <= 10
            let ok = fix.hAcc > 0 && fix.hAcc <= DistanceAccumulator.maxAccuracy
            Label(
                good ? "Good signal (±\(Int(fix.hAcc)) m)" : (ok ? "Usable signal (±\(Int(fix.hAcc)) m)" : "Weak signal (±\(Int(fix.hAcc)) m), wait a moment"),
                systemImage: "location.fill"
            )
            .foregroundStyle(good ? .green : (ok ? .orange : .red))
        } else {
            Label("Waiting for GPS… (go outside for a better fix)", systemImage: "location.slash")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Active

    private var activeRun: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let run = model.run
            let zones = HRZones(maxHR: model.settings.maxHR)
            let bpm = model.sensor.latest.flatMap { context.date.timeIntervalSince($0.t) < 5 ? $0.bpm : nil }
            VStack(spacing: 16) {
                if run.state == .paused {
                    Text("PAUSED").font(.headline).foregroundStyle(.orange)
                }
                Text(Format.duration(run.movingSeconds(now: context.date)))
                    .font(.system(size: 64, weight: .bold, design: .rounded).monospacedDigit())
                HStack(spacing: 12) {
                    MetricTile(title: "Distance", value: Format.km(run.meters), unit: "km")
                    MetricTile(title: "Pace", value: Format.pace(run.currentPace(now: context.date)), unit: "/km")
                }
                HStack(spacing: 12) {
                    MetricTile(
                        title: "Heart rate",
                        value: bpm.map(String.init) ?? "–",
                        unit: bpm.map { HRZones.names[zones.zone(for: $0)] } ?? "bpm",
                        tint: bpm.map { Palette.zones[zones.zone(for: $0)] } ?? .primary
                    )
                    MetricTile(
                        title: "Avg pace · avg HR",
                        value: Format.pace(run.meters > 50 ? run.movingSeconds(now: context.date) / run.meters * 1000 : nil),
                        unit: run.averageHR.map { "· \(Int($0.rounded())) bpm" } ?? ""
                    )
                }
                Card(title: "Time in zones") {
                    ZoneBars(seconds: run.zoneSeconds, maxHR: model.settings.maxHR)
                }
                HStack(spacing: 12) {
                    if run.state == .running {
                        Button { run.pause() } label: {
                            Label("Pause", systemImage: "pause.fill").frame(maxWidth: .infinity, minHeight: 56)
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button { run.resumeFromPause() } label: {
                            Label("Resume", systemImage: "play.fill").frame(maxWidth: .infinity, minHeight: 56)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                    }
                    Button { confirmFinish = true } label: {
                        Label("Finish", systemImage: "stop.fill").frame(maxWidth: .infinity, minHeight: 56)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
                .font(.title3.weight(.semibold))
                Text("You can lock the phone; GPS and heart rate keep recording.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
