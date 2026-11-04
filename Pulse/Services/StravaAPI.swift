import Foundation

/// Strava endpoints, request builders and response parsing. No state, so all of it is unit-tested.
enum StravaAPI {
    /// Every REST call goes through this base. Strava's changelog says https://api-v3.strava.com
    /// becomes available on 2027-01-04 and will replace this one; switch it here.
    static let baseURL = URL(string: "https://www.strava.com/api/v3")!
    /// The sign-in page and the token and revoke endpoints live on www.strava.com, not under the API base.
    static let oauthURL = URL(string: "https://www.strava.com/oauth")!
    static let callbackScheme = "pulse"
    /// What the owner enters as "Authorization Callback Domain" in the Strava API settings.
    static let callbackDomain = "localhost"
    static let redirectURI = "\(callbackScheme)://\(callbackDomain)/strava"
    static let uploadScope = "activity:write"

    static func activityURL(_ id: Int) -> URL { URL(string: "https://www.strava.com/activities/\(id)")! }

    static func authorizeURL(clientID: String, state: String) -> URL {
        var components = URLComponents(url: oauthURL.appending(path: "mobile/authorize"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "approval_prompt", value: "auto"),
            URLQueryItem(name: "scope", value: uploadScope),
            URLQueryItem(name: "state", value: state),
        ]
        return components.url!
    }

    /// The authorization code from the redirect, after checking denial, state and the granted scope.
    static func authorizationCode(from callback: URL, expectedState: String?) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            throw StravaError.authorizationFailed(error == "access_denied" ? "Strava access wasn't allowed." : "Logowanie do Stravy się nie udało (\(error)).")
        }
        guard let expectedState, value("state") == expectedState else {
            throw StravaError.authorizationFailed("Logowanie do Stravy nie pasuje do tego żądania. Spróbuj jeszcze raz.")
        }
        guard let code = value("code"), !code.isEmpty else {
            throw StravaError.authorizationFailed("Strava nie zwróciła kodu autoryzacji.")
        }
        // The athlete can untick the upload permission on Strava's consent page.
        guard grantedScopes(value("scope")).contains(uploadScope) else { throw StravaError.missingPermission }
        return code
    }

    /// The redirect separates scopes with commas, the token response with spaces.
    static func grantedScopes(_ text: String?) -> Set<String> {
        Set((text ?? "").split { $0 == "," || $0 == " " }.map(String.init))
    }

    // MARK: - Requests

    static func tokenRequest(_ parameters: [String: String]) -> URLRequest {
        var request = URLRequest(url: oauthURL.appending(path: "token"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formEncoded(parameters)
        return request
    }

    /// Revoking the refresh token also revokes its access tokens. Replaces /oauth/deauthorize, which goes away on 2027-06-01.
    static func revokeRequest(refreshToken: String, clientID: String, clientSecret: String) -> URLRequest {
        var request = URLRequest(url: oauthURL.appending(path: "revoke"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Basic \(Data("\(clientID):\(clientSecret)".utf8).base64EncodedString())", forHTTPHeaderField: "Authorization")
        request.httpBody = formEncoded(["token": refreshToken, "token_type_hint": "refresh_token"])
        return request
    }

    static func uploadRequest(_ form: MultipartForm, accessToken: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: "uploads"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = form.body
        return request
    }

    static func uploadStatusRequest(_ uploadID: Int, accessToken: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: "uploads/\(uploadID)"))
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    static func formEncoded(_ parameters: [String: String]) -> Data {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let pairs = parameters.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }

    // MARK: - Responses

    static func tokens(from data: Data) throws -> StravaTokens {
        struct Response: Decodable {
            struct Athlete: Decodable {
                var firstname: String?
                var lastname: String?
            }
            var accessToken: String
            var refreshToken: String
            var expiresAt: TimeInterval
            var athlete: Athlete?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let response = try? decoder.decode(Response.self, from: data) else { throw StravaError.invalidResponse }
        let name = [response.athlete?.firstname, response.athlete?.lastname]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return StravaTokens(accessToken: response.accessToken, refreshToken: response.refreshToken,
                            expiresAt: Date(timeIntervalSince1970: response.expiresAt), athleteName: name.isEmpty ? nil : name)
    }

    /// Strava's error body is {"message": …, "errors": [{"resource", "field", "code"}]}.
    static func faultMessage(_ data: Data, status: Int) -> String {
        struct Fault: Decodable {
            struct Item: Decodable {
                var resource: String?
                var field: String?
                var code: String?
            }
            var message: String?
            var errors: [Item]?
        }
        let fallback = HTTPURLResponse.localizedString(forStatusCode: status)
        guard let fault = try? JSONDecoder().decode(Fault.self, from: data) else { return fallback }
        let details = (fault.errors ?? [])
            .map { [$0.resource, $0.field, $0.code].compactMap { $0 }.joined(separator: " ") }
            .filter { !$0.isEmpty }
        return details.isEmpty ? (fault.message ?? fallback) : "\(fault.message ?? fallback) (\(details.joined(separator: "; ")))"
    }

    /// Strava's short rate-limit window resets on the quarter hour.
    static func rateLimitEnd(_ response: HTTPURLResponse, now: Date) -> Date {
        if let header = response.value(forHTTPHeaderField: "Retry-After"), let seconds = TimeInterval(header) {
            return now.addingTimeInterval(seconds)
        }
        let quarter: TimeInterval = 15 * 60
        return Date(timeIntervalSince1970: (floor(now.timeIntervalSince1970 / quarter) + 1) * quarter)
    }
}

struct StravaTokens: Codable, Equatable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var athleteName: String?

    /// Access tokens last 6 h. Refreshing in the last 15 min leaves room for an upload and its polling.
    static let refreshMargin: TimeInterval = 15 * 60

    func needsRefresh(at now: Date) -> Bool {
        expiresAt.timeIntervalSince(now) < Self.refreshMargin
    }
}

enum StravaError: LocalizedError, Equatable {
    case notConfigured
    case notConnected
    case reconnectNeeded
    case missingPermission
    case authorizationFailed(String)
    case rateLimited(until: Date)
    case server(status: Int, message: String)
    case invalidResponse
    case noGPSTrack

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Wpisz Client ID i Client Secret Stravy w karcie Opaska → Strava."
        case .notConnected: return "Strava nie jest połączona."
        case .reconnectNeeded: return "Dostęp do Stravy wygasł. Połącz ją ponownie w karcie Opaska → Strava."
        case .missingPermission: return "Aplikacja potrzebuje zgody na wysyłanie aktywności. Połącz Stravę ponownie i zostaw tę zgodę zaznaczoną."
        case .authorizationFailed(let message): return message
        case .rateLimited(let until): return "Strava chwilowo ogranicza liczbę zapytań. Kolejna próba po \(until.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Locale(identifier: "pl_PL"))))."
        case .server(let status, let message): return "Błąd Stravy \(status): \(message)"
        case .invalidResponse: return "Strava odpowiedziała w nieoczekiwany sposób."
        case .noGPSTrack: return "Ten bieg nie ma śladu GPS do wysłania."
        }
    }
}

/// Upload and upload-status responses: {id, id_str, external_id, error, status, activity_id}.
enum StravaUploadResult: Equatable {
    case processing(uploadID: Int)
    case ready(activityID: Int)
    /// Strava already has this run. The activity id is taken from the error text when it's there.
    case duplicate(activityID: Int?)
    case failed(String)

    static func parse(_ data: Data) throws -> StravaUploadResult {
        struct Response: Decodable {
            var id: Int?
            var error: String?
            var status: String?
            var activityId: Int?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let response = try? decoder.decode(Response.self, from: data) else { throw StravaError.invalidResponse }
        if let activityID = response.activityId { return .ready(activityID: activityID) }
        if let error = response.error, !error.isEmpty {
            if error.range(of: "duplicate", options: .caseInsensitive) != nil {
                return .duplicate(activityID: duplicateActivityID(in: error))
            }
            return .failed(plainText(error))
        }
        if response.status?.range(of: "deleted", options: .caseInsensitive) != nil {
            return .failed(response.status ?? "Aktywność została usunięta na Stravie.")
        }
        guard let id = response.id else { throw StravaError.invalidResponse }
        return .processing(uploadID: id)
    }

    /// "run.gpx duplicate of activity 21234316", sometimes as a link: "duplicate of <a href='/activities/21234316'>…".
    static func duplicateActivityID(in error: String) -> Int? {
        guard let match = error.range(of: #"duplicate of\D*(\d+)"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return Int(error[match].filter(\.isNumber))
    }

    /// The error text may contain HTML.
    private static func plainText(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct MultipartForm {
    struct File {
        var field: String
        var fileName: String
        var contentType: String
        var data: Data
    }

    var boundary: String
    var fields: [(name: String, value: String)]
    var file: File?

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    var body: Data {
        var body = Data()
        func add(_ text: String) { body.append(Data(text.utf8)) }
        for field in fields {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field.name)\"\r\n\r\n\(field.value)\r\n")
        }
        if let file {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(file.field)\"; filename=\"\(file.fileName)\"\r\n")
            add("Content-Type: \(file.contentType)\r\n\r\n")
            body.append(file.data)
            add("\r\n")
        }
        add("--\(boundary)--\r\n")
        return body
    }
}

/// What goes to POST /uploads for one run.
struct StravaUpload {
    var gpx: Data
    var fileName: String
    var name: String
    var description: String
    /// The session id, so Strava rejects a second copy of the same run as a duplicate.
    var externalID: String

    init(meta: SessionMeta, gpx: Data, calendar: Calendar = .current) {
        self.gpx = gpx
        fileName = "run-\(meta.id).gpx"
        name = Self.activityName(start: meta.start, calendar: calendar)
        description = Self.activityDescription(meta.runSummary)
        externalID = meta.id
    }

    func form(boundary: String = "Pulse-\(UUID().uuidString)") -> MultipartForm {
        MultipartForm(
            boundary: boundary,
            fields: [("data_type", "gpx"), ("sport_type", "Run"), ("name", name), ("description", description), ("external_id", externalID)],
            file: .init(field: "file", fileName: fileName, contentType: "application/gpx+xml", data: gpx)
        )
    }

    static func activityName(start: Date, calendar: Calendar = .current) -> String {
        switch calendar.component(.hour, from: start) {
        case 5..<11: return "Morning Run"
        case 11..<14: return "Lunch Run"
        case 14..<18: return "Afternoon Run"
        case 18..<22: return "Evening Run"
        default: return "Night Run"
        }
    }

    static func activityDescription(_ summary: RunSummary?) -> String {
        var parts = ["Recorded with Pulse"]
        if let average = summary?.averageHR { parts.append("avg HR \(Int(average.rounded())) bpm") }
        if let max = summary?.maxHR { parts.append("max \(max) bpm") }
        if let trimp = summary?.trimp, trimp > 0 { parts.append("training load \(Int(trimp.rounded()))") }
        return parts.joined(separator: " · ")
    }
}
