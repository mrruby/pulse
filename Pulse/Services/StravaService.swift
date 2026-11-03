import Foundation
import Observation

/// Sends HTTP requests. URLSession in the app, a stub in tests.
protocol StravaTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

extension URLSession: StravaTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await data(for: request)
        guard let http = response as? HTTPURLResponse else { throw StravaError.invalidResponse }
        return (data, http)
    }
}

/// The Strava connection: the owner's API app credentials and the athlete's tokens (both in the Keychain),
/// token refresh, and the upload calls. Per-run upload state lives in SessionMeta, see AppModel+Strava.
@Observable
final class StravaService {
    enum Key {
        static let clientID = "clientID"
        static let clientSecret = "clientSecret"
        static let tokens = "tokens"
        static let autoUpload = "stravaAutoUpload"
        static let needsReconnect = "stravaNeedsReconnect"
    }

    /// Polling delays in seconds, about a minute in total. Strava's mean processing time is under 2 s.
    static let pollDelays: [TimeInterval] = [1, 2, 3, 5, 8, 13, 21]

    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let transport: StravaTransport
    @ObservationIgnored private let sleep: (TimeInterval) async throws -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var pendingState: String?
    @ObservationIgnored private var refreshTask: Task<StravaTokens, Error>?

    var clientID: String { didSet { secrets.set(clientID.trimmingCharacters(in: .whitespaces), for: Key.clientID) } }
    var clientSecret: String { didSet { secrets.set(clientSecret.trimmingCharacters(in: .whitespaces), for: Key.clientSecret) } }
    var autoUpload: Bool { didSet { defaults.set(autoUpload, forKey: Key.autoUpload) } }
    private(set) var tokens: StravaTokens? {
        didSet { secrets.set(tokens.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) }, for: Key.tokens) }
    }
    /// Set when Strava rejects the tokens even after a refresh. Uploads wait until the athlete connects again.
    private(set) var needsReconnect: Bool { didSet { defaults.set(needsReconnect, forKey: Key.needsReconnect) } }
    private(set) var rateLimitedUntil: Date?
    /// Sessions with an upload in flight, so the retry queue and a button tap never send the same run twice.
    var uploading: Set<String> = []

    init(
        secrets: SecretStore = Keychain(service: "pl.urbas.pulse.strava"),
        defaults: UserDefaults = .standard,
        transport: StravaTransport = URLSession.shared,
        sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        now: @escaping () -> Date = Date.init
    ) {
        self.secrets = secrets
        self.defaults = defaults
        self.transport = transport
        self.sleep = sleep
        self.now = now
        clientID = secrets.string(for: Key.clientID) ?? ""
        clientSecret = secrets.string(for: Key.clientSecret) ?? ""
        autoUpload = defaults.object(forKey: Key.autoUpload) as? Bool ?? true
        tokens = secrets.string(for: Key.tokens).flatMap { try? JSONDecoder().decode(StravaTokens.self, from: Data($0.utf8)) }
        needsReconnect = defaults.bool(forKey: Key.needsReconnect)
    }

    var isConfigured: Bool { !trimmedID.isEmpty && !trimmedSecret.isEmpty }
    var isConnected: Bool { tokens != nil }
    var athleteName: String? { tokens?.athleteName }
    var isRateLimited: Bool { rateLimitedUntil.map { $0 > now() } ?? false }

    private var trimmedID: String { clientID.trimmingCharacters(in: .whitespaces) }
    private var trimmedSecret: String { clientSecret.trimmingCharacters(in: .whitespaces) }

    // MARK: - Connect and disconnect

    /// The Strava sign-in page. Pass the URL it redirects to into `finishAuthorization`.
    func authorizationURL() throws -> URL {
        guard isConfigured else { throw StravaError.notConfigured }
        let state = UUID().uuidString
        pendingState = state
        return StravaAPI.authorizeURL(clientID: trimmedID, state: state)
    }

    @MainActor
    func finishAuthorization(callback: URL) async throws {
        let code = try StravaAPI.authorizationCode(from: callback, expectedState: pendingState)
        pendingState = nil
        let (data, response) = try await send(StravaAPI.tokenRequest([
            "client_id": trimmedID,
            "client_secret": trimmedSecret,
            "code": code,
            "grant_type": "authorization_code",
        ]))
        guard response.statusCode == 200 else {
            throw StravaError.authorizationFailed("Strava refused the sign-in: \(StravaAPI.faultMessage(data, status: response.statusCode)). Check the Client ID and Client Secret.")
        }
        tokens = try StravaAPI.tokens(from: data)
        needsReconnect = false
    }

    /// Revokes the tokens at Strava (best effort, e.g. offline) and removes them from the Keychain.
    /// The Client ID and Secret stay, so connecting again is one tap.
    @MainActor
    func disconnect() async {
        if let tokens, isConfigured {
            _ = try? await transport.send(StravaAPI.revokeRequest(refreshToken: tokens.refreshToken, clientID: trimmedID, clientSecret: trimmedSecret))
        }
        tokens = nil
        needsReconnect = false
        rateLimitedUntil = nil
    }

    // MARK: - Tokens

    @MainActor
    func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let tokens else { throw StravaError.notConnected }
        if !forceRefresh && !tokens.needsRefresh(at: now()) { return tokens.accessToken }
        return try await refresh(tokens).accessToken
    }

    /// One refresh at a time: Strava invalidates the old refresh token as soon as it issues a new one.
    @MainActor
    private func refresh(_ current: StravaTokens) async throws -> StravaTokens {
        if let refreshTask { return try await refreshTask.value }
        let task = Task { @MainActor in try await self.performRefresh(current) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    @MainActor
    private func performRefresh(_ current: StravaTokens) async throws -> StravaTokens {
        guard isConfigured else { throw StravaError.notConfigured }
        let (data, response) = try await send(StravaAPI.tokenRequest([
            "client_id": trimmedID,
            "client_secret": trimmedSecret,
            "grant_type": "refresh_token",
            "refresh_token": current.refreshToken,
        ]))
        switch response.statusCode {
        case 200:
            var fresh = try StravaAPI.tokens(from: data)
            fresh.athleteName = fresh.athleteName ?? current.athleteName
            tokens = fresh
            return fresh
        case 400, 401:
            // Revoked, or the API app's secret changed.
            needsReconnect = true
            throw StravaError.reconnectNeeded
        default:
            throw StravaError.server(status: response.statusCode, message: StravaAPI.faultMessage(data, status: response.statusCode))
        }
    }

    // MARK: - Uploads

    @MainActor
    func upload(_ upload: StravaUpload) async throws -> StravaUploadResult {
        let form = upload.form()
        let (data, response) = try await authorized { StravaAPI.uploadRequest(form, accessToken: $0) }
        // A rejected file comes back as 400 with the usual upload body and its error.
        if (200..<300).contains(response.statusCode) || response.statusCode == 400, let result = try? StravaUploadResult.parse(data) {
            return result
        }
        throw StravaError.server(status: response.statusCode, message: StravaAPI.faultMessage(data, status: response.statusCode))
    }

    @MainActor
    func uploadStatus(_ uploadID: Int) async throws -> StravaUploadResult {
        let (data, response) = try await authorized { StravaAPI.uploadStatusRequest(uploadID, accessToken: $0) }
        guard response.statusCode == 200 else {
            throw StravaError.server(status: response.statusCode, message: StravaAPI.faultMessage(data, status: response.statusCode))
        }
        return try StravaUploadResult.parse(data)
    }

    /// Polls with backoff until Strava has an activity or an error. Still `.processing` after about a minute.
    @MainActor
    func waitForActivity(uploadID: Int) async throws -> StravaUploadResult {
        for delay in Self.pollDelays {
            try await sleep(delay)
            let result = try await uploadStatus(uploadID)
            if case .processing = result { continue }
            return result
        }
        return .processing(uploadID: uploadID)
    }

    // MARK: - Transport

    /// Adds the bearer token. On 401 refreshes once and retries, then gives up until the athlete reconnects.
    @MainActor
    private func authorized(_ makeRequest: (String) -> URLRequest) async throws -> (Data, HTTPURLResponse) {
        if needsReconnect { throw StravaError.reconnectNeeded }
        let first = try await send(makeRequest(try await accessToken()))
        guard first.1.statusCode == 401 else { return first }
        let second = try await send(makeRequest(try await accessToken(forceRefresh: true)))
        guard second.1.statusCode == 401 else { return second }
        needsReconnect = true
        throw StravaError.reconnectNeeded
    }

    @MainActor
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if let until = rateLimitedUntil, until > now() { throw StravaError.rateLimited(until: until) }
        let (data, response) = try await transport.send(request)
        if response.statusCode == 429 {
            let until = StravaAPI.rateLimitEnd(response, now: now())
            rateLimitedUntil = until
            throw StravaError.rateLimited(until: until)
        }
        return (data, response)
    }
}
