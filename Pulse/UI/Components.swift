import Charts
import SwiftUI

enum Palette {
    static let zones: [Color] = [.gray, .blue, .green, .yellow, .orange, .red]
    static let asleep = Color.indigo
    static let awake = Color.orange
    static let unknown = Color.gray.opacity(0.35)

    static func color(for state: SleepState) -> Color {
        switch state {
        case .asleep: return asleep
        case .awake: return awake
        case .unknown: return unknown
        }
    }

    static func readiness(_ score: Int) -> Color {
        score >= 67 ? .green : (score >= 34 ? .yellow : .red)
    }
}

/// Connection status plus live heart rate, shown at the top of each tab.
struct SensorBadge: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let sensor = model.sensor
            let fresh = sensor.latest.map { context.date.timeIntervalSince($0.t) < 5 } ?? false
            HStack(spacing: 10) {
                Circle()
                    .fill(fresh ? Color.green : (sensor.connection.isLinked ? Color.yellow : Color.red))
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(sensor.connection.label).font(.subheadline.weight(.semibold))
                    Text(statusLine(sensor: sensor, fresh: fresh, now: context.date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let bpm = sensor.latest?.bpm, fresh {
                    Label("\(bpm)", systemImage: "heart.fill")
                        .font(.title3.monospacedDigit().weight(.bold))
                        .foregroundStyle(.red)
                        .symbolEffect(.pulse, options: .repeating)
                }
            }
            .padding(12)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func statusLine(sensor: SensorHub, fresh: Bool, now: Date) -> String {
        if fresh {
            var parts = ["Streaming"]
            if let rr = sensor.latest?.rrRaw, !rr.isEmpty { parts.append("beat-to-beat ✓") }
            if let battery = sensor.battery { parts.append("battery \(battery)%") }
            return parts.joined(separator: " · ")
        }
        if let last = sensor.latest {
            return "No data for \(Int(now.timeIntervalSince(last.t)))s"
        }
        return sensor.connection.isLinked ? "Waiting for heart rate…" : "Open the Band tab to connect"
    }
}

struct MetricTile: View {
    var title: String
    var value: String
    var unit: String = ""
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.title2.monospacedDigit().weight(.semibold)).foregroundStyle(tint)
                if !unit.isEmpty { Text(unit).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct HeartRateChart: View {
    var points: [TimePoint]
    var maxHR: Int?

    var body: some View {
        Chart(points) { point in
            LineMark(x: .value("Time", point.t), y: .value("BPM", point.v))
                .interpolationMethod(.monotone)
                .foregroundStyle(.red)
        }
        .chartYScale(domain: yDomain)
        .chartYAxisLabel("bpm")
        .frame(height: 180)
    }

    private var yDomain: ClosedRange<Double> {
        let values = points.map(\.v)
        let low = (values.min() ?? 40) - 5
        let high = (values.max() ?? 180) + 5
        return max(30, low)...max(low + 10, high)
    }
}

struct SleepTimelineChart: View {
    var segments: [SleepSegment]

    var body: some View {
        Chart(segments) { segment in
            RectangleMark(
                xStart: .value("Start", segment.start),
                xEnd: .value("End", segment.end),
                y: .value("State", label(segment.state))
            )
            .foregroundStyle(Palette.color(for: segment.state))
        }
        .chartYScale(domain: ["Awake", "Asleep", "No data"])
        .frame(height: 120)
    }

    private func label(_ state: SleepState) -> String {
        switch state {
        case .asleep: return "Asleep"
        case .awake: return "Awake"
        case .unknown: return "No data"
        }
    }
}

struct ZoneBars: View {
    var seconds: [Double]
    var maxHR: Int

    var body: some View {
        let total = max(seconds.reduce(0, +), 1)
        let zones = HRZones(maxHR: maxHR)
        VStack(spacing: 6) {
            ForEach((1..<seconds.count).reversed(), id: \.self) { zone in
                HStack {
                    Text(HRZones.names[zone]).font(.caption).frame(width: 92, alignment: .leading)
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Palette.zones[zone])
                            .frame(width: seconds[zone] > 0 ? max(2, geo.size.width * seconds[zone] / total) : 0)
                    }
                    .frame(height: 14)
                    Text(Format.duration(seconds[zone])).font(.caption.monospacedDigit()).frame(width: 52, alignment: .trailing)
                }
                .help("\(zones.range(of: zone).lowerBound)–\(zones.range(of: zone).upperBound) bpm")
            }
        }
    }
}

struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title).font(.headline)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
    }
}
