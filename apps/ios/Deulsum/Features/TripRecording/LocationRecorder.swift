@preconcurrency import CoreLocation
import Foundation
import TripCore

enum LocationAuthorization: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted
}

enum LocationRecorderSignal: Equatable, Sendable {
    case authorizationChanged(LocationAuthorization, at: Date)
    case servicesDisabled(at: Date)
    case paused(at: Date)
    case resumed(at: Date)
    case temporarilyUnavailable(at: Date)
    case failed(at: Date)
}

struct CapturedLocation: Equatable, Sendable {
    let observedAt: Date
    let receivedAt: Date
    let latitude: Double
    let longitude: Double
    let horizontalAccuracy: Double
    let source: LocationSource
}

@MainActor
protocol LocationRecording: AnyObject {
    var authorization: LocationAuthorization { get }
    var onLocations: ((UUID, [CapturedLocation]) -> Void)? { get set }
    var onSignal: ((UUID, LocationRecorderSignal) -> Void)? { get set }

    func prepare(sessionToken: UUID)
    func requestWhenInUseAuthorization()
    func startUpdatingLocation()
    func stopUpdatingLocation()
}

@MainActor
final class CoreLocationRecorder: NSObject, LocationRecording {
    var onLocations: ((UUID, [CapturedLocation]) -> Void)?
    var onSignal: ((UUID, LocationRecorderSignal) -> Void)?

    private var manager: CLLocationManager
    private var sessionToken: UUID?
    private var isUpdating = false

    override init() {
        manager = CLLocationManager()
        super.init()
        configureManager()
    }

    private func configureManager() {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
    }

    var authorization: LocationAuthorization {
        Self.authorization(from: manager.authorizationStatus)
    }

    func prepare(sessionToken: UUID) {
        guard !isUpdating else { return }
        self.sessionToken = sessionToken
        manager.delegate = nil
        manager = CLLocationManager()
        configureManager()
    }

    func requestWhenInUseAuthorization() {
        guard sessionToken != nil, authorization == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
    }

    func startUpdatingLocation() {
        guard let token = sessionToken, !isUpdating else { return }
        guard CLLocationManager.locationServicesEnabled() else {
            onSignal?(token, .servicesDisabled(at: Date()))
            return
        }
        guard authorization == .authorized else { return }

        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        isUpdating = true
    }

    func stopUpdatingLocation() {
        if isUpdating {
            manager.stopUpdatingLocation()
        }
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        isUpdating = false
        sessionToken = nil
    }
}

extension CoreLocationRecorder: @preconcurrency CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard let token = sessionToken else { return }
        onSignal?(
            token,
            .authorizationChanged(Self.authorization(from: manager.authorizationStatus), at: Date())
        )
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let token = sessionToken else { return }
        let receivedAt = Date()
        let source: LocationSource
#if targetEnvironment(simulator)
        source = .coreLocationSimulator
#else
        source = .coreLocationDevice
#endif
        let captured = locations.map {
            CapturedLocation(
                observedAt: $0.timestamp,
                receivedAt: receivedAt,
                latitude: $0.coordinate.latitude,
                longitude: $0.coordinate.longitude,
                horizontalAccuracy: $0.horizontalAccuracy,
                source: source
            )
        }
        onLocations?(token, captured)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard let token = sessionToken else { return }
        if let locationError = error as? CLError, locationError.code == .locationUnknown {
            onSignal?(token, .temporarilyUnavailable(at: Date()))
        } else if let locationError = error as? CLError, locationError.code == .denied {
            onSignal?(token, .authorizationChanged(.denied, at: Date()))
        } else {
            onSignal?(token, .failed(at: Date()))
        }
    }

    func locationManagerDidPauseLocationUpdates(_ manager: CLLocationManager) {
        guard let token = sessionToken else { return }
        onSignal?(token, .paused(at: Date()))
    }

    func locationManagerDidResumeLocationUpdates(_ manager: CLLocationManager) {
        guard let token = sessionToken else { return }
        onSignal?(token, .resumed(at: Date()))
    }

    private static func authorization(from status: CLAuthorizationStatus) -> LocationAuthorization {
        switch status {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .authorizedAlways, .authorizedWhenInUse: .authorized
        @unknown default: .restricted
        }
    }
}

#if DEBUG
@MainActor
final class DeterministicLocationRecorder: LocationRecording {
    var authorization: LocationAuthorization = .authorized
    var onLocations: ((UUID, [CapturedLocation]) -> Void)?
    var onSignal: ((UUID, LocationRecorderSignal) -> Void)?

    private var sessionToken: UUID?
    private var hasEmitted = false

    func prepare(sessionToken: UUID) {
        self.sessionToken = sessionToken
        hasEmitted = false
    }

    func requestWhenInUseAuthorization() {
        guard let sessionToken else { return }
        onSignal?(sessionToken, .authorizationChanged(.authorized, at: Date()))
    }

    func startUpdatingLocation() {
        guard let sessionToken, !hasEmitted else { return }
        hasEmitted = true
        let receivedAt = Date()
        onLocations?(
            sessionToken,
            [
                CapturedLocation(
                    observedAt: receivedAt,
                    receivedAt: receivedAt,
                    latitude: 37.5665,
                    longitude: 126.978,
                    horizontalAccuracy: 5,
                    source: .uiTest
                ),
            ]
        )
    }

    func stopUpdatingLocation() {
        sessionToken = nil
    }
}
#endif
