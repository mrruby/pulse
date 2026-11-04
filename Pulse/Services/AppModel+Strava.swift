import UIKit

/// Strava state of one run, stored in `SessionMeta.stravaStatus`.
enum StravaSyncState: String {
    /// Waiting to upload, e.g. the run ended without a signal.
    case queued
    /// Being sent, or the app was killed while sending.
    case uploading
    /// Strava has the file; waiting for the activity.
    case processing
    case uploaded
    /// Strava already had this run. Counts as uploaded.
    case duplicate
    /// Strava rejected the file. Only a manual retry sends it again.
    case failed
    /// Waiting for Strava to be connected again.
    case reconnect

    var isOnStrava: Bool { self == .uploaded || self == .duplicate }
    /// Picked up by the retry queue.
    var isPending: Bool { !isOnStrava && self != .failed }

    /// Where a run goes after an upload error.
    static func after(_ error: Error) -> StravaSyncState {
        switch error as? StravaError {
        case .notConfigured?, .notConnected?, .reconnectNeeded?, .missingPermission?:
            return .reconnect
        case .noGPSTrack?:
            return .failed
        case .server(let status, _)? where (400..<500).contains(status) && status != 408:
            return .failed
        default:
            // Offline, timeouts, Strava 5xx, rate limit.
            return .queued
        }
    }
}

extension SessionMeta {
    var stravaState: StravaSyncState? {
        get { stravaStatus.flatMap(StravaSyncState.init(rawValue:)) }
        set { stravaStatus = newValue?.rawValue }
    }
}

extension AppModel {
    func canUploadToStrava(_ meta: SessionMeta) -> Bool {
        meta.kind == .run && !meta.isDemo && meta.end != nil && (meta.runSummary?.track.count ?? 0) >= 2
    }

    var pendingStravaUploads: [SessionMeta] {
        sessions.filter { $0.stravaState?.isPending == true && canUploadToStrava($0) }
    }

    /// After a run is saved: upload it if Strava is connected and automatic uploads are on.
    func autoUploadToStrava(_ meta: SessionMeta) {
        guard strava.isConnected, strava.autoUpload, canUploadToStrava(meta) else { return }
        Task { await uploadToStrava(meta) }
    }

    @MainActor
    func connectStrava(callback: URL) async throws {
        try await strava.finishAuthorization(callback: callback)
        message = "Połączono ze Stravą" + (strava.athleteName.map { " jako \($0)" } ?? "")
        await retryStravaUploads()
    }

    /// Retries queued, interrupted and reconnect-blocked uploads, oldest first.
    /// Runs when the app becomes active and after connecting, since runs often end without a signal.
    @MainActor
    func retryStravaUploads() async {
        for meta in pendingStravaUploads.reversed() {
            guard strava.isConnected, !strava.needsReconnect, !strava.isRateLimited else { return }
            await uploadToStrava(meta, fromQueue: true)
        }
    }

    /// `fromQueue` retries stay quiet about failures and skip runs another pass has finished meanwhile.
    @MainActor
    func uploadToStrava(_ meta: SessionMeta, fromQueue: Bool = false) async {
        guard canUploadToStrava(meta), !strava.uploading.contains(meta.id), let current = store.load(meta.id),
              current.stravaState?.isOnStrava != true, !fromQueue || current.stravaState?.isPending == true else { return }
        strava.uploading.insert(meta.id)
        let backgroundTime = BackgroundTime(name: "Strava upload")
        defer {
            strava.uploading.remove(meta.id)
            backgroundTime.end()
        }
        do {
            var result: StravaUploadResult
            if let uploadID = current.stravaUploadID, current.stravaState != .failed {
                // Strava got the file on an earlier attempt; only ask how processing went.
                result = .processing(uploadID: uploadID)
            } else {
                updateStrava(meta.id) {
                    $0.stravaState = .uploading
                    $0.stravaError = nil
                }
                guard let url = gpxURL(for: current), let gpx = try? Data(contentsOf: url) else { throw StravaError.noGPSTrack }
                result = try await strava.upload(StravaUpload(meta: current, gpx: gpx))
            }
            if case .processing(let uploadID) = result {
                updateStrava(meta.id) {
                    $0.stravaState = .processing
                    $0.stravaUploadID = uploadID
                    $0.stravaError = nil
                }
                result = try await strava.waitForActivity(uploadID: uploadID)
            }
            record(result, for: meta.id)
        } catch {
            let state = StravaSyncState.after(error)
            let text = error is URLError ? "Brak połączenia ze Stravą. Bieg wyśle się przy następnym otwarciu aplikacji." : error.localizedDescription
            updateStrava(meta.id) {
                $0.stravaState = state
                $0.stravaError = text
                if state == .failed { $0.stravaUploadID = nil }
            }
            if !fromQueue { message = "Strava: \(text)" }
        }
    }

    @MainActor
    private func record(_ result: StravaUploadResult, for id: String) {
        updateStrava(id) { meta in
            meta.stravaError = nil
            switch result {
            case .ready(let activityID):
                meta.stravaState = .uploaded
                meta.stravaActivityID = activityID
            case .duplicate(let activityID):
                meta.stravaState = .duplicate
                meta.stravaActivityID = activityID ?? meta.stravaActivityID
            case .failed(let error):
                meta.stravaState = .failed
                meta.stravaError = error
                meta.stravaUploadID = nil
            case .processing:
                meta.stravaState = .processing
            }
        }
        switch result {
        case .ready: message = "Bieg jest już na Stravie"
        case .duplicate: message = "Ten bieg był już na Stravie"
        case .failed(let error): message = "Strava: \(error)"
        case .processing: message = "Strava jeszcze przetwarza bieg"
        }
    }

    /// Changes only the Strava fields of the latest meta.json, so a parallel Apple Health save isn't overwritten.
    @MainActor
    private func updateStrava(_ id: String, _ change: (inout SessionMeta) -> Void) {
        guard var meta = store.load(id) else { return }
        change(&meta)
        store.save(meta)
        reload()
    }
}

/// Extra time from iOS, so an upload started just before the phone is locked can finish.
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    @MainActor
    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.end() }
    }

    @MainActor
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
