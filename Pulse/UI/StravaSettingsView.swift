import AuthenticationServices
import SwiftUI

/// The row in the Band tab that opens the Strava settings.
struct StravaLinkSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let strava = model.strava
        Section {
            NavigationLink { StravaSettingsView() } label: {
                LabeledContent("Konto", value: strava.needsReconnect ? "Trzeba połączyć ponownie" : (strava.isConnected ? strava.athleteName ?? "Połączone" : "Niepołączone"))
            }
        } header: {
            SectionEyebrow("Strava")
        }
        .listRowBackground(Brand.surface)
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
                    LabeledContent("Połączono jako", value: strava.athleteName ?? "konto Strava")
                    if strava.needsReconnect {
                        Label("Strava nie przyjmuje już dostępu tej aplikacji. Połącz ją ponownie.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Brand.orangeText)
                        connectButton
                    }
                    Button("Rozłącz", role: .destructive) { confirmDisconnect = true }
                } else {
                    connectButton
                }
                if let until = strava.rateLimitedUntil, strava.isRateLimited {
                    Text("Strava chwilowo ogranicza liczbę zapytań. Wysyłanie wróci po \(PL.time(until)).")
                        .font(.brandCaption)
                        .foregroundStyle(Brand.ink2)
                }
            } header: {
                SectionEyebrow("Konto")
            } footer: {
                if !strava.isConnected && !strava.isConfigured {
                    Text("Najpierw wpisz niżej Client ID i Client Secret.")
                }
            }
            .listRowBackground(Brand.surface)

            if strava.isConnected {
                Section {
                    Toggle("Wysyłaj biegi na Stravę automatycznie", isOn: $strava.autoUpload)
                    let pending = model.pendingStravaUploads.count
                    if pending > 0 {
                        Button("Wyślij teraz \(PL.count(pending, "czekający bieg", "czekające biegi", "czekających biegów"))") {
                            Task { await model.retryStravaUploads() }
                        }
                        .disabled(!strava.uploading.isEmpty)
                    }
                } footer: {
                    Text("Bieg trafia na Stravę, gdy dotkniesz Zapisz bieg. Bez zasięgu czeka i wysyła się przy następnym otwarciu aplikacji. Starsze biegi mają w Historii przycisk Wyślij na Stravę. Biegi demo nigdy nie są wysyłane.")
                }
                .listRowBackground(Brand.surface)
            }

            Section {
                LabeledContent("Client ID") {
                    TextField("12345", text: $strava.clientID)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Client Secret") {
                    SecureField("ze strava.com", text: $strava.clientSecret)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            } header: {
                SectionEyebrow("Twoja aplikacja API Stravy")
            } footer: {
                Text("Zapisane tylko w pęku kluczy tego iPhone'a. Wyczyszczenie pola usuwa wartość.")
            }
            .listRowBackground(Brand.surface)

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    step(1, "Na komputerze zaloguj się do Stravy **na konto, na które mają trafiać biegi**, i otwórz ustawienia API (link niżej). Utworzenie aplikacji API wymaga subskrypcji Stravy.")
                    step(2, "Utwórz aplikację. Nazwa (np. Kapibara), kategoria i strona mogą być dowolne.")
                    step(3, "W polu **Authorization Callback Domain** wpisz:")
                    Text(StravaAPI.callbackDomain)
                        .font(.body.monospaced().weight(.semibold))
                        .textSelection(.enabled)
                        .padding(.leading, 28)
                    step(4, "Skopiuj **Client ID** i **Client Secret** do pól powyżej.")
                    step(5, "Dotknij **Połącz ze Stravą**, zaloguj się i dotknij **Authorize**.")
                }
                .font(.brandSubheadline)
                Link("Otwórz strava.com/settings/api", destination: URL(string: "https://www.strava.com/settings/api")!)
            } header: {
                SectionEyebrow("Jednorazowa konfiguracja")
            } footer: {
                Text("Nowe aplikacje API Stravy przyjmują tylko konto, które je utworzyło. Jeśli aplikacja należy do innego konta, najpierw zwiększ jej limit sportowców w ustawieniach API Stravy. Logowanie wraca pod adres \(StravaAPI.redirectURI).")
            }
            .listRowBackground(Brand.surface)
        }
        .brandForm()
        .navigationTitle("Strava")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .confirmationDialog("Rozłączyć Stravę?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Rozłącz", role: .destructive) {
                Task {
                    await strava.disconnect()
                    model.message = "Rozłączono Stravę"
                }
            }
        } message: {
            Text("Aplikacja przestanie wysyłać biegi i usunie swój dostęp do Stravy z tego iPhone'a. Biegi, które już są na Stravie, zostaną.")
        }
    }

    private var connectButton: some View {
        Button {
            Task { await connect() }
        } label: {
            HStack {
                Text(connecting ? "Łączę…" : (model.strava.needsReconnect ? "Połącz ponownie ze Stravą" : "Połącz ze Stravą"))
                if connecting { Spacer(); ProgressView() }
            }
        }
        .disabled(connecting || !model.strava.isConfigured)
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).").monospacedDigit().foregroundStyle(Brand.pinkText).frame(width: 20, alignment: .trailing)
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
                Label("Brak śladu GPS do wysłania na Stravę", systemImage: "location.slash")
                    .foregroundStyle(Brand.ink2)
            } else if strava.uploading.contains(meta.id) {
                Label {
                    Text(state == .processing ? "Strava przetwarza bieg…" : "Wysyłam na Stravę…")
                } icon: {
                    ProgressView()
                }
            } else if let state, state.isOnStrava {
                if let id = meta.stravaActivityID {
                    Link(destination: StravaAPI.activityURL(id)) {
                        Label(state == .duplicate ? "Na Stravie (był tam już wcześniej)" : "Na Stravie", systemImage: "checkmark.circle.fill")
                    }
                    .tint(Brand.orangeText)
                } else {
                    Label("Już na Stravie", systemImage: "checkmark.circle.fill").foregroundStyle(Brand.orangeText)
                }
            } else {
                if let state {
                    Label(label(for: state), systemImage: state == .failed ? "exclamationmark.triangle.fill" : "clock.arrow.circlepath")
                        .foregroundStyle(state == .failed ? Brand.pinkText : Brand.orangeText)
                    if let error = meta.stravaError {
                        Text(error).font(.brandCaption).foregroundStyle(Brand.ink2)
                    }
                }
                Button {
                    Task { await model.uploadToStrava(meta) }
                } label: {
                    Label(state == nil ? "Wyślij na Stravę" : "Spróbuj ponownie", systemImage: "arrow.up.circle")
                }
                .buttonStyle(.pill(.secondary, fill: false))
                .disabled(!strava.isConnected || strava.needsReconnect)
                if !strava.isConnected || strava.needsReconnect {
                    Text("Najpierw połącz Stravę w karcie Opaska → Strava.").font(.brandCaption).foregroundStyle(Brand.ink2)
                }
            }
        }
        .font(.outfit(15, .medium, relativeTo: .subheadline))
    }

    private func label(for state: StravaSyncState) -> String {
        switch state {
        case .queued, .uploading: return "Czeka na wysłanie na Stravę"
        case .processing: return "Strava jeszcze przetwarza bieg"
        case .failed: return "Nie udało się wysłać na Stravę"
        case .reconnect: return "Czeka na ponowne połączenie ze Stravą"
        case .uploaded, .duplicate: return "Na Stravie"
        }
    }
}
