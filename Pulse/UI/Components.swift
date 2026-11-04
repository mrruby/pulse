import Charts
import SwiftUI

enum Palette {
    /// Rest, Z1…Z5: lilac through purple and orange to deep pink. Fills only; every bar also has its name and time.
    static let zones: [Color] = [
        Color(hex: 0xC9C0D6), Color(hex: 0xB4A3FF), Color(hex: 0x8B6BEB), Color(hex: 0xFF8CC6), Color(hex: 0xFFA800), Color(hex: 0xDD3F95),
    ]

    static func color(for state: SleepState, onDark: Bool) -> Color {
        switch state {
        case .asleep: return onDark ? Brand.lilac : Brand.purple
        case .awake: return onDark ? Brand.orange : Brand.pinkDeep
        case .unknown: return onDark ? Color.white.opacity(0.18) : Brand.line
        }
    }

    /// Readiness ring colour. On the night card the bright brand colours read well; on white, the text tones.
    static func readiness(_ score: Int, onDark: Bool) -> Color {
        if onDark { return score >= 67 ? Brand.yellow : (score >= 34 ? Brand.orange : Brand.pink) }
        return score >= 67 ? Brand.purpleText : (score >= 34 ? Brand.orangeText : Brand.pinkText)
    }
}

/// Connection status plus live heart rate, shown at the top of each tab.
struct SensorBadge: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let sensor = model.sensor
            let fresh = sensor.latest.map { context.date.timeIntervalSince($0.t) < 5 } ?? false
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(fresh ? Brand.panelLilac : (sensor.connection.isLinked ? Brand.panelYellow : Brand.panelPink))
                    Image(systemName: fresh ? "dot.radiowaves.left.and.right" : "sensor.tag.radiowaves.forward")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(fresh ? Brand.purpleText : (sensor.connection.isLinked ? Brand.orangeText : Brand.pinkText))
                }
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(sensor.connection.label)
                        .font(.outfit(15, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(Brand.ink)
                    Text(statusLine(sensor: sensor, fresh: fresh, now: context.date))
                        .font(.brandCaption)
                        .foregroundStyle(Brand.ink2)
                }
                Spacer(minLength: 0)
                if let bpm = sensor.latest?.bpm, fresh {
                    HStack(spacing: 5) {
                        Image(systemName: "heart.fill")
                            .foregroundStyle(Brand.pinkDeep)
                            .symbolEffect(.pulse, options: .repeating)
                        Text("\(bpm)")
                            .font(.outfit(22, .bold, relativeTo: .title3).monospacedDigit())
                            .foregroundStyle(Brand.ink)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Brand.panelPink, in: Capsule())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Tętno \(bpm) uderzeń na minutę")
                }
            }
            .padding(12)
            .brandCard(Brand.surface, radius: 22)
        }
    }

    private func statusLine(sensor: SensorHub, fresh: Bool, now: Date) -> String {
        if fresh {
            var parts = ["Odbieram tętno"]
            if let rr = sensor.latest?.rrRaw, !rr.isEmpty { parts.append("odstępy RR ✓") }
            if let battery = sensor.battery { parts.append("bateria \(battery)%") }
            return parts.joined(separator: " · ")
        }
        if let last = sensor.latest {
            return "Brak danych od \(PL.int(now.timeIntervalSince(last.t))) s"
        }
        return sensor.connection.isLinked ? "Czekam na tętno…" : "Połącz opaskę w karcie Opaska"
    }
}

struct MetricTile: View {
    var title: String
    var value: String
    var unit: String = ""
    var tint: Color = Brand.ink
    var background: Color = Brand.surfaceSoft

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.outfit(13, .medium, relativeTo: .caption))
                .foregroundStyle(Brand.ink2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.outfit(24, .semibold, relativeTo: .title2).monospacedDigit())
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.brandCaption)
                        .foregroundStyle(Brand.ink2)
                        .lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .background(background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct HeartRateChart: View {
    var points: [TimePoint]
    var maxHR: Int?

    var body: some View {
        Chart(points) { point in
            AreaMark(x: .value("Czas", point.t), yStart: .value("Tętno", yDomain.lowerBound), yEnd: .value("Tętno", point.v))
                .interpolationMethod(.monotone)
                .foregroundStyle(LinearGradient(colors: [Brand.pinkDeep.opacity(0.22), Brand.pinkDeep.opacity(0)], startPoint: .top, endPoint: .bottom))
            LineMark(x: .value("Czas", point.t), y: .value("Tętno", point.v))
                .interpolationMethod(.monotone)
                .foregroundStyle(Brand.pinkDeep)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        .chartYScale(domain: yDomain)
        .chartXAxis { BrandAxis.time() }
        .chartYAxis { BrandAxis.values() }
        .chartYAxisLabel { Text("ud./min").font(.brandCaption).foregroundStyle(Brand.ink2) }
        .frame(height: 180)
        // Axis labels have a fixed amount of room.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private var yDomain: ClosedRange<Double> {
        let values = points.map(\.v)
        let low = (values.min() ?? 40) - 5
        let high = (values.max() ?? 180) + 5
        return max(30, low)...max(low + 10, high)
    }
}

/// Axis marks in Outfit and brand colours.
enum BrandAxis {
    static func time(onDark: Bool = false, hours: Int = 2) -> some AxisContent {
        AxisMarks(values: .stride(by: .hour, count: hours)) { _ in
            AxisGridLine().foregroundStyle(onDark ? Color.white.opacity(0.12) : Brand.line)
            AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                .font(.outfit(11, .medium, relativeTo: .caption2))
                .foregroundStyle(onDark ? Brand.nightText2 : Brand.ink2)
        }
    }

    static func values(onDark: Bool = false) -> some AxisContent {
        AxisMarks { _ in
            AxisGridLine().foregroundStyle(onDark ? Color.white.opacity(0.12) : Brand.line)
            AxisValueLabel()
                .font(.outfit(11, .medium, relativeTo: .caption2))
                .foregroundStyle(onDark ? Brand.nightText2 : Brand.ink2)
        }
    }
}

/// Hypnogram: awake, asleep and no data over the night.
struct SleepTimelineChart: View {
    var segments: [SleepSegment]
    var onDark = false
    var height: CGFloat = 120

    static let awake = "Czuwanie"
    static let asleep = "Sen"
    static let noData = "Brak danych"

    var body: some View {
        Chart(segments) { segment in
            RectangleMark(
                xStart: .value("Początek", segment.start),
                xEnd: .value("Koniec", segment.end),
                y: .value("Stan", label(segment.state)),
                height: .ratio(0.72)
            )
            .foregroundStyle(Palette.color(for: segment.state, onDark: onDark))
            .cornerRadius(3)
        }
        .chartYScale(domain: [Self.awake, Self.asleep, Self.noData])
        .chartXAxis { BrandAxis.time(onDark: onDark, hours: hourStride) }
        .chartYAxis {
            AxisMarks { _ in
                AxisValueLabel()
                    .font(.outfit(11, .medium, relativeTo: .caption2))
                    .foregroundStyle(onDark ? Brand.nightText2 : Brand.ink2)
            }
        }
        .frame(height: height)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var hourStride: Int {
        guard let first = segments.first?.start, let last = segments.last?.end else { return 2 }
        return last.timeIntervalSince(first) > 10 * 3600 ? 3 : 2
    }

    private func label(_ state: SleepState) -> String {
        switch state {
        case .asleep: return Self.asleep
        case .awake: return Self.awake
        case .unknown: return Self.noData
        }
    }

    private var accessibilitySummary: String {
        let awake = segments.filter { $0.state == .awake }
        let minutes = awake.reduce(0) { $0 + $1.minutes }
        return "Przebieg nocy. \(PL.count(awake.count, "przebudzenie", "przebudzenia", "przebudzeń")), razem \(PL.spokenDuration(minutes)) czuwania."
    }
}

struct ZoneBars: View {
    var seconds: [Double]
    var maxHR: Int

    var body: some View {
        let total = max(seconds.reduce(0, +), 1)
        let zones = HRZones(maxHR: maxHR)
        VStack(spacing: 10) {
            ForEach((1..<seconds.count).reversed(), id: \.self) { zone in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(HRZones.names[zone]).font(.outfit(13, .medium, relativeTo: .caption))
                        Spacer()
                        Text(Format.duration(seconds[zone]))
                            .font(.outfit(13, .semibold, relativeTo: .caption).monospacedDigit())
                    }
                    .foregroundStyle(Brand.ink)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Brand.surfaceSoft)
                            Capsule()
                                .fill(Palette.zones[zone])
                                .frame(width: seconds[zone] > 0 ? max(8, geo.size.width * seconds[zone] / total) : 0)
                        }
                    }
                    .frame(height: 10)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(HRZones.names[zone]), \(zones.range(of: zone).lowerBound)–\(zones.range(of: zone).upperBound) uderzeń na minutę: \(Format.duration(seconds[zone]))")
            }
        }
    }
}

/// Small coloured square for a heart-rate zone.
struct ZoneSwatch: View {
    var zone: Int

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(Palette.zones[min(max(zone, 0), Palette.zones.count - 1)])
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
    }
}
