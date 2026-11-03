import CoreLocation
import Foundation

/// GPS for runs. Preview mode shows signal quality before a run; recording mode keeps
/// updates flowing with the screen locked (When-In-Use + background location mode).
final class LocationService: NSObject, CLLocationManagerDelegate {
    var onLocation: ((LocationSample) -> Void)?
    var onAuthorization: ((CLAuthorizationStatus) -> Void)?

    private let manager = CLLocationManager()
    private var backgroundSession: AnyObject?
    private(set) var isRecording = false

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
    }

    var authorization: CLAuthorizationStatus { manager.authorizationStatus }

    func requestAuthorization() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    func startPreview() {
        requestAuthorization()
        manager.startUpdatingLocation()
    }

    func stopPreview() {
        guard !isRecording else { return }
        manager.stopUpdatingLocation()
    }

    func startRecording() {
        requestAuthorization()
        isRecording = true
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        if #available(iOS 17.0, *) {
            backgroundSession = CLBackgroundActivitySession()
        }
        manager.startUpdatingLocation()
    }

    func stopRecording() {
        isRecording = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        if #available(iOS 17.0, *) {
            (backgroundSession as? CLBackgroundActivitySession)?.invalidate()
        }
        backgroundSession = nil
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for location in locations {
            // Skip cached fixes delivered on start-up.
            guard abs(location.timestamp.timeIntervalSinceNow) < 10 else { continue }
            onLocation?(LocationSample(
                t: location.timestamp,
                lat: location.coordinate.latitude,
                lon: location.coordinate.longitude,
                alt: location.altitude,
                hAcc: location.horizontalAccuracy,
                vAcc: location.verticalAccuracy,
                speed: location.speed
            ))
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onAuthorization?(manager.authorizationStatus)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
