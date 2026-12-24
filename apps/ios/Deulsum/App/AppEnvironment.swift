import Foundation
import TripCore

struct AppEnvironment {
    enum LocationImplementation {
        case coreLocation
#if DEBUG
        case deterministicStub
#endif
    }

    let store: Result<any TripStore, Error>
    let reopenStore: @MainActor () -> Result<any TripStore, Error>
    let captureOrigin: CaptureOrigin
    let locationImplementation: LocationImplementation
    let shouldSeedSegmentFixture: Bool
    let shouldSeedRouteTemplateFixture: Bool
    let shouldSeedOutdoorScenarioFixture: Bool
    let shouldSeedDailyReportFixture: Bool
    let publicObservationReferenceConfiguration: PublicObservationReferenceConfigurationState
    let shouldUsePublicObservationReferenceUITestFixture: Bool

    @MainActor
    static func live(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> AppEnvironment {
        let referenceConfiguration = PublicObservationReferenceConfiguration.load(
            environment: environment,
            infoDictionary: Bundle.main.infoDictionary ?? [:]
        )
        let applicationSupport: URL
        do {
            applicationSupport = try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        } catch {
            return AppEnvironment(
                store: .failure(error),
                reopenStore: { Self.live(arguments: arguments, environment: environment, fileManager: fileManager).store },
                captureOrigin: Self.defaultOrigin,
                locationImplementation: .coreLocation,
                shouldSeedSegmentFixture: false,
                shouldSeedRouteTemplateFixture: false,
                shouldSeedOutdoorScenarioFixture: false,
                shouldSeedDailyReportFixture: false,
                publicObservationReferenceConfiguration: referenceConfiguration,
                shouldUsePublicObservationReferenceUITestFixture: false
            )
        }

        let isUITesting: Bool
        let storeDirectory: URL
#if DEBUG
        isUITesting = arguments.contains("--ui-testing")
        if isUITesting {
            do {
                storeDirectory = try uiTestStoreDirectory(
                    applicationSupport: applicationSupport,
                    rawID: environment["DEULSUM_UI_TEST_STORE_ID"]
                )
            } catch {
                return AppEnvironment(
                    store: .failure(error),
                    reopenStore: {
                        Self.live(
                            arguments: arguments,
                            environment: environment,
                            fileManager: fileManager
                        ).store
                    },
                    captureOrigin: .uiTest,
                    locationImplementation: .coreLocation,
                    shouldSeedSegmentFixture: false,
                    shouldSeedRouteTemplateFixture: false,
                    shouldSeedOutdoorScenarioFixture: false,
                    shouldSeedDailyReportFixture: false,
                    publicObservationReferenceConfiguration: referenceConfiguration,
                    shouldUsePublicObservationReferenceUITestFixture: false
                )
            }
        } else {
            storeDirectory = applicationSupport
                .appendingPathComponent("Deulsum", isDirectory: true)
                .appendingPathComponent("TripRecords", isDirectory: true)
        }
#else
        isUITesting = false
        storeDirectory = applicationSupport
            .appendingPathComponent("Deulsum", isDirectory: true)
            .appendingPathComponent("TripRecords", isDirectory: true)
#endif

        let databaseURL = storeDirectory.appendingPathComponent("trips.sqlite3")
#if DEBUG
        if isUITesting, arguments.contains("--ui-test-reset-store") {
            do {
                if fileManager.fileExists(atPath: storeDirectory.path) {
                    try fileManager.removeItem(at: storeDirectory)
                }
            } catch {
                return AppEnvironment(
                    store: .failure(error),
                    reopenStore: { Self.live(arguments: arguments, environment: environment, fileManager: fileManager).store },
                    captureOrigin: .uiTest,
                    locationImplementation: .coreLocation,
                    shouldSeedSegmentFixture: false,
                    shouldSeedRouteTemplateFixture: false,
                    shouldSeedOutdoorScenarioFixture: false,
                    shouldSeedDailyReportFixture: false,
                    publicObservationReferenceConfiguration: referenceConfiguration,
                    shouldUsePublicObservationReferenceUITestFixture: false
                )
            }
        }
        let usesStub = isUITesting && arguments.contains("--ui-location-stub")
        let origin: CaptureOrigin = usesStub
            ? .uiTest
            : (arguments.contains("--ui-location-core") ? Self.defaultOrigin : (isUITesting ? .uiTest : Self.defaultOrigin))
        let location: LocationImplementation = usesStub ? .deterministicStub : .coreLocation
#else
        let origin = Self.defaultOrigin
        let location: LocationImplementation = .coreLocation
#endif
        let openStore: @MainActor () -> Result<any TripStore, Error> = {
            Result { try ProtectedTripStore(databaseURL: databaseURL) }
        }
        let shouldSeedRouteTemplateFixture = isUITesting
            && arguments.contains("--ui-test-seed-route-templates")
        let shouldSeedOutdoorScenarioFixture = isUITesting
            && arguments.contains("--ui-test-outdoor-scenario")
        let shouldSeedDailyReportFixture = isUITesting
            && arguments.contains("--ui-test-daily-report")
#if DEBUG
        let shouldUsePublicObservationReferenceUITestFixture = isUITesting
            && arguments.contains("--ui-test-public-observation-reference")
#else
        let shouldUsePublicObservationReferenceUITestFixture = false
#endif
        return AppEnvironment(
            store: openStore(),
            reopenStore: openStore,
            captureOrigin: origin,
            locationImplementation: location,
            shouldSeedSegmentFixture: isUITesting
                && (arguments.contains("--ui-test-seed-segments") || shouldSeedRouteTemplateFixture),
            shouldSeedRouteTemplateFixture: shouldSeedRouteTemplateFixture,
            shouldSeedOutdoorScenarioFixture: shouldSeedOutdoorScenarioFixture,
            shouldSeedDailyReportFixture: shouldSeedDailyReportFixture,
            publicObservationReferenceConfiguration: referenceConfiguration,
            shouldUsePublicObservationReferenceUITestFixture: shouldUsePublicObservationReferenceUITestFixture
        )
    }

    private static var defaultOrigin: CaptureOrigin {
#if targetEnvironment(simulator)
        .simulator
#else
        .device
#endif
    }

#if DEBUG
    static func uiTestStoreDirectory(applicationSupport: URL, rawID: String?) throws -> URL {
        let identifier: String
        if rawID == nil {
            identifier = "default"
        } else if rawID == "default" {
            identifier = "default"
        } else if let rawID, let uuid = UUID(uuidString: rawID), !rawID.isEmpty {
            identifier = uuid.uuidString.lowercased()
        } else {
            throw TripStoreError.invalidIdentifier
        }

        let testRoot = applicationSupport
            .appendingPathComponent("DeulsumUITests", isDirectory: true)
            .standardizedFileURL
        let candidate = testRoot
            .appendingPathComponent(identifier, isDirectory: true)
            .standardizedFileURL
        guard candidate.deletingLastPathComponent().standardizedFileURL == testRoot else {
            throw TripStoreError.invalidIdentifier
        }
        return candidate
    }
#endif
}
