import XCTest
@testable import Pulse

/// Replies from a script of canned responses and records what was sent. Out of replies means offline.
final class StubTransport: StravaTransport {
    struct Reply {
        var status: Int
        var body: String = ""
        var headers: [String: String] = [:]
    }

    var replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply] = []) {
        self.replies = replies
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !replies.isEmpty else { throw URLError(.notConnectedToInternet) }
        let reply = replies.removeFirst()
        return (Data(reply.body.utf8), HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!)
    }
}

private extension URLRequest {
    var bodyText: String { httpBody.map { String(decoding: $0, as: UTF8.self) } ?? "" }
}

private func tokenJSON(access: String, refresh: String, expiresAt: Date, athlete: String = "") -> String {
    #"{"token_type":"Bearer","access_token":"\#(access)","refresh_token":"\#(refresh)","expires_at":\#(Int(expiresAt.timeIntervalSince1970)),"expires_in":21600\#(athlete)}"#
}

private let processingJSON = #"{"id":42,"id_str":"42","external_id":"run-1.gpx","error":null,"status":"Your activity is still being processed.","activity_id":null}"#

final class StravaMultipartTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func testMultipartBody() {
        let form = MultipartForm(
            boundary: "XYZ",
            fields: [("data_type", "gpx"), ("name", "Morning Run")],
            file: .init(field: "file", fileName: "run.gpx", contentType: "application/gpx+xml", data: Data("<gpx/>".utf8))
        )
        let expected = "--XYZ\r\nContent-Disposition: form-data; name=\"data_type\"\r\n\r\ngpx\r\n"
            + "--XYZ\r\nContent-Disposition: form-data; name=\"name\"\r\n\r\nMorning Run\r\n"
            + "--XYZ\r\nContent-Disposition: form-data; name=\"file\"; filename=\"run.gpx\"\r\nContent-Type: application/gpx+xml\r\n\r\n<gpx/>\r\n"
            + "--XYZ--\r\n"
        XCTAssertEqual(String(decoding: form.body, as: UTF8.self), expected)
        XCTAssertEqual(form.contentType, "multipart/form-data; boundary=XYZ")
    }

    func testUploadFormForRun() throws {
        let start = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 7, minute: 15)))
        var meta = SessionMeta(id: "2026-11-03T07-15-00-run", kind: .run, start: start, rrUnit: .milliseconds)
        meta.runSummary = RunSummary(meters: 5000, elapsedSeconds: 1800, movingSeconds: 1750, averageHR: 151.6, maxHR: 178, maxHRUsed: 185,
                                     restingHRUsed: 55, zoneSeconds: [], trimp: 84.4, elevationGain: 20, splits: [], hrSeries: [], track: [])
        let upload = StravaUpload(meta: meta, gpx: Data("<gpx/>".utf8), calendar: utc)
        let form = upload.form(boundary: "B")
        let request = StravaAPI.uploadRequest(form, accessToken: "T")
        let body = request.bodyText

        XCTAssertEqual(request.url?.absoluteString, "https://www.strava.com/api/v3/uploads")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer T")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "multipart/form-data; boundary=B")
        XCTAssertTrue(body.contains("name=\"data_type\"\r\n\r\ngpx\r\n"))
        XCTAssertTrue(body.contains("name=\"sport_type\"\r\n\r\nRun\r\n"))
        XCTAssertTrue(body.contains("name=\"name\"\r\n\r\nMorning Run\r\n"))
        XCTAssertTrue(body.contains("name=\"external_id\"\r\n\r\n2026-11-03T07-15-00-run\r\n"))
        XCTAssertTrue(body.contains("name=\"description\"\r\n\r\nRecorded with Pulse · avg HR 152 bpm · max 178 bpm · training load 84\r\n"))
        XCTAssertTrue(body.contains("name=\"file\"; filename=\"run-2026-11-03T07-15-00-run.gpx\"\r\nContent-Type: application/gpx+xml\r\n\r\n<gpx/>\r\n"))
        XCTAssertTrue(body.hasSuffix("--B--\r\n"))
    }

    func testActivityNames() throws {
        let expected = [2: "Night Run", 6: "Morning Run", 12: "Lunch Run", 15: "Afternoon Run", 19: "Evening Run", 23: "Night Run"]
        for (hour, name) in expected {
            let date = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 5, day: 1, hour: hour)))
            XCTAssertEqual(StravaUpload.activityName(start: date, calendar: utc), name, "hour \(hour)")
        }
        XCTAssertEqual(StravaUpload.activityDescription(nil), "Recorded with Pulse")
    }
}

final class StravaUploadStatusTests: XCTestCase {
    private func parse(_ json: String) throws -> StravaUploadResult {
        try StravaUploadResult.parse(Data(json.utf8))
    }

    func testProcessing() throws {
        XCTAssertEqual(try parse(processingJSON), .processing(uploadID: 42))
        // The docs warn upload ids may go beyond 32 bits.
        XCTAssertEqual(try parse(#"{"id":17000000000,"error":null,"status":"Your activity is still being processed.","activity_id":null}"#), .processing(uploadID: 17_000_000_000))
    }

    func testReady() throws {
        XCTAssertEqual(try parse(#"{"id":42,"id_str":"42","external_id":"run-1.gpx","error":null,"status":"Your activity is ready.","activity_id":6789}"#), .ready(activityID: 6789))
    }

    func testError() throws {
        let json = #"{"id":42,"error":"Improperly formatted data.","status":"There was an error processing your activity.","activity_id":null}"#
        XCTAssertEqual(try parse(json), .failed("Improperly formatted data."))
        XCTAssertEqual(try parse(#"{"id":42,"error":null,"status":"The created activity has been deleted.","activity_id":null}"#),
                       .failed("The created activity has been deleted."))
    }

    func testDuplicate() throws {
        XCTAssertEqual(try parse(#"{"id":42,"error":"Test_Walk.gpx duplicate of activity 21234316","status":"There was an error processing your activity.","activity_id":null}"#),
                       .duplicate(activityID: 21_234_316))
        XCTAssertEqual(try parse(#"{"id":42,"error":"run.gpx duplicate of <a href='/activities/21234316' target='_blank'>Morning Run 2</a>","status":"There was an error processing your activity.","activity_id":null}"#),
                       .duplicate(activityID: 21_234_316))
        XCTAssertEqual(try parse(#"{"id":42,"error":"Duplicate upload","activity_id":null}"#), .duplicate(activityID: nil))
    }

    func testUnexpectedBodiesThrow() {
        XCTAssertThrowsError(try parse("<html>Bad Gateway</html>"))
        XCTAssertThrowsError(try parse(#"{"message":"Authorization Error","errors":[{"resource":"Athlete","field":"access_token","code":"invalid"}]}"#))
    }

    func testFaultMessage() {
        let data = Data(#"{"message":"Bad Request","errors":[{"resource":"Application","field":"client_id","code":"invalid"}]}"#.utf8)
        XCTAssertEqual(StravaAPI.faultMessage(data, status: 400), "Bad Request (Application client_id invalid)")
        XCTAssertEqual(StravaAPI.faultMessage(Data(), status: 500), HTTPURLResponse.localizedString(forStatusCode: 500))
    }

    func testSyncStateAfterErrors() {
        XCTAssertEqual(StravaSyncState.after(URLError(.notConnectedToInternet)), .queued)
        XCTAssertEqual(StravaSyncState.after(StravaError.server(status: 503, message: "")), .queued)
        XCTAssertEqual(StravaSyncState.after(StravaError.rateLimited(until: Date())), .queued)
        XCTAssertEqual(StravaSyncState.after(StravaError.server(status: 400, message: "")), .failed)
        XCTAssertEqual(StravaSyncState.after(StravaError.reconnectNeeded), .reconnect)
        XCTAssertEqual(StravaSyncState.after(StravaError.notConfigured), .reconnect)
        XCTAssertTrue(StravaSyncState.reconnect.isPending)
        XCTAssertFalse(StravaSyncState.failed.isPending)
        XCTAssertFalse(StravaSyncState.duplicate.isPending)
    }
}

final class StravaAuthorizationTests: XCTestCase {
    func testAuthorizeURL() throws {
        let url = StravaAPI.authorizeURL(clientID: "123", state: "S")
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "www.strava.com")
        XCTAssertEqual(components.path, "/oauth/mobile/authorize")
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query, ["client_id": "123", "redirect_uri": "pulse://localhost/strava", "response_type": "code",
                               "approval_prompt": "auto", "scope": "activity:write", "state": "S"])
    }

    func testCallbackParsing() throws {
        func code(_ query: String, state: String? = "S") throws -> String {
            try StravaAPI.authorizationCode(from: URL(string: "pulse://localhost/strava?\(query)")!, expectedState: state)
        }
        XCTAssertEqual(try code("state=S&code=C1&scope=read,activity:write"), "C1")
        XCTAssertEqual(try code("state=S&code=C1&scope=read%20activity:write"), "C1")
        XCTAssertThrowsError(try code("state=X&code=C1&scope=activity:write"))
        XCTAssertThrowsError(try code("state=S&code=C1&scope=activity:write", state: nil))
        XCTAssertThrowsError(try code("state=S&error=access_denied")) { error in
            XCTAssertEqual(error as? StravaError, .authorizationFailed("Strava access wasn't allowed."))
        }
        XCTAssertThrowsError(try code("state=S&code=C1&scope=read")) { error in
            XCTAssertEqual(error as? StravaError, .missingPermission)
        }
    }

    func testRateLimitEnd() {
        let now = Date(timeIntervalSince1970: 1_800_000_100) // 100 s after a quarter hour
        let plain = HTTPURLResponse(url: StravaAPI.baseURL, statusCode: 429, httpVersion: nil, headerFields: [:])!
        XCTAssertEqual(StravaAPI.rateLimitEnd(plain, now: now), Date(timeIntervalSince1970: 1_800_000_900))
        let retryAfter = HTTPURLResponse(url: StravaAPI.baseURL, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "120"])!
        XCTAssertEqual(StravaAPI.rateLimitEnd(retryAfter, now: now), now.addingTimeInterval(120))
    }
}

@MainActor
final class StravaServiceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var secrets = MemorySecretStore()

    private func makeService(tokens: StravaTokens?, _ transport: StubTransport, sleep: @escaping (TimeInterval) async throws -> Void = { _ in }) throws -> StravaService {
        secrets = MemorySecretStore()
        if let tokens {
            secrets.set(String(decoding: try JSONEncoder().encode(tokens), as: UTF8.self), for: StravaService.Key.tokens)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "StravaServiceTests-\(UUID().uuidString)"))
        let service = StravaService(secrets: secrets, defaults: defaults, transport: transport, sleep: sleep, now: { [now] in now })
        service.clientID = "123"
        service.clientSecret = "shh"
        return service
    }

    private func tokens(expiringIn seconds: TimeInterval) -> StravaTokens {
        StravaTokens(accessToken: "A1", refreshToken: "R1", expiresAt: now.addingTimeInterval(seconds), athleteName: "Ola K")
    }

    private var upload: StravaUpload {
        StravaUpload(meta: SessionMeta(id: "run-1", kind: .run, start: now, rrUnit: .milliseconds), gpx: Data("<gpx/>".utf8))
    }

    private var storedTokens: StravaTokens? {
        secrets.string(for: StravaService.Key.tokens).flatMap { try? JSONDecoder().decode(StravaTokens.self, from: Data($0.utf8)) }
    }

    func testRefreshDecision() {
        XCTAssertFalse(tokens(expiringIn: 6 * 3600).needsRefresh(at: now))
        XCTAssertFalse(tokens(expiringIn: 16 * 60).needsRefresh(at: now))
        XCTAssertTrue(tokens(expiringIn: 14 * 60).needsRefresh(at: now))
        XCTAssertTrue(tokens(expiringIn: -60).needsRefresh(at: now))
    }

    func testValidTokenUploadsWithoutRefresh() async throws {
        let transport = StubTransport([.init(status: 201, body: processingJSON)])
        let service = try makeService(tokens: tokens(expiringIn: 3 * 3600), transport)
        let result = try await service.upload(upload)
        XCTAssertEqual(result, .processing(uploadID: 42))
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(transport.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer A1")
    }

    func testExpiringTokenIsRefreshedFirstAndRotated() async throws {
        let transport = StubTransport([
            .init(status: 200, body: tokenJSON(access: "A2", refresh: "R2", expiresAt: now.addingTimeInterval(6 * 3600))),
            .init(status: 201, body: processingJSON),
        ])
        let service = try makeService(tokens: tokens(expiringIn: 5 * 60), transport)
        _ = try await service.upload(upload)

        XCTAssertEqual(transport.requests.count, 2)
        let refresh = transport.requests[0]
        XCTAssertEqual(refresh.url?.absoluteString, "https://www.strava.com/oauth/token")
        XCTAssertEqual(refresh.httpMethod, "POST")
        XCTAssertEqual(refresh.bodyText, "client_id=123&client_secret=shh&grant_type=refresh_token&refresh_token=R1")
        XCTAssertEqual(transport.requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer A2")
        // Strava rotates the refresh token; the new one must be what's kept.
        XCTAssertEqual(storedTokens?.refreshToken, "R2")
        XCTAssertEqual(storedTokens?.athleteName, "Ola K")
    }

    func testConcurrentCallersShareOneRefresh() async throws {
        let transport = StubTransport([.init(status: 200, body: tokenJSON(access: "A2", refresh: "R2", expiresAt: now.addingTimeInterval(6 * 3600)))])
        let service = try makeService(tokens: tokens(expiringIn: -60), transport)
        async let first = service.accessToken()
        async let second = service.accessToken()
        let both = try await [first, second]
        XCTAssertEqual(both, ["A2", "A2"])
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testUnauthorizedRefreshesOnceAndRetries() async throws {
        let transport = StubTransport([
            .init(status: 401, body: #"{"message":"Authorization Error"}"#),
            .init(status: 200, body: tokenJSON(access: "A2", refresh: "R2", expiresAt: now.addingTimeInterval(6 * 3600))),
            .init(status: 201, body: processingJSON),
        ])
        let service = try makeService(tokens: tokens(expiringIn: 3 * 3600), transport)
        let result = try await service.upload(upload)
        XCTAssertEqual(result, .processing(uploadID: 42))
        XCTAssertEqual(transport.requests.map { $0.value(forHTTPHeaderField: "Authorization") ?? "" }, ["Bearer A1", "", "Bearer A2"])
        XCTAssertFalse(service.needsReconnect)
    }

    func testUnauthorizedTwiceNeedsReconnect() async throws {
        let transport = StubTransport([
            .init(status: 401),
            .init(status: 200, body: tokenJSON(access: "A2", refresh: "R2", expiresAt: now.addingTimeInterval(6 * 3600))),
            .init(status: 401),
        ])
        let service = try makeService(tokens: tokens(expiringIn: 3 * 3600), transport)
        await assertThrows(StravaError.reconnectNeeded) { _ = try await service.upload(self.upload) }
        XCTAssertTrue(service.needsReconnect)
        // Later uploads wait for a reconnect instead of hitting Strava again.
        await assertThrows(StravaError.reconnectNeeded) { _ = try await service.upload(self.upload) }
        XCTAssertEqual(transport.requests.count, 3)
    }

    func testRevokedRefreshTokenNeedsReconnect() async throws {
        let transport = StubTransport([.init(status: 400, body: #"{"message":"Bad Request","errors":[{"resource":"RefreshToken","field":"refresh_token","code":"invalid"}]}"#)])
        let service = try makeService(tokens: tokens(expiringIn: -60), transport)
        await assertThrows(StravaError.reconnectNeeded) { _ = try await service.upload(self.upload) }
        XCTAssertTrue(service.needsReconnect)
    }

    func testOfflineRefreshIsTransient() async throws {
        let transport = StubTransport()
        let service = try makeService(tokens: tokens(expiringIn: -60), transport)
        do {
            _ = try await service.upload(upload)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error is URLError)
            XCTAssertEqual(StravaSyncState.after(error), .queued)
        }
        XCTAssertFalse(service.needsReconnect)
        XCTAssertEqual(storedTokens?.refreshToken, "R1")
    }

    func testRateLimitBacksOff() async throws {
        let transport = StubTransport([.init(status: 429, headers: ["Retry-After": "600"]), .init(status: 201, body: processingJSON)])
        let service = try makeService(tokens: tokens(expiringIn: 3 * 3600), transport)
        let until = now.addingTimeInterval(600)
        await assertThrows(StravaError.rateLimited(until: until)) { _ = try await service.upload(self.upload) }
        XCTAssertTrue(service.isRateLimited)
        await assertThrows(StravaError.rateLimited(until: until)) { _ = try await service.upload(self.upload) }
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testUploadResponses() async throws {
        let transport = StubTransport([
            .init(status: 201, body: #"{"id":43,"error":"run-1.gpx duplicate of activity 555","status":"There was an error processing your activity.","activity_id":null}"#),
            .init(status: 400, body: #"{"id":44,"error":"The file is empty.","status":"There was an error processing your activity.","activity_id":null}"#),
            .init(status: 503, body: "Service Unavailable"),
        ])
        let service = try makeService(tokens: tokens(expiringIn: 3 * 3600), transport)
        let duplicate = try await service.upload(upload)
        XCTAssertEqual(duplicate, .duplicate(activityID: 555))
        let failed = try await service.upload(upload)
        XCTAssertEqual(failed, .failed("The file is empty."))
        do {
            _ = try await service.upload(upload)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(StravaSyncState.after(error), .queued)
        }
    }

    func testPollsWithBackoffUntilReady() async throws {
        let transport = StubTransport([
            .init(status: 200, body: processingJSON),
            .init(status: 200, body: processingJSON),
            .init(status: 200, body: #"{"id":42,"error":null,"status":"Your activity is ready.","activity_id":777}"#),
        ])
        let delays = DelayLog()
        let service = try makeService(tokens: tokens(expiringIn: 3 * 3600), transport, sleep: { delays.values.append($0) })
        let result = try await service.waitForActivity(uploadID: 42)
        XCTAssertEqual(result, .ready(activityID: 777))
        XCTAssertEqual(delays.values, [1, 2, 3])
        XCTAssertEqual(transport.requests.last?.url?.absoluteString, "https://www.strava.com/api/v3/uploads/42")
        XCTAssertEqual(transport.requests.last?.httpMethod, "GET")
    }

    func testPollingStopsAfterSchedule() async throws {
        let transport = StubTransport(Array(repeating: .init(status: 200, body: processingJSON), count: StravaService.pollDelays.count))
        let service = try makeService(tokens: tokens(expiringIn: 3 * 3600), transport)
        let result = try await service.waitForActivity(uploadID: 42)
        XCTAssertEqual(result, .processing(uploadID: 42))
        XCTAssertEqual(transport.requests.count, StravaService.pollDelays.count)
    }

    func testConnectExchangesCodeAndStoresTokens() async throws {
        let athlete = #","athlete":{"id":1,"firstname":"Ola","lastname":"K"},"scope":"read activity:write""#
        let transport = StubTransport([.init(status: 200, body: tokenJSON(access: "A1", refresh: "R1", expiresAt: now.addingTimeInterval(6 * 3600), athlete: athlete))])
        let service = try makeService(tokens: nil, transport)
        XCTAssertFalse(service.isConnected)
        let url = try service.authorizationURL()
        let state = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value)

        try await service.finishAuthorization(callback: URL(string: "pulse://localhost/strava?state=\(state)&code=C1&scope=read,activity:write")!)

        XCTAssertEqual(transport.requests[0].bodyText, "client_id=123&client_secret=shh&code=C1&grant_type=authorization_code")
        XCTAssertTrue(service.isConnected)
        XCTAssertEqual(service.athleteName, "Ola K")
        XCTAssertEqual(storedTokens?.accessToken, "A1")
        XCTAssertEqual(storedTokens?.expiresAt, Date(timeIntervalSince1970: Double(Int(now.timeIntervalSince1970) + 6 * 3600)))
    }

    func testConnectNeedsCredentials() throws {
        let service = try makeService(tokens: nil, StubTransport())
        service.clientSecret = ""
        XCTAssertThrowsError(try service.authorizationURL()) { XCTAssertEqual($0 as? StravaError, .notConfigured) }
    }

    func testDisconnectRevokesAndClearsTokens() async throws {
        let transport = StubTransport([.init(status: 200)])
        let service = try makeService(tokens: tokens(expiringIn: 3 * 3600), transport)
        await service.disconnect()

        let revoke = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(revoke.url?.absoluteString, "https://www.strava.com/oauth/revoke")
        XCTAssertEqual(revoke.value(forHTTPHeaderField: "Authorization"), "Basic \(Data("123:shh".utf8).base64EncodedString())")
        XCTAssertEqual(revoke.bodyText, "token=R1&token_type_hint=refresh_token")
        XCTAssertFalse(service.isConnected)
        XCTAssertNil(secrets.string(for: StravaService.Key.tokens))
        XCTAssertEqual(secrets.string(for: StravaService.Key.clientID), "123")
    }

    func testDisconnectOfflineStillClearsTokens() async throws {
        let service = try makeService(tokens: tokens(expiringIn: 3 * 3600), StubTransport())
        await service.disconnect()
        XCTAssertFalse(service.isConnected)
        XCTAssertNil(secrets.string(for: StravaService.Key.tokens))
    }

    private func assertThrows(_ expected: StravaError, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? StravaError, expected, file: file, line: line)
        }
    }
}

private final class DelayLog {
    var values: [TimeInterval] = []
}

final class StravaMetaTests: XCTestCase {
    private func store(withMeta json: String, id: String) throws -> SessionStore {
        let store = SessionStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try FileManager.default.createDirectory(at: store.folder(id), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: store.folder(id).appendingPathComponent("meta.json"))
        return store
    }

    /// meta.json as written before Strava support.
    func testOldMetaDecodes() throws {
        let id = "2026-10-01T07-10-00-run"
        let json = #"{"deviceName":"WHOOP 4C1234","disconnects":1,"end":"2026-10-01T07:45:12.250Z","id":"2026-10-01T07-10-00-run","isDemo":false,"kind":"run","pauses":[],"rrUnit":"milliseconds","savedToHealth":true,"start":"2026-10-01T07:10:00.000Z"}"#
        let meta = try XCTUnwrap(try store(withMeta: json, id: id).load(id))
        XCTAssertEqual(meta.id, id)
        XCTAssertTrue(meta.savedToHealth)
        XCTAssertNil(meta.stravaStatus)
        XCTAssertNil(meta.stravaState)
        XCTAssertNil(meta.stravaUploadID)
        XCTAssertNil(meta.stravaActivityID)
        XCTAssertNil(meta.stravaError)
    }

    func testUnknownStatusStillDecodes() throws {
        let id = "2026-10-02T07-10-00-run"
        let json = #"{"disconnects":0,"id":"2026-10-02T07-10-00-run","isDemo":false,"kind":"run","pauses":[],"rrUnit":"milliseconds","savedToHealth":false,"start":"2026-10-02T07:10:00Z","stravaStatus":"somethingNewer"}"#
        let meta = try XCTUnwrap(try store(withMeta: json, id: id).load(id))
        XCTAssertEqual(meta.stravaStatus, "somethingNewer")
        XCTAssertNil(meta.stravaState)
    }

    func testStravaFieldsRoundTrip() throws {
        let store = SessionStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        var meta = store.create(kind: .run, start: Date(timeIntervalSince1970: 1_800_000_000), deviceName: nil, rrUnit: .milliseconds, isDemo: false)
        meta.stravaState = .duplicate
        meta.stravaUploadID = 17_000_000_000
        meta.stravaActivityID = 555
        meta.stravaError = "note"
        store.save(meta)
        XCTAssertEqual(store.load(meta.id), meta)
        XCTAssertEqual(store.load(meta.id)?.stravaState, .duplicate)
    }
}

final class KeychainTests: XCTestCase {
    func testRoundTripAndDelete() {
        let keychain = Keychain(service: "pl.urbas.pulse.tests.\(UUID().uuidString)")
        XCTAssertNil(keychain.string(for: "k"))
        keychain.set("one", for: "k")
        XCTAssertEqual(keychain.string(for: "k"), "one")
        keychain.set("two", for: "k")
        XCTAssertEqual(keychain.string(for: "k"), "two")
        keychain.set(nil, for: "k")
        XCTAssertNil(keychain.string(for: "k"))
    }
}
