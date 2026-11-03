import SwiftUI

struct SleepView: View {
    @Environment(AppModel.self) private var model
    @State private var finished: SessionMeta?
    @State private var confirmStop = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    SensorBadge()
                    if model.sleep.isRecording {
                        recording
                    } else {
                        idle
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Sleep")
            .navigationDestination(for: String.self) { SessionDetailView(sessionID: $0) }
            .sheet(item: $finished) { meta in
                NavigationStack {
                    SessionDetailView(sessionID: meta.id)
                        .toolbar { Button("Done") { finished = nil } }
                }
            }
            .confirmationDialog("Stop sleep tracking?", isPresented: $confirmStop, titleVisibility: .visible) {
                Button("Stop and analyse") { finished = model.stopSleep() }
                Button("Discard night", role: .destructive) { model.sleep.discard() }
                Button("Keep tracking", role: .cancel) {}
            }
        }
    }

    private var idle: some View {
        VStack(spacing: 16) {
            if let flag = model.illnessFlag, flag.isRaised {
                Card(title: "Take it easy today") {
                    Text("Two or more signs are off compared with her usual nights: \(flag.signals.map(\.label).sorted().joined(separator: ", ")). This can come before a cold.")
                        .font(.subheadline)
                }
            }
            if model.sensor.whoopPhase != nil {
                Card(title: "Nights are automatic") {
                    Text("The band records the night on its own. When the phone reconnects in the morning, Pulse downloads it and the night appears here. Manual tracking below is only needed with other sensors.")
                        .font(.subheadline)
                    Button("Download from the band now") { model.sensor.syncBandHistory() }
                        .disabled(model.sensor.history.running || model.sensor.whoopPhase != .ready)
                }
            }
            if let last = model.sleepSessions.first, let summary = last.sleepSummary {
                NavigationLink(value: last.id) {
                    LastNightCard(meta: last, summary: summary, readiness: model.readiness(for: last))
                }
                .buttonStyle(.plain)
            }
            Button {
                model.sleep.start()
            } label: {
                Label("Start sleep tracking", systemImage: "bed.double.fill")
                    .font(.title2.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 64)
            }
            .buttonStyle(.borderedProminent)
            .tint(.indigo)
            .disabled(model.run.isActive)
            if model.run.isActive {
                Text("A run is in progress. Finish it before starting sleep tracking.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Card(title: "For a good night of data") {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Put the phone on its charger, within a few metres of the bed.", systemImage: "battery.100.bolt")
                    Label("Don't swipe Pulse away in the app switcher; locking the phone is fine.", systemImage: "hand.raised")
                    Label("Wear the band snug, a finger's width above the wrist bone.", systemImage: "applewatch")
                    Label("Tap Stop when you get up; sleep is worked out from the heart rate.", systemImage: "sunrise")
                }
                .font(.subheadline)
            }
        }
    }

    private var recording: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let sleep = model.sleep
            let start = sleep.meta?.start ?? context.date
            VStack(spacing: 16) {
                Text("Tracking since \(start.formatted(date: .omitted, time: .shortened))")
                    .font(.headline)
                Text(Format.duration(context.date.timeIntervalSince(start)))
                    .font(.system(size: 56, weight: .bold, design: .rounded).monospacedDigit())
                HStack(spacing: 12) {
                    MetricTile(title: "Heart rate", value: sleep.lastSample.map { "\($0.bpm)" } ?? "–", unit: "bpm", tint: .red)
                    MetricTile(title: "Data coverage", value: "\(Int((sleep.coverage(now: context.date) * 100).rounded()))", unit: "%")
                }
                HStack(spacing: 12) {
                    MetricTile(title: "Beats logged", value: "\(sleep.beatCount)")
                    MetricTile(title: "Disconnects", value: "\(sleep.meta?.disconnects ?? 0)")
                }
                Button { confirmStop = true } label: {
                    Label("Stop and analyse", systemImage: "sun.max.fill")
                        .font(.title3.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 56)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                Text("Good night. You can lock the phone now.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct LastNightCard: View {
    var meta: SessionMeta
    var summary: SleepSummary
    var readiness: Readiness

    var body: some View {
        Card(title: "Last night · \(meta.start.formatted(.dateTime.weekday(.wide)))") {
            HStack(alignment: .center, spacing: 16) {
                ReadinessRing(readiness: readiness)
                VStack(alignment: .leading, spacing: 6) {
                    Text(Format.hoursMinutes(summary.asleepMinutes)).font(.title.weight(.bold))
                    Text("asleep · \(Int(((summary.efficiency ?? 0) * 100).rounded()))% efficiency").font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        if let hrv = summary.rmssd { Label("\(Int(hrv.rounded())) ms", systemImage: "waveform.path.ecg") }
                        if let rhr = summary.lowestHR { Label("\(Int(rhr.rounded())) bpm", systemImage: "heart") }
                    }
                    .font(.subheadline)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            if meta.isDemo {
                Text("Demo data").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

struct ReadinessRing: View {
    var readiness: Readiness

    var body: some View {
        ZStack {
            Circle().stroke(Color.gray.opacity(0.2), lineWidth: 8)
            if let score = readiness.score {
                Circle()
                    .trim(from: 0, to: Double(score) / 100)
                    .stroke(Palette.readiness(score), style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text("\(score)").font(.title2.weight(.bold).monospacedDigit())
                    Text("ready").font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                VStack(spacing: 0) {
                    Text("\(readiness.baselineNights)/\(Readiness.minimumNights)").font(.headline.monospacedDigit())
                    Text("nights").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 76, height: 76)
    }
}
