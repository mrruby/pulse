import SwiftUI

struct SleepView: View {
    @Environment(AppModel.self) private var model
    @State private var finished: SessionMeta?
    @State private var confirmStop = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    ScreenHeader(eyebrow: "Sen", lead: "Twój", accent: "sen")
                    SensorBadge()
                    if model.sleep.isRecording {
                        recording
                    } else {
                        idle
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .brandScreen()
            .navigationTitle("Sen")
            .navigationDestination(for: String.self) { SessionDetailView(sessionID: $0) }
            .sheet(item: $finished) { meta in
                NavigationStack {
                    SessionDetailView(sessionID: meta.id)
                        .toolbar { Button("Gotowe") { finished = nil } }
                }
            }
            .confirmationDialog("Zakończyć nagrywanie snu?", isPresented: $confirmStop, titleVisibility: .visible) {
                Button("Zakończ i przeanalizuj") { finished = model.stopSleep() }
                Button("Odrzuć tę noc", role: .destructive) { model.sleep.discard() }
                Button("Nagrywaj dalej", role: .cancel) {}
            }
        }
    }

    // MARK: - Idle

    /// The WHOOP band records nights on its own. Also true while it's out of range, once it has sent history.
    private var usesBand: Bool {
        model.sensor.whoopPhase != nil || (!model.settings.demoMode && model.sensor.bandStoredRecords > 0)
    }

    private var lastNight: SessionMeta? { model.sleepSessions.first }

    private var lastNightIsToday: Bool {
        lastNight.map { Calendar.current.isDateInToday($0.end ?? $0.start) } ?? false
    }

    private var idle: some View {
        VStack(spacing: 18) {
            if model.sensor.history.running {
                StatusPill(text: "Barbara pobiera Twoją noc z opaski…", detail: downloadDetail)
            }
            if let flag = model.illnessFlag, flag.isRaised {
                Card(title: "Spokojniejszy dzień", eyebrow: "Barbara proponuje", background: Brand.panelYellow) {
                    Text("Dwie ostatnie noce różnią się od Twoich zwykłych: \(flag.signals.map(\.label).sorted().joined(separator: ", ")). Tak bywa po ciężkim tygodniu albo przed przeziębieniem. Dziś lepiej zwolnić i położyć się wcześniej.")
                        .font(.brandSubheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if usesBand && !lastNightIsToday && !model.sensor.history.running {
                noNightYet
            }
            if let last = lastNight, let summary = last.sleepSummary {
                NavigationLink(value: last.id) {
                    NightHeroCard(
                        meta: last,
                        summary: summary,
                        readiness: model.readiness(for: last),
                        lead: lastNightIsToday ? "Ostatnia" : "Poprzednia",
                        illness: !last.isDemo && (model.illnessFlag?.isRaised ?? false),
                        showsLink: true
                    )
                }
                .buttonStyle(.plain)
            } else {
                firstNight
            }
            if usesBand {
                manualSection
            } else {
                manualFlow
            }
        }
    }

    private var downloadDetail: String? {
        let seconds = model.sensor.history.recordsThisRound
        guard seconds > 0 else { return nil }
        return "Pobrano \(PL.hoursMinutes(Double(seconds) / 60)) zapisu"
    }

    private var noNightYet: some View {
        Card(title: "Dzisiejszej nocy jeszcze tu nie ma", eyebrow: "Opaska nagrała ją sama", background: Brand.panelLilac) {
            Text("Noc pojawi się około kwadransa po tym, jak wstaniesz, gdy otworzysz aplikację z opaską w pobliżu. Możesz też pobrać ją od razu.")
                .font(.brandSubheadline)
                .fixedSize(horizontal: false, vertical: true)
            Button { model.sensor.syncBandHistory() } label: {
                Label("Pobierz noc z opaski", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.pill(.secondary, fill: false))
            .disabled(model.sensor.history.running || model.sensor.whoopPhase != .ready)
            if model.sensor.whoopPhase != .ready {
                Text("Opaska nie jest teraz połączona. Załóż ją i zostań z telefonem w pobliżu.")
                    .font(.brandCaption)
                    .foregroundStyle(Brand.ink2)
            }
        }
    }

    private var firstNight: some View {
        Card {
            HStack(alignment: .center, spacing: 14) {
                Kapibara(mood: .sleepy).frame(width: 110)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Tu pojawi się Twoja pierwsza noc")
                        .font(.brandHeadline)
                    Text(usesBand
                         ? "Opaska nagra ją sama. Rano otwórz aplikację z opaską w pobliżu."
                         : "Wieczorem dotknij Zacznij nagrywać sen, a rano Zakończ.")
                        .font(.brandSubheadline)
                        .foregroundStyle(Brand.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// With the WHOOP band, manual recording is only a fallback for other sensors.
    private var manualSection: some View {
        Card(eyebrow: "Nagrywanie ręczne") {
            Text("Opaska nagrywa noce sama, nic nie musisz włączać. Ręczne nagrywanie przyda się z innym czujnikiem tętna.")
                .font(.brandFootnote)
                .foregroundStyle(Brand.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Button { model.sleep.start() } label: {
                Label("Nagrywaj noc ręcznie", systemImage: "record.circle")
            }
            .buttonStyle(.pill(.soft, fill: false))
            .disabled(model.run.isActive)
            runInProgressNote
        }
    }

    private var manualFlow: some View {
        VStack(spacing: 18) {
            Button { model.sleep.start() } label: {
                Label("Zacznij nagrywać sen", systemImage: "moon.zzz.fill")
            }
            .buttonStyle(.pill(.primary, large: true))
            .disabled(model.run.isActive)
            runInProgressNote
            Card(title: "Żeby noc dobrze się nagrała") {
                VStack(alignment: .leading, spacing: 10) {
                    IconRow(systemName: "battery.100.bolt", text: "Połóż telefon na ładowarce, kilka metrów od łóżka.")
                    IconRow(systemName: "hand.raised", text: "Nie zamykaj aplikacji w przełączniku aplikacji. Zablokowany telefon nie przeszkadza.", tint: Brand.pinkText, background: Brand.panelPink)
                    IconRow(systemName: "applewatch", text: "Załóż opaskę dość ciasno, na szerokość palca nad kością nadgarstka.", tint: Brand.orangeText, background: Brand.panelYellow)
                    IconRow(systemName: "sunrise", text: "Rano dotknij Zakończ. Sen liczy się z tętna.")
                }
            }
        }
    }

    @ViewBuilder
    private var runInProgressNote: some View {
        if model.run.isActive {
            Text("Trwa bieg. Zakończ go, zanim zaczniesz nagrywać sen.")
                .font(.brandFootnote)
                .foregroundStyle(Brand.ink2)
        }
    }

    // MARK: - Recording

    private var recording: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let sleep = model.sleep
            let start = sleep.meta?.start ?? context.date
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    Kapibara(mood: .sleepy).frame(width: 150)
                    Eyebrow("Nagrywanie od \(PL.time(start))")
                    Text(Format.duration(context.date.timeIntervalSince(start)))
                        .font(.outfit(56, .bold, relativeTo: .largeTitle).monospacedDigit())
                        .foregroundStyle(Brand.ink)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Brand.softGradient, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                TileRow {
                    MetricTile(title: "Tętno", value: sleep.lastSample.map { "\($0.bpm)" } ?? "–", unit: "ud./min")
                    MetricTile(title: "Pokrycie danych", value: PL.percent(sleep.coverage(now: context.date)))
                }
                .fixedSize(horizontal: false, vertical: true)
                TileRow {
                    MetricTile(title: "Zapisane uderzenia", value: PL.int(sleep.beatCount))
                    MetricTile(title: "Rozłączenia", value: "\(sleep.meta?.disconnects ?? 0)")
                }
                .fixedSize(horizontal: false, vertical: true)
                Button { confirmStop = true } label: {
                    Label("Zakończ i przeanalizuj", systemImage: "sun.max.fill")
                }
                .buttonStyle(.pill(.primary, large: true))
                Text("Dobranoc. Możesz już zablokować telefon.")
                    .font(.brandFootnote)
                    .foregroundStyle(Brand.ink2)
            }
        }
    }
}

// MARK: - Last night

/// The night at a glance on a dark "night sky" card: duration, sleep times, hypnogram, vitals and readiness.
struct NightHeroCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var meta: SessionMeta
    var summary: SleepSummary
    var readiness: Readiness
    var lead: String = "Ostatnia"
    var illness = false
    var showsLink = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if let onset = summary.sleepOnset, let wake = summary.finalWake {
                Text("Zasnęłaś \(PL.time(onset)) · wstałaś \(PL.time(wake))")
                    .font(.outfit(16, .medium, relativeTo: .callout))
                    .foregroundStyle(Brand.nightText)
            } else {
                Text("Nagranie \(PL.time(summary.inBedStart))–\(PL.time(summary.inBedEnd))")
                    .font(.outfit(16, .medium, relativeTo: .callout))
                    .foregroundStyle(Brand.nightText)
            }
            if !summary.segments.isEmpty {
                SleepTimelineChart(segments: summary.segments, onDark: true, height: 104)
            }
            if !tiles.isEmpty {
                LazyVGrid(columns: typeSize.tileColumns(spacing: 10), spacing: 10) {
                    ForEach(tiles) { NightTile(data: $0) }
                }
            }
            readinessRow
            if meta.isDemo || showsLink {
                HStack {
                    if meta.isDemo { Chip(text: "Dane demo") }
                    Spacer()
                    if showsLink {
                        HStack(spacing: 4) {
                            Text("Szczegóły nocy")
                            Image(systemName: "chevron.right")
                        }
                        .font(.outfit(15, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(Brand.pink)
                    }
                }
            }
        }
        .padding(20)
        .background(Brand.nightGradient, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .shadow(color: Color(hex: 0x6B3FD1).opacity(0.28), radius: 20, y: 10)
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow(PL.nightTitle(start: meta.start, end: meta.end ?? summary.inBedEnd), color: Brand.pink)
            BrandHeading(lead: lead, accent: "noc", size: 30, color: Brand.nightText, accentColor: Brand.orange)
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(alignment: .bottom, spacing: 8))
            layout {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Spałaś")
                        .font(.outfit(15, .medium, relativeTo: .subheadline))
                        .foregroundStyle(Brand.nightText2)
                    duration
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Kapibara(mood: .sleepy, onDark: true)
                    .frame(width: 112)
            }
            .padding(.top, 2)
        }
    }

    private var duration: some View {
        let total = Int(summary.asleepMinutes.rounded())
        let hours = total / 60, minutes = total % 60
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            if hours > 0 {
                Text("\(hours)").font(.outfit(56, .bold, relativeTo: .largeTitle)).foregroundStyle(Brand.orange)
                Text("godz.").font(.outfit(20, .semibold, relativeTo: .title3)).foregroundStyle(Brand.nightText)
            }
            Text("\(minutes)").font(.outfit(56, .bold, relativeTo: .largeTitle)).foregroundStyle(Brand.orange)
            Text("min").font(.outfit(20, .semibold, relativeTo: .title3)).foregroundStyle(Brand.nightText)
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        // Already 56 pt; growing further only squeezes the digits unevenly.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PL.spokenDuration(summary.asleepMinutes))
    }

    private var tiles: [NightTile.Data] {
        var tiles: [NightTile.Data] = []
        if let lowest = summary.lowestHR {
            tiles.append(.init(title: "Tętno we śnie", icon: "heart.fill", value: PL.int(lowest), unit: "ud./min",
                               caption: summary.averageSleepingHR.map { "najniższe, średnio \(PL.int($0))" } ?? "najniższe"))
        } else if let average = summary.averageSleepingHR {
            tiles.append(.init(title: "Tętno we śnie", icon: "heart.fill", value: PL.int(average), unit: "ud./min", caption: "średnie"))
        }
        if let rmssd = summary.rmssd {
            tiles.append(.init(title: "HRV", icon: "waveform.path.ecg", value: PL.int(rmssd), unit: "ms",
                               caption: readiness.hrvVsBaseline.map { "\(PL.signed($0 * 100, 0))% od Twojej normy" } ?? "RMSSD"))
        }
        if let breathing = summary.respiratoryRate {
            tiles.append(.init(title: "Oddech", icon: "wind", value: PL.decimal(breathing), unit: "oddechy/min",
                               caption: readiness.respiratoryRateVsBaseline.map { "\(PL.signed($0)) od Twojej normy" }))
        }
        if let skin = summary.skinTempC {
            tiles.append(.init(title: "Temperatura skóry", icon: "thermometer.medium", value: PL.decimal(skin), unit: "°C",
                               caption: readiness.skinTempDeviation.map { "\(PL.signed($0)) °C od Twojej normy" }))
        }
        if let spo2 = summary.spo2 {
            tiles.append(.init(title: "Saturacja (SpO₂)", icon: "drop.fill", value: PL.int(spo2), unit: "%", caption: "pomiar eksperymentalny"))
        }
        return tiles
    }

    private var mood: Kapibara.Mood { .forReadiness(readiness.score, illness: illness) }

    private var readinessRow: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
        return layout {
            ReadinessRing(readiness: readiness, onDark: true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Kapibara(mood: mood, onDark: true).frame(width: 54)
                    Text(moodTitle)
                        .font(.outfit(15, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(Brand.pink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(moodLine)
                    .font(.outfit(14, .regular, relativeTo: .subheadline))
                    .foregroundStyle(Brand.nightText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var moodTitle: String {
        if illness { return "Dzień pod kocykiem" }
        guard let score = readiness.score else { return "Barbara poznaje Twój sen" }
        return score >= 67 ? "Barbara jest dumna" : (score >= 34 ? "Dzień w trybie kapibary" : "Dzień pod kocykiem")
    }

    private var moodLine: String {
        if illness { return "Kilka nocnych pomiarów odbiega od Twojej normy. Barbara proponuje spokojny dzień." }
        guard let score = readiness.score else {
            let missing = Readiness.minimumNights - readiness.baselineNights
            guard missing > 0 else { return "Tej nocy zabrakło danych, żeby policzyć gotowość." }
            let words = [1: "jednej", 2: "dwóch", 3: "trzech"]
            return "Gotowość pokaże po \(Readiness.minimumNights) nocach. Brakuje jeszcze \(words[missing] ?? "\(missing)") nocy, potem już codziennie."
        }
        if score >= 67 { return "Organizm dobrze odpoczął. Dziś możesz mocniej potrenować." }
        if score >= 34 { return "Lekki bieg albo spacer będzie dziś w sam raz." }
        return "Organizm prosi o odpoczynek. Mocny trening lepiej przełożyć na jutro."
    }
}

struct NightTile: View {
    struct Data: Identifiable {
        var title: String
        var icon: String
        var value: String
        var unit: String
        var caption: String?
        var id: String { title }
    }

    var data: Data

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: data.icon)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Brand.orange)
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
                Text(PL.subscripts(data.title, size: 13, weight: .medium, relativeTo: .caption))
                    .foregroundStyle(Brand.nightText2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(data.value)
                    .font(.outfit(24, .semibold, relativeTo: .title2).monospacedDigit())
                    .foregroundStyle(Brand.nightText)
                Text(data.unit)
                    .font(.outfit(12, .medium, relativeTo: .caption))
                    .foregroundStyle(Brand.nightText2)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            if let caption = data.caption {
                Text(caption)
                    .font(.outfit(11, .regular, relativeTo: .caption2))
                    .foregroundStyle(Brand.nightText2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct ReadinessRing: View {
    var readiness: Readiness
    var onDark = false

    var body: some View {
        ZStack {
            Circle().stroke(onDark ? Color.white.opacity(0.14) : Brand.surfaceSoft, lineWidth: 9)
            if let score = readiness.score {
                Circle()
                    .trim(from: 0, to: Double(score) / 100)
                    .stroke(Palette.readiness(score, onDark: onDark), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text("\(score)").font(.outfit(24, .bold, relativeTo: .title2).monospacedDigit())
                    Text("gotowość").font(.outfit(10, .medium, relativeTo: .caption2)).foregroundStyle(secondary)
                }
            } else {
                VStack(spacing: 0) {
                    Text("\(readiness.baselineNights)/\(Readiness.minimumNights)").font(.outfit(18, .semibold, relativeTo: .headline).monospacedDigit())
                    Text("nocy").font(.outfit(10, .medium, relativeTo: .caption2)).foregroundStyle(secondary)
                }
            }
        }
        .foregroundStyle(onDark ? Brand.nightText : Brand.ink)
        .frame(width: 78, height: 78)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(readiness.score.map { "Gotowość \($0) na 100" }
            ?? "Gotowość po \(Readiness.minimumNights) nocach, zebrano \(readiness.baselineNights)")
    }

    private var secondary: Color { onDark ? Brand.nightText2 : Brand.ink2 }
}

extension PL {
    private static let fromDay = ["niedzieli", "poniedziałku", "wtorku", "środy", "czwartku", "piątku", "soboty"]
    private static let toDay = ["niedzielę", "poniedziałek", "wtorek", "środę", "czwartek", "piątek", "sobotę"]

    /// "z poniedziałku na wtorek", or "wtorek, 3 listopada" for a night that started after midnight.
    static func nightTitle(start: Date, end: Date) -> String {
        let calendar = Calendar.current
        guard !calendar.isDate(start, inSameDayAs: end) else { return dayTitle(end) }
        let from = calendar.component(.weekday, from: start) - 1
        let to = calendar.component(.weekday, from: end) - 1
        return "z \(fromDay[from]) na \(toDay[to])"
    }
}
