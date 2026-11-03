import SwiftUI

struct DeviceView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        let sensor = model.sensor

        NavigationStack {
            Form {
                Section {
                    SensorBadge()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                if !settings.demoMode {
                    Section {
                        if settings.deviceID != nil {
                            Button("Reconnect") { sensor.reconnect() }
                            Button("Forget this band", role: .destructive) { sensor.forgetDevice() }
                        }
                        Button(sensor.isScanning ? "Stop scanning" : "Scan for bands") {
                            sensor.isScanning ? sensor.stopScan() : sensor.startScan()
                        }
                        ForEach(sensor.devices) { device in
                            Button { sensor.choose(device) } label: { DeviceRow(device: device, selected: device.id == settings.deviceID) }
                        }
                    } header: {
                        Text("Band")
                    } footer: {
                        Text("WHOOP bands may not show up in normal heart-rate scans, so every named device is listed, with WHOOP first.")
                    }
                    BandLinkSection()
                }

                Section {
                    LabeledContent("Packets received", value: "\(sensor.packetCount)")
                    LabeledContent("Packets with beat-to-beat", value: sensor.packetCount > 0 ? "\(Int((Double(sensor.rrPacketCount) / Double(sensor.packetCount) * 100).rounded()))%" : "–")
                    if let latest = sensor.latest {
                        LabeledContent("Contact", value: latest.contact.rawValue)
                        LabeledContent("Last RR (raw)", value: latest.rrRaw.map(String.init).joined(separator: ", "))
                    }
                    LabeledContent("Last packet", value: sensor.lastPacketHex.isEmpty ? "–" : sensor.lastPacketHex)
                        .font(.caption.monospaced())
                    rrUnitStatus
                    Button("Restart RR unit detection") { sensor.restartRRDetection() }
                    ForEach(sensor.deviceInfo.keys.sorted(), id: \.self) { key in
                        LabeledContent(key, value: sensor.deviceInfo[key] ?? "")
                    }
                    if !sensor.gatt.isEmpty {
                        DisclosureGroup("Bluetooth services (read-only view)") {
                            ForEach(Array(sensor.gatt.enumerated()), id: \.offset) { _, line in
                                Text(line).font(.caption.monospaced())
                            }
                        }
                    }
                } header: {
                    Text("Signal check")
                } footer: {
                    Text("The RR unit check needs about 5 minutes of sitting still with the band on. The Bluetooth spec says 1/1024 s, but WHOOP 5.0/MG is reported to send milliseconds; reading them the wrong way puts HRV about 2.4% off.")
                }

                Section("Profile") {
                    LabeledContent("Birth year") {
                        TextField("1992", value: $settings.birthYear, format: .number.grouping(.never))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Picker("Sex (for training load)", selection: $settings.sex) {
                        ForEach(BiologicalSex.allCases) { Text($0.label).tag($0) }
                    }
                    LabeledContent("Max HR") {
                        TextField("auto \(Physiology.estimatedMaxHR(age: settings.age))", text: intText($settings.maxHROverride))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Resting HR") {
                        TextField("auto \(model.restingHR)", text: intText($settings.restingHROverride))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Picker("RR interval unit", selection: $settings.rrUnitSetting) {
                        ForEach(RRUnitSetting.allCases) { Text($0.label).tag($0) }
                    }
                }

                Section("Apple Health") {
                    Toggle("Save runs and nights automatically", isOn: $settings.autoSaveToHealth)
                    Toggle("Send all-day heart rate from the band", isOn: $settings.exportAllDayHeartRate)
                        .onChange(of: settings.exportAllDayHeartRate) { _, on in if on { model.exportBandHeartRate() } }
                    if settings.exportAllDayHeartRate, let until = settings.heartRateExportedUntil {
                        LabeledContent("Heart rate sent up to", value: Date(timeIntervalSince1970: until).formatted(date: .abbreviated, time: .shortened))
                    }
                    Button("Allow Apple Health access") {
                        Task {
                            do {
                                try await model.health.requestAuthorization()
                                model.message = "Apple Health access requested"
                            } catch {
                                model.message = "Apple Health: \(error.localizedDescription)"
                            }
                        }
                    }
                }

                StravaLinkSection()

                Section {
                    Toggle("Demo sensor (no band needed)", isOn: Binding(get: { settings.demoMode }, set: { sensor.setDemoMode($0) }))
                    if settings.demoMode {
                        Picker("Demo heart rate", selection: Binding(get: { sensor.demoScenario }, set: { sensor.demoScenario = $0 })) {
                            ForEach(DemoScenario.allCases) { Text($0.label).tag($0) }
                        }
                    }
                    Button("Add 5 demo nights") { model.createDemoHistory() }
                    Button("Delete demo data", role: .destructive) { model.deleteDemoData() }
                } header: {
                    Text("Demo")
                } footer: {
                    Text("Demo sessions are marked as demo, never go to Apple Health, and don't affect real baselines.")
                }

                Section("Log") {
                    ForEach(sensor.log.suffix(40).reversed()) { line in
                        VStack(alignment: .leading) {
                            Text(line.t.formatted(date: .omitted, time: .standard)).font(.caption2).foregroundStyle(.secondary)
                            Text(line.text).font(.caption)
                        }
                    }
                }
            }
            .navigationTitle("Band")
            .scrollDismissesKeyboard(.interactively)
        }
    }

    @ViewBuilder
    private var rrUnitStatus: some View {
        let sensor = model.sensor
        let calibrator = sensor.calibrator
        LabeledContent("RR unit in use", value: model.settings.rrUnit.label)
        if let ratio = calibrator.ratio {
            LabeledContent("RR sum ÷ clock time", value: String(format: "%.4f (%d s)", ratio, Int(calibrator.usableSeconds)))
        } else {
            LabeledContent("RR sum ÷ clock time", value: "collecting \(Int(calibrator.collectedSeconds)) of \(Int(RRUnitCalibrator.decisionElapsed)) s")
        }
        if let detected = model.settings.detectedRRUnit {
            LabeledContent("Detected", value: detected.label)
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
                Text(device.name).font(.body.weight(device.isLikelyWhoop ? .semibold : .regular)).foregroundStyle(.primary)
                HStack(spacing: 6) {
                    if device.isLikelyWhoop { Text("WHOOP").foregroundStyle(.orange) }
                    if device.advertisesHeartRate { Text("heart-rate service") }
                    if device.alreadyConnected { Text("connected to this phone") }
                    if device.rssi != 0 { Text("\(device.rssi) dBm") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
        }
    }
}
