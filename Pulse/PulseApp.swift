import SwiftUI

@main
struct PulseApp: App {
    // Created at launch (also when iOS relaunches the app in the background for Bluetooth),
    // so the band connection and any in-progress session are restored straight away.
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        TabView {
            RunView().tabItem { Label("Run", systemImage: "figure.run") }
            SleepView().tabItem { Label("Sleep", systemImage: "bed.double.fill") }
            HistoryView().tabItem { Label("History", systemImage: "list.bullet") }
            DeviceView().tabItem { Label("Band", systemImage: "sensor.tag.radiowaves.forward") }
        }
        // A banner rather than an alert, so it never blocks the summary sheet after a run.
        .overlay(alignment: .top) {
            if let message = model.message {
                Text(message)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 4, y: 2)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { model.message = nil }
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(3))
                        if model.message == message { model.message = nil }
                    }
            }
        }
        .animation(.default, value: model.message)
        // Runs often end without a signal; send waiting Strava uploads whenever the app is opened.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { Task { await model.retryStravaUploads() } }
        }
    }
}
