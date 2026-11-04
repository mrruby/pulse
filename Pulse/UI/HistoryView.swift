import Charts
import MapKit
import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            List {
                ScreenHeader(eyebrow: "Historia", lead: "Biegi i", accent: "noce")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                if model.sessions.isEmpty {
                    emptyState
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                }
                ForEach(model.sessions) { meta in
                    ZStack {
                        NavigationLink(value: meta.id) { EmptyView() }.opacity(0)
                        SessionRow(meta: meta)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                }
                .onDelete { offsets in
                    for index in offsets { model.delete(model.sessions[index]) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .brandScreen()
            .navigationTitle("Historia")
            .navigationDestination(for: String.self) { SessionDetailView(sessionID: $0) }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Kapibara(mood: .chill).frame(width: 170)
            Text("Tu jeszcze pusto")
                .font(.brandTitle3)
            Text("Biegi i noce pojawią się tutaj, gdy je nagrasz. Barbara czeka z pomarańczą na głowie.")
                .font(.brandSubheadline)
                .foregroundStyle(Brand.ink2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Brand.ink)
        .frame(maxWidth: .infinity)
        .padding(24)
        .brandCard()
    }
}

struct SessionRow: View {
    var meta: SessionMeta

    var body: some View {
        HStack(spacing: 14) {
            if meta.kind == .run {
                IconSquare(systemName: "figure.run", tint: Brand.pinkText, background: Brand.panelPink, size: 46)
            } else {
                IconSquare(systemName: "moon.zzz.fill", tint: Brand.purpleText, background: Brand.panelLilac, size: 46)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(PL.shortDateTime(meta.start))
                    .font(.brandHeadline)
                    .foregroundStyle(Brand.ink)
                Text(detail)
                    .font(.brandSubheadline)
                    .foregroundStyle(Brand.ink2)
                if meta.isDemo || meta.savedToHealth {
                    HStack(spacing: 6) {
                        if meta.isDemo { Chip(text: "demo") }
                        if meta.savedToHealth {
                            Label("Zdrowie", systemImage: "heart.fill")
                                .labelStyle(.titleAndIcon)
                                .font(.outfit(11, .semibold, relativeTo: .caption2))
                                .foregroundStyle(Brand.pinkText)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Brand.ink2)
                .accessibilityHidden(true)
        }
        .padding(14)
        .brandCard(Brand.surface, radius: 22)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        if let run = meta.runSummary {
            return "\(PL.km(run.meters)) km · \(Format.duration(run.movingSeconds)) · \(run.averageHR.map { "\(PL.int($0)) ud./min" } ?? "bez tętna")"
        }
        if let sleep = meta.sleepSummary {
            return "\(PL.hoursMinutes(sleep.asleepMinutes)) snu · HRV \(sleep.rmssd.map { "\(PL.int($0)) ms" } ?? "–")"
        }
        return "Jeszcze nieprzeanalizowane"
    }
}

struct SessionDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var sessionID: String
    /// Right after a run is saved: Barbara celebrates.
    var celebrate = false
    @State private var confirmDelete = false
    @State private var saving = false
    @State private var gpxURL: URL?

    var body: some View {
        Group {
            if let meta = model.sessions.first(where: { $0.id == sessionID }) {
                ScrollView {
                    VStack(spacing: 18) {
                        if let run = meta.runSummary {
                            RunDetail(summary: run, celebrate: celebrate)
                        } else if let sleep = meta.sleepSummary {
                            SleepDetail(
                                meta: meta,
                                summary: sleep,
                                readiness: model.readiness(for: meta),
                                illness: !meta.isDemo && meta.id == model.sleepSessions.first?.id && (model.illnessFlag?.isRaised ?? false)
                            )
                        }
                        actions(meta)
                    }
                    .padding(16)
                }
                .background(Brand.background.ignoresSafeArea())
                .task(id: meta.runSummary?.meters) {
                    if meta.kind == .run { gpxURL = model.gpxURL(for: meta) }
                }
                .navigationTitle(meta.kind == .run ? "Bieg" : "Noc")
                .navigationBarTitleDisplayMode(.inline)
                .confirmationDialog("Usunąć ten zapis?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Usuń", role: .destructive) {
                        model.delete(meta)
                        dismiss()
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Kapibara(mood: .chill).frame(width: 150)
                    Text("Nie ma już tego zapisu").font(.brandTitle3).foregroundStyle(Brand.ink)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Brand.background.ignoresSafeArea())
            }
        }
    }

    @ViewBuilder
    private func actions(_ meta: SessionMeta) -> some View {
        Card(title: PL.longDateTime(meta.start), eyebrow: "Zapis") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Czujnik: \(meta.deviceName ?? "nieznany") · jednostka RR: \(meta.rrUnit.label) · rozłączenia: \(meta.disconnects)")
                    .font(.brandCaption)
                    .foregroundStyle(Brand.ink2)
                if meta.savedToHealth {
                    Label("Zapisano w aplikacji Zdrowie", systemImage: "checkmark.circle.fill")
                        .font(.outfit(15, .medium, relativeTo: .subheadline))
                        .foregroundStyle(Brand.purpleText)
                } else if !meta.isDemo {
                    actionButton(saving ? "Zapisuję…" : "Zapisz w aplikacji Zdrowie", systemImage: "heart.text.square") {
                        saving = true
                        Task {
                            await model.saveToHealth(meta)
                            saving = false
                        }
                    }
                    .disabled(saving)
                }
                if meta.kind == .run && !meta.isDemo {
                    StravaRunStatus(meta: meta)
                }
                if meta.kind == .run, let gpx = gpxURL {
                    ShareLink(item: gpx) { actionLabel("Udostępnij GPX (dla Stravy)", systemImage: "square.and.arrow.up") }
                }
                ShareLink(item: model.csvURL(for: meta)) { actionLabel("Udostępnij surowe tętno (CSV)", systemImage: "tablecells") }
                actionButton("Przelicz z obecnymi ustawieniami", systemImage: "arrow.clockwise") { model.reanalyze(meta) }
                Button(role: .destructive) { confirmDelete = true } label: {
                    actionLabel("Usuń", systemImage: "trash", destructive: true)
                }
            }
        }
    }

    private func actionButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { actionLabel(title, systemImage: systemImage) }
    }

    private func actionLabel(_ title: String, systemImage: String, destructive: Bool = false) -> some View {
        HStack(spacing: 12) {
            IconSquare(
                systemName: systemImage,
                tint: destructive ? Brand.pinkText : Brand.purpleText,
                background: destructive ? Brand.panelPink : Brand.panelLilac,
                size: 32
            )
            Text(title)
                .font(.outfit(15, .medium, relativeTo: .subheadline))
                .foregroundStyle(destructive ? Brand.pinkText : Brand.ink)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

struct RunDetail: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var summary: RunSummary
    var celebrate = false

    /// An adult capybara is about 1.2 m long, nose to tail.
    static let capybaraLength = 1.2

    var body: some View {
        VStack(spacing: 18) {
            celebration
            if summary.track.count >= 2 {
                Map {
                    MapPolyline(coordinates: summary.track.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
                        .stroke(Brand.pinkDeep, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                }
                .frame(height: 240)
                .clipShape(RoundedRectangle(cornerRadius: Brand.cardRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Brand.cardRadius, style: .continuous).strokeBorder(Brand.line, lineWidth: 1))
            }
            LazyVGrid(columns: typeSize.tileColumns(), spacing: 12) {
                MetricTile(title: "Dystans", value: PL.km(summary.meters), unit: "km")
                MetricTile(title: "Czas ruchu", value: Format.duration(summary.movingSeconds))
                MetricTile(title: "Średnie tempo", value: Format.pace(summary.averagePace), unit: "/km")
                MetricTile(title: "Tętno śr. · maks.", value: summary.averageHR.map { PL.int($0) } ?? "–", unit: summary.maxHR.map { "· \($0) ud./min" } ?? "")
                MetricTile(title: "Obciążenie (TRIMP)", value: PL.int(summary.trimp))
                MetricTile(title: "Przewyższenia", value: PL.int(summary.elevationGain), unit: "m")
            }
            if !summary.hrSeries.isEmpty {
                Card(title: "Tętno") { HeartRateChart(points: summary.hrSeries, maxHR: summary.maxHRUsed) }
            }
            Card(title: "Czas w strefach") {
                ZoneBars(seconds: summary.zoneSeconds, maxHR: summary.maxHRUsed)
                Text("Tętno maks. \(summary.maxHRUsed), spoczynkowe \(summary.restingHRUsed)")
                    .font(.brandCaption)
                    .foregroundStyle(Brand.ink2)
            }
            if !summary.splits.isEmpty {
                Card(title: "Odcinki") {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                        GridRow {
                            Text("km")
                            Text("Tempo")
                            Text("Czas")
                            Text("Tętno")
                        }
                        .font(.outfit(13, .semibold, relativeTo: .caption))
                        .foregroundStyle(Brand.ink2)
                        ForEach(summary.splits) { split in
                            GridRow {
                                Text(split.meters >= 999 ? "\(split.index)" : PL.decimal(split.meters / 1000, 2))
                                Text(Format.pace(split.pace))
                                Text(Format.duration(split.seconds))
                                Text(split.averageHR.map { PL.int($0) } ?? "–")
                            }
                            .monospacedDigit()
                        }
                    }
                    .font(.brandSubheadline)
                }
            }
        }
    }

    private var capybaras: Int { Int((summary.meters / Self.capybaraLength).rounded()) }

    private var celebration: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Eyebrow(celebrate ? "Brawo!" : "Bieg")
                if summary.meters >= 50 {
                    BrandHeading(lead: "Przebiegłaś", accent: "\(PL.km(summary.meters)) km", size: 26)
                } else {
                    BrandHeading(lead: "Bieg", accent: "zapisany", size: 26)
                }
                if capybaras >= 2 {
                    Text("Gdyby ustawić kapibary gęsiego, ten dystans to \(PL.count(capybaras, "kapibara", "kapibary", "kapibar")).")
                        .font(.brandSubheadline)
                        .foregroundStyle(Brand.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Dorosła kapibara ma około \(PL.decimal(Self.capybaraLength)) m.")
                        .font(.brandCaption)
                        .foregroundStyle(Brand.ink2)
                }
            }
            Spacer(minLength: 0)
            Kapibara(mood: .proud).frame(width: 118)
        }
        .padding(18)
        .background(Brand.softGradient, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Brand.line, lineWidth: 1))
    }
}

struct SleepDetail: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var meta: SessionMeta
    var summary: SleepSummary
    var readiness: Readiness
    var illness = false

    var body: some View {
        VStack(spacing: 18) {
            NightHeroCard(meta: meta, summary: summary, readiness: readiness, lead: "Twoja", illness: illness)
            if readiness.score != nil {
                Card(title: "Względem Twojej normy", eyebrow: "Gotowość \(readiness.score ?? 0)") {
                    Text(readinessText)
                        .font(.brandSubheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            LazyVGrid(columns: typeSize.tileColumns(), spacing: 12) {
                MetricTile(title: "W łóżku", value: PL.hoursMinutes(summary.inBedMinutes))
                MetricTile(title: "Wydajność snu", value: summary.efficiency.map { PL.percent($0) } ?? "–")
                MetricTile(title: "Zasypianie", value: summary.latencyMinutes.map { PL.int($0) } ?? "–", unit: "min")
                MetricTile(title: "Czuwanie po zaśnięciu", value: PL.int(summary.awakeAfterOnsetMinutes), unit: "min · \(summary.awakenings)×")
                MetricTile(title: "Średnie tętno we śnie", value: summary.averageSleepingHR.map { PL.int($0) } ?? "–", unit: "ud./min")
                MetricTile(title: "HRV (SDNN)", value: summary.sdnn.map { PL.int($0) } ?? "–", unit: "ms")
                MetricTile(title: "Pokrycie danych", value: PL.percent(summary.coverage))
            }
            if !summary.hrPerMinute.isEmpty {
                Card(title: "Tętno w nocy") { HeartRateChart(points: summary.hrPerMinute, maxHR: nil) }
            }
            if !summary.hrvWindows.isEmpty {
                Card(title: "HRV w nocy", eyebrow: "RMSSD co 5 minut") {
                    Chart(summary.hrvWindows) { point in
                        BarMark(x: .value("Czas", point.t), y: .value("RMSSD", point.v), width: 3)
                            .foregroundStyle(Brand.purple)
                            .cornerRadius(1.5)
                    }
                    .chartXAxis { BrandAxis.time() }
                    .chartYAxis { BrandAxis.values() }
                    .chartYAxisLabel { Text("ms").font(.brandCaption).foregroundStyle(Brand.ink2) }
                    .frame(height: 150)
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                }
            }
            Text(summary.source == "band"
                 ? "Noc nagrała opaska. Sen i czuwanie liczą się z ruchu nadgarstka i tętna (metody van Heesa i Webstera), bez faz snu. Najpewniejsze są HRV, najniższe tętno i oddech. Temperatura skóry ma sens dopiero w porównaniu z Twoimi innymi nocami."
                 : "Sen i czuwanie liczą się tu tylko z tętna, więc spokojne leżenie bez snu może zostać policzone jako sen. Faz snu nie ma. Najpewniejsze są HRV i najniższe tętno.")
                .font(.brandCaption)
                .foregroundStyle(Brand.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var readinessText: String {
        var parts: [String] = []
        if let hrv = readiness.hrvVsBaseline { parts.append("HRV \(PL.signed(hrv * 100, 0))%") }
        if let rhr = readiness.restingHRVsBaseline { parts.append("tętno spoczynkowe \(PL.signed(rhr)) ud./min") }
        if let resp = readiness.respiratoryRateVsBaseline { parts.append("oddech \(PL.signed(resp))/min") }
        if let temp = readiness.skinTempDeviation { parts.append("temperatura skóry \(PL.signed(temp)) °C") }
        return parts.joined(separator: " · ")
    }
}
