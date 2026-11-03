import AuthenticationServices
import SwiftUI

/// The row in the Band tab that opens the Strava settings.
struct StravaLinkSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let strava = model.strava
        Section("Strava") {
            NavigationLink { StravaSettingsView() } label: {
                LabeledContent("Account", value: strava.needsReconnect ? "Reconnect needed" : (strava.isConnected ? strava.athleteName ?? "Connected" : "Not connected"))
            }
        }
    }
}

struct StravaSettingsView: View {
    @Environment(AppModel.self) private var model
    // SwiftUI's wrapper around ASWebAuthenticationSession; it finds the window to present from.
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var connecting = false
    @State private var confirmDisconnect = false

    var body: some View {
        @Bindable var strava = model.strava

        Form {
            Section {
                if strava.isConnected {
                    LabeledContent("Connected as", value: strava.athleteName ?? "Strava athlete")
                    if strava.needsReconnect {
                        Label("Strava no longer accepts Pulse's access. Connect again.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        connectButton
                    }
                    Button("Disconnect", role: .destructive) { confirmDisconnect = true }
                } else {
                    connectButton
                }
                if let until = strava.rateLimitedUntil, strava.isRateLimited {
                    Text("Strava's rate limit was reached. Uploads resume after \(until.formatted(date: .omitted, time: .shortened)).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Account")
            } footer: {
                if !strava.isConnected && !strava.isConfigured {
                    Text("Add the Client ID and Client Secret below first.")
                }
            }

            if strava.isConnected {
                Section {
                    Toggle("Upload runs to Strava automatically", isOn: $strava.autoUpload)
                    let pending = model.pendingStravaUploads.count
                    if pending > 0 {
                        Button("Upload \(pending) waiting \(pending == 1 ? "run" : "runs") now") {
                            Task { await model.retryStravaUploads() }
                        }
                        .disabled(!strava.uploading.isEmpty)
                    }
                } footer: {
                    Text("Each run is sent when you tap Save run. Without a signal it waits and goes up the next time Pulse is opened. Older runs have an Upload to Strava button in History. Demo runs are never uploaded.")
                }
            }

            Section {
                LabeledContent("Client ID") {
                    TextField("12345", text: $strava.clientID)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Client Secret") {
                    SecureField("from strava.com", text: $strava.clientSecret)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            } header: {
                Text("Your Strava API app")
            } footer: {
                Text("Stored only in this iPhone's Keychain. Clearing a field removes it.")
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    step(1, "On a computer, sign in to Strava **with the account the runs should go to**, then open the API settings (link below). Creating an API app needs a Strava subscription.")
                    step(2, "Create an app. Any name (e.g. Pulse), category and website will do.")
                    step(3, "Set **Authorization Callback Domain** to:")
                    Text(StravaAPI.callbackDomain)
                        .font(.body.monospaced().weight(.semibold))
                        .textSelection(.enabled)
                        .padding(.leading, 28)
                    step(4, "Copy the **Client ID** and **Client Secret** into the fields above.")
                    step(5, "Tap **Connect Strava**, sign in and tap **Authorize**.")
                }
                .font(.subheadline)
                Link("Open strava.com/settings/api", destination: URL(string: "https://www.strava.com/settings/api")!)
            } header: {
                Text("One-time setup")
            } footer: {
                Text("New Strava API apps only accept the account that created them. If the app belongs to a different account, raise its athlete capacity in Strava's API settings first. Pulse signs in with the redirect \(StravaAPI.redirectURI).")
            }
        }
        .navigationTitle("Strava")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .confirmationDialog("Disconnect Strava?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                Task {
                    await strava.disconnect()
                    model.message = "Strava disconnected"
                }
            }
        } message: {
            Text("Pulse stops uploading and removes its Strava access from this iPhone. Runs already on Strava stay there.")
        }
    }

    private var connectButton: some View {
        Button {
            Task { await connect() }
        } label: {
            HStack {
                Text(connecting ? "Connecting…" : (model.strava.needsReconnect ? "Reconnect Strava" : "Connect Strava"))
                if connecting { Spacer(); ProgressView() }
            }
        }
        .disabled(connecting || !model.strava.isConfigured)
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).").monospacedDigit().foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
            Text(text)
        }
    }

    @MainActor
    private func connect() async {
        connecting = true
        defer { connecting = false }
        do {
            let url = try model.strava.authorizationURL()
            let callback = try await webAuthenticationSession.authenticate(using: url, callbackURLScheme: StravaAPI.callbackScheme)
            try await model.connectStrava(callback: callback)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // Closed the sign-in sheet.
        } catch {
            model.message = "Strava: \(error.localizedDescription)"
        }
    }
}

/// Upload status and buttons for one run, in the session detail.
struct StravaRunStatus: View {
    @Environment(AppModel.self) private var model
    var meta: SessionMeta

    var body: some View {
        let strava = model.strava
        let state = meta.stravaState
        VStack(alignment: .leading, spacing: 6) {
            if !model.canUploadToStrava(meta) {
                Label("No GPS track to send to Strava", systemImage: "location.slash")
                    .foregroundStyle(.secondary)
            } else if strava.uploading.contains(meta.id) {
                Label {
                    Text(state == .processing ? "Strava is processing…" : "Uploading to Strava…")
                } icon: {
                    ProgressView()
                }
            } else if let state, state.isOnStrava {
                if let id = meta.stravaActivityID {
                    Link(destination: StravaAPI.activityURL(id)) {
                        Label(state == .duplicate ? "On Strava (was already there)" : "On Strava", systemImage: "checkmark.circle.fill")
                    }
                    .tint(.orange)
                } else {
                    Label("Already on Strava", systemImage: "checkmark.circle.fill").foregroundStyle(.orange)
                }
            } else {
                if let state {
                    Label(label(for: state), systemImage: state == .failed ? "exclamationmark.triangle.fill" : "clock.arrow.circlepath")
                        .foregroundStyle(state == .failed ? .red : .orange)
                    if let error = meta.stravaError {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button {
                    Task { await model.uploadToStrava(meta) }
                } label: {
                    Label(state == nil ? "Upload to Strava" : "Retry", systemImage: "arrow.up.circle")
                }
                .disabled(!strava.isConnected || strava.needsReconnect)
                if !strava.isConnected || strava.needsReconnect {
                    Text("Connect Strava in Band → Strava first.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func label(for state: StravaSyncState) -> String {
        switch state {
        case .queued, .uploading: return "Waiting to upload to Strava"
        case .processing: return "Strava is still processing"
        case .failed: return "Strava upload failed"
        case .reconnect: return "Waiting for Strava to be reconnected"
        case .uploaded, .duplicate: return "On Strava"
        }
    }
}
