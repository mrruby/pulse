import SwiftUI

@main
struct PulseApp: App {
    // Created at launch (also when iOS relaunches the app in the background for Bluetooth),
    // so the band connection and any in-progress session are restored straight away.
    @State private var model = AppModel()

    init() {
        BrandAppearance.apply()
    }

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
            RunView().tabItem { Label("Bieg", systemImage: "figure.run") }
            SleepView().tabItem { Label("Sen", systemImage: "moon.zzz.fill") }
            HistoryView().tabItem { Label("Historia", systemImage: "list.bullet") }
            DeviceView().tabItem { Label("Opaska", systemImage: "sensor.tag.radiowaves.forward") }
        }
        .tint(Brand.pinkText)
        .font(.brandBody)
        // Polish dates and numbers in Text, charts and pickers, whatever the phone's region is.
        .environment(\.locale, PL.locale)
        // A banner rather than an alert, so it never blocks the summary sheet after a run.
        .overlay(alignment: .top) {
            if let message = model.message {
                HStack(spacing: 8) {
                    Text("✦").foregroundStyle(Brand.pinkDeep).accessibilityHidden(true)
                    Text(message)
                        .font(.outfit(15, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(Brand.inkFixed)
                        .multilineTextAlignment(.leading)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Brand.pink, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.6), lineWidth: 1))
                .shadow(color: Brand.gradientPink.opacity(0.8), radius: 14, y: 6)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { model.message = nil }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Dotknij, żeby zamknąć")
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
