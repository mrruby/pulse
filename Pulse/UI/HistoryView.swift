import Charts
import MapKit
import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            List {
                if model.sessions.isEmpty {
                    ContentUnavailableView("Nothing recorded yet", systemImage: "list.bullet.rectangle", description: Text("Runs and nights you record show up here."))
                }
                ForEach(model.sessions) { meta in
                    NavigationLink(value: meta.id) {
                        SessionRow(meta: meta)
                    }
                }
                .onDelete { offsets in
                    for index in offsets { model.delete(model.sessions[index]) }
                }
            }
            .navigationTitle("History")
            .navigationDestination(for: String.self) { SessionDetailView(sessionID: $0) }
        }
    }
}

struct SessionRow: View {
    var meta: SessionMeta

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: meta.kind == .run ? "figure.run" : "bed.double.fill")
                .font(.title2)
                .foregroundStyle(meta.kind == .run ? .green : .indigo)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(meta.start.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if meta.isDemo { Text("demo").font(.caption).foregroundStyle(.orange) }
            if meta.savedToHealth { Image(systemName: "heart.text.square.fill").foregroundStyle(.pink) }
        }
    }

    private var detail: String {
        if let run = meta.runSummary {
            return "\(Format.km(run.meters)) km · \(Format.duration(run.movingSeconds)) · \(run.averageHR.map { "\(Int($0.rounded())) bpm" } ?? "no HR")"
        }
        if let sleep = meta.sleepSummary {
            return "\(Format.hoursMinutes(sleep.asleepMinutes)) asleep · HRV \(sleep.rmssd.map { "\(Int($0.rounded())) ms" } ?? "–")"
        }
        return "Not analysed"
    }
}

struct SessionDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var sessionID: String
    @State private var confirmDelete = false
    @State private var saving = false
    @State private var gpxURL: URL?

    var body: some View {
        Group {
            if let meta = model.sessions.first(where: { $0.id == sessionID }) {
                ScrollView {
                    VStack(spacing: 16) {
                        if let run = meta.runSummary {
                            RunDetail(summary: run)
                        } else if let sleep = meta.sleepSummary {
                            SleepDetail(meta: meta, summary: sleep, readiness: model.readiness(for: meta))
                        }
                        actions(meta)
                    }
                    .padding()
                }
                .background(Color(.systemGroupedBackground))
                .task(id: meta.runSummary?.meters) {
                    if meta.kind == .run { gpxURL = model.gpxURL(for: meta) }
                }
                .navigationTitle(meta.kind == .run ? "Run" : "Night")
                .navigationBarTitleDisplayMode(.inline)
                .confirmationDialog("Delete this session?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) {
                        model.delete(meta)
                        dismiss()
                    }
                }
            } else {
                ContentUnavailableView("Session not found", systemImage: "questionmark")
            }
        }
    }

    @ViewBuilder
    private func actions(_ meta: SessionMeta) -> some View {
        Card(title: meta.start.formatted(date: .complete, time: .shortened)) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Sensor: \(meta.deviceName ?? "unknown") · RR unit: \(meta.rrUnit.label) · disconnects: \(meta.disconnects)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if meta.savedToHealth {
                    Label("Saved to Apple Health", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if !meta.isDemo {
                    Button {
                        saving = true
                        Task {
                            await model.saveToHealth(meta)
                            saving = false
                        }
                    } label: {
                        Label(saving ? "Saving…" : "Save to Apple Health", systemImage: "heart.text.square")
                    }
                    .disabled(saving)
                }
                if meta.kind == .run && !meta.isDemo {
                    StravaRunStatus(meta: meta)
                }
                if meta.kind == .run, let gpx = gpxURL {
                    ShareLink(item: gpx) { Label("Share GPX (for Strava)", systemImage: "square.and.arrow.up") }
                }
                ShareLink(item: model.csvURL(for: meta)) { Label("Share raw heart-rate CSV", systemImage: "tablecells") }
                Button { model.reanalyze(meta) } label: {
                    Label("Re-analyse with current settings", systemImage: "arrow.clockwise")
                }
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }
}

struct RunDetail: View {
    var summary: RunSummary

    var body: some View {
        VStack(spacing: 16) {
            if summary.track.count >= 2 {
                Map {
                    MapPolyline(coordinates: summary.track.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
                        .stroke(.orange, lineWidth: 4)
                }
                .frame(height: 240)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                MetricTile(title: "Distance", value: Format.km(summary.meters), unit: "km")
                MetricTile(title: "Moving time", value: Format.duration(summary.movingSeconds))
                MetricTile(title: "Avg pace", value: Format.pace(summary.averagePace), unit: "/km")
                MetricTile(title: "Avg · max HR", value: summary.averageHR.map { "\(Int($0.rounded()))" } ?? "–", unit: summary.maxHR.map { "· \($0) bpm" } ?? "")
                MetricTile(title: "Training load (TRIMP)", value: "\(Int(summary.trimp.rounded()))")
                MetricTile(title: "Elevation gain", value: "\(Int(summary.elevationGain.rounded()))", unit: "m")
            }
            if !summary.hrSeries.isEmpty {
                Card(title: "Heart rate") { HeartRateChart(points: summary.hrSeries, maxHR: summary.maxHRUsed) }
            }
            Card(title: "Time in zones") {
                ZoneBars(seconds: summary.zoneSeconds, maxHR: summary.maxHRUsed)
                Text("Max HR \(summary.maxHRUsed), resting HR \(summary.restingHRUsed)").font(.caption).foregroundStyle(.secondary)
            }
            if !summary.splits.isEmpty {
                Card(title: "Splits") {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        GridRow {
                            Text("km").bold()
                            Text("Pace").bold()
                            Text("Time").bold()
                            Text("HR").bold()
                        }
                        ForEach(summary.splits) { split in
                            GridRow {
                                Text(split.meters >= 999 ? "\(split.index)" : String(format: "%.2f", split.meters / 1000))
                                Text(Format.pace(split.pace))
                                Text(Format.duration(split.seconds))
                                Text(split.averageHR.map { "\(Int($0.rounded()))" } ?? "–")
                            }
                            .monospacedDigit()
                        }
                    }
                    .font(.subheadline)
                }
            }
        }
    }
}

struct SleepDetail: View {
    var meta: SessionMeta
    var summary: SleepSummary
    var readiness: Readiness

    var body: some View {
        VStack(spacing: 16) {
            Card {
                HStack(spacing: 16) {
                    ReadinessRing(readiness: readiness)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Format.hoursMinutes(summary.asleepMinutes)).font(.largeTitle.weight(.bold))
                        Text("asleep of \(Format.hoursMinutes(summary.inBedMinutes)) in bed").foregroundStyle(.secondary)
                        Text(readinessText).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Card(title: "Timeline") {
                SleepTimelineChart(segments: summary.segments)
                if let onset = summary.sleepOnset, let wake = summary.finalWake {
                    Text("Fell asleep \(onset.formatted(date: .omitted, time: .shortened)) · woke \(wake.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                MetricTile(title: "Efficiency", value: summary.efficiency.map { "\(Int(($0 * 100).rounded()))" } ?? "–", unit: "%")
                MetricTile(title: "Time to fall asleep", value: summary.latencyMinutes.map { "\(Int($0))" } ?? "–", unit: "min")
                MetricTile(title: "Awake after falling asleep", value: "\(Int(summary.awakeAfterOnsetMinutes))", unit: "min · \(summary.awakenings)×")
                MetricTile(title: "HRV (RMSSD)", value: summary.rmssd.map { "\(Int($0.rounded()))" } ?? "–", unit: "ms", tint: .teal)
                MetricTile(title: "Lowest HR", value: summary.lowestHR.map { "\(Int($0.rounded()))" } ?? "–", unit: "bpm", tint: .red)
                MetricTile(title: "Avg sleeping HR", value: summary.averageSleepingHR.map { "\(Int($0.rounded()))" } ?? "–", unit: "bpm")
                MetricTile(title: "Data coverage", value: "\(Int((summary.coverage * 100).rounded()))", unit: "%")
                MetricTile(title: "HRV (SDNN)", value: summary.sdnn.map { "\(Int($0.rounded()))" } ?? "–", unit: "ms")
                if let resp = summary.respiratoryRate {
                    MetricTile(title: "Breathing rate", value: String(format: "%.1f", resp), unit: "/min", tint: .blue)
                }
                if let skin = summary.skinTempC {
                    MetricTile(title: "Skin temperature", value: String(format: "%.1f", skin), unit: readiness.skinTempDeviation.map { String(format: "°C · %+.1f", $0) } ?? "°C", tint: .orange)
                }
                if let spo2 = summary.spo2 {
                    MetricTile(title: "SpO₂ (experimental)", value: "\(Int(spo2.rounded()))", unit: "%")
                }
            }
            if !summary.hrPerMinute.isEmpty {
                Card(title: "Heart rate") { HeartRateChart(points: summary.hrPerMinute, maxHR: nil) }
            }
            if !summary.hrvWindows.isEmpty {
                Card(title: "HRV through the night (5-min RMSSD)") {
                    Chart(summary.hrvWindows) { point in
                        BarMark(x: .value("Time", point.t), y: .value("RMSSD", point.v), width: 3)
                            .foregroundStyle(.teal)
                    }
                    .chartYAxisLabel("ms")
                    .frame(height: 150)
                }
            }
            Text(summary.source == "band"
                 ? "Recorded by the band. Sleep and wake come from wrist movement plus heart rate (van Hees inactivity, Webster rescoring); there are no sleep stages. HRV, lowest heart rate and breathing rate are the most reliable numbers; skin temperature only means something compared with her other nights."
                 : "Sleep and wake are estimated from heart rate only. Expect quiet wakefulness to be under-counted, and no sleep stages. HRV and lowest heart rate are the most reliable numbers here.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var readinessText: String {
        guard readiness.score != nil else {
            return "Readiness appears after \(Readiness.minimumNights) nights (\(readiness.baselineNights) so far)."
        }
        var parts: [String] = []
        if let hrv = readiness.hrvVsBaseline { parts.append("HRV \(hrv >= 0 ? "+" : "")\(Int((hrv * 100).rounded()))% vs usual") }
        if let rhr = readiness.restingHRVsBaseline { parts.append("resting HR \(rhr >= 0 ? "+" : "")\(String(format: "%.1f", rhr)) bpm") }
        if let resp = readiness.respiratoryRateVsBaseline { parts.append(String(format: "breathing %+.1f/min", resp)) }
        if let temp = readiness.skinTempDeviation { parts.append(String(format: "skin %+.1f °C", temp)) }
        return parts.joined(separator: " · ")
    }
}
