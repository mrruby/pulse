import SwiftUI

struct DeviceView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        let sensor = model.sensor

        NavigationStack {
            Form {
                Section {
                    ScreenHeader(eyebrow: "Opaska", lead: "Twoja", accent: "opaska") {
                        Kapibara(mood: .chill).frame(width: 92)
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 4))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    SensorBadge()
                        .padding(.vertical, 4)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                if !settings.demoMode {
                    Section {
                        if settings.deviceID != nil {
                            Button("Połącz ponownie") { sensor.reconnect() }
                            Button("Zapomnij tę opaskę", role: .destructive) { sensor.forgetDevice() }
                        }
                        Button(sensor.isScanning ? "Przestań szukać" : "Szukaj opasek") {
                            sensor.isScanning ? sensor.stopScan() : sensor.startScan()
                        }
                        ForEach(sensor.devices) { device in
                            Button { sensor.choose(device) } label: { DeviceRow(device: device, selected: device.id == settings.deviceID) }
                        }
                    } header: {
                        SectionEyebrow("Opaska")
                    } footer: {
                        Text("Opaski WHOOP nie zawsze pokazują się w zwykłym wyszukiwaniu czujników tętna, dlatego lista zawiera każde urządzenie z nazwą. WHOOP jest na górze.")
                    }
                    .listRowBackground(Brand.surface)
                    BandLinkSection()
                }

                Section {
                    LabeledContent("Odebrane pakiety", value: PL.int(sensor.packetCount))
                    LabeledContent("Pakiety z odstępami RR", value: sensor.packetCount > 0 ? PL.percent(Double(sensor.rrPacketCount) / Double(sensor.packetCount)) : "–")
                    if let latest = sensor.latest {
                        LabeledContent("Kontakt ze skórą", value: latest.contact.polishLabel)
                        LabeledContent("Ostatnie RR (surowe)", value: latest.rrRaw.map(String.init).joined(separator: ", "))
                    }
                    LabeledContent("Ostatni pakiet") {
                        Text(sensor.lastPacketHex.isEmpty ? "–" : sensor.lastPacketHex).font(.caption.monospaced())
                    }
                    rrUnitStatus
                    Button("Wykryj jednostkę RR od nowa") { sensor.restartRRDetection() }
                    ForEach(sensor.deviceInfo.keys.sorted(), id: \.self) { key in
                        LabeledContent(key, value: sensor.deviceInfo[key] ?? "")
                    }
                    if !sensor.gatt.isEmpty {
                        DisclosureGroup("Usługi Bluetooth (tylko podgląd)") {
                            ForEach(Array(sensor.gatt.enumerated()), id: \.offset) { _, line in
                                Text(line).font(.caption.monospaced())
                            }
                        }
                    }
                } header: {
                    SectionEyebrow("Sprawdzenie sygnału")
                } footer: {
                    Text("Sprawdzenie jednostki RR trwa około 5 minut spokojnego siedzenia z opaską. Specyfikacja Bluetooth mówi o 1/1024 s, ale WHOOP 5.0/MG podobno wysyła milisekundy. Odczyt w złej jednostce przesuwa HRV o około 2,4%.")
                }
                .listRowBackground(Brand.surface)

                Section {
                    LabeledContent("Rok urodzenia") {
                        TextField("1992", value: $settings.birthYear, format: .number.grouping(.never))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Picker("Płeć (do obciążenia treningowego)", selection: $settings.sex) {
                        ForEach(BiologicalSex.allCases) { Text($0.label).tag($0) }
                    }
                    LabeledContent("Tętno maks.") {
                        TextField("auto \(Physiology.estimatedMaxHR(age: settings.age))", text: intText($settings.maxHROverride))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Tętno spoczynkowe") {
                        TextField("auto \(model.restingHR)", text: intText($settings.restingHROverride))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Picker("Jednostka odstępów RR", selection: $settings.rrUnitSetting) {
                        ForEach(RRUnitSetting.allCases) { Text($0.label).tag($0) }
                    }
                } header: {
                    SectionEyebrow("Profil")
                }
                .listRowBackground(Brand.surface)

                Section {
                    Toggle("Zapisuj biegi i noce automatycznie", isOn: $settings.autoSaveToHealth)
                    Toggle("Wysyłaj całodzienne tętno z opaski", isOn: $settings.exportAllDayHeartRate)
                        .onChange(of: settings.exportAllDayHeartRate) { _, on in if on { model.exportBandHeartRate() } }
                    if settings.exportAllDayHeartRate, let until = settings.heartRateExportedUntil {
                        LabeledContent("Tętno wysłane do", value: PL.dateTime(Date(timeIntervalSince1970: until)))
                    }
                    Button("Pozwól na dostęp do aplikacji Zdrowie") {
                        Task {
                            do {
                                try await model.health.requestAuthorization()
                                model.message = "Poproszono o dostęp do aplikacji Zdrowie"
                            } catch {
                                model.message = "Zdrowie: \(error.localizedDescription)"
                            }
                        }
                    }
                } header: {
                    SectionEyebrow("Aplikacja Zdrowie")
                }
                .listRowBackground(Brand.surface)

                StravaLinkSection()

                Section {
                    Toggle("Czujnik demo (bez opaski)", isOn: Binding(get: { settings.demoMode }, set: { sensor.setDemoMode($0) }))
                    if settings.demoMode {
                        Picker("Tętno demo", selection: Binding(get: { sensor.demoScenario }, set: { sensor.demoScenario = $0 })) {
                            ForEach(DemoScenario.allCases) { Text($0.label).tag($0) }
                        }
                    }
                    Button("Dodaj 5 nocy demo") { model.createDemoHistory() }
                    Button("Usuń dane demo", role: .destructive) { model.deleteDemoData() }
                } header: {
                    SectionEyebrow("Demo")
                } footer: {
                    Text("Zapisy demo są oznaczone, nigdy nie trafiają do aplikacji Zdrowie i nie zmieniają Twojej normy.")
                }
                .listRowBackground(Brand.surface)

                Section {
                    ForEach(sensor.log.suffix(40).reversed()) { line in
                        VStack(alignment: .leading) {
                            Text(line.t.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: PL.locale)))
                                .font(.brandCaption)
                                .foregroundStyle(Brand.ink2)
                            Text(line.text).font(.brandFootnote)
                        }
                    }
                } header: {
                    SectionEyebrow("Dziennik")
                }
                .listRowBackground(Brand.surface)
            }
            .brandForm()
            .statusBarScrim(Brand.grouped)
            .toolbar(.hidden, for: .navigationBar)
            .navigationTitle("Opaska")
            .scrollDismissesKeyboard(.interactively)
        }
    }

    @ViewBuilder
    private var rrUnitStatus: some View {
        let sensor = model.sensor
        let calibrator = sensor.calibrator
        LabeledContent("Używana jednostka RR", value: model.settings.rrUnit.label)
        if let ratio = calibrator.ratio {
            LabeledContent("Suma RR ÷ czas zegara", value: "\(PL.decimal(ratio, 4)) (\(Int(calibrator.usableSeconds)) s)")
        } else {
            LabeledContent("Suma RR ÷ czas zegara", value: "zbieram \(Int(calibrator.collectedSeconds)) z \(Int(RRUnitCalibrator.decisionElapsed)) s")
        }
        if let detected = model.settings.detectedRRUnit {
            LabeledContent("Wykryto", value: detected.label)
        }
    }

    private func intText(_ binding: Binding<Int>) -> Binding<String> {
        Binding(
            get: { binding.wrappedValue > 0 ? "\(binding.wrappedValue)" : "" },
            set: { binding.wrappedValue = Int($0.filter(\.isNumber)) ?? 0 }
        )
    }
}

struct DeviceRow: View {
    var device: DiscoveredDevice
    var selected: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.outfit(17, device.isLikelyWhoop ? .semibold : .regular, relativeTo: .body))
                    .foregroundStyle(Brand.ink)
                HStack(spacing: 6) {
                    if device.isLikelyWhoop { Text("WHOOP").foregroundStyle(Brand.orangeText) }
                    if device.advertisesHeartRate { Text("usługa tętna") }
                    if device.alreadyConnected { Text("połączona z tym telefonem") }
                    if device.rssi != 0 { Text("\(device.rssi) dBm") }
                }
                .font(.brandCaption)
                .foregroundStyle(Brand.ink2)
            }
            Spacer()
            if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Brand.purple) }
        }
    }
}

/// The raw value is stored in CSVs, so the Polish name lives here.
extension SensorContact {
    var polishLabel: String {
        switch self {
        case .detected: return "jest"
        case .notDetected: return "brak"
        case .notSupported: return "czujnik nie podaje"
        }
    }
}
