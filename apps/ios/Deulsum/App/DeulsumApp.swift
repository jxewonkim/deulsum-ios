import SwiftUI

@main
struct DeulsumApp: App {
    @StateObject private var recordingCoordinator: TripRecordingCoordinator

    @MainActor
    init() {
        let environment = AppEnvironment.live()
        let locationRecorder: any LocationRecording
        switch environment.locationImplementation {
        case .coreLocation:
            locationRecorder = CoreLocationRecorder()
#if DEBUG
        case .deterministicStub:
            locationRecorder = DeterministicLocationRecorder()
#endif
        }
        let referenceCoordinator: TripPublicObservationReferenceCoordinator
#if DEBUG
        if environment.shouldUsePublicObservationReferenceUITestFixture {
            let configuration = PublicObservationReferenceConfiguration(
                baseURL: URL(string: "https://ui-test.invalid")!,
                regionID: "ui-test-region"
            )
            referenceCoordinator = TripPublicObservationReferenceCoordinator(
                configurationState: .configured(configuration),
                client: UITestPublicObservationReferenceClient()
            )
        } else {
            referenceCoordinator = TripPublicObservationReferenceCoordinator(
                configurationState: environment.publicObservationReferenceConfiguration
            )
        }
#else
        referenceCoordinator = TripPublicObservationReferenceCoordinator(
            configurationState: environment.publicObservationReferenceConfiguration
        )
#endif
        _recordingCoordinator = StateObject(
            wrappedValue: TripRecordingCoordinator(
                store: environment.store,
                reopenStore: environment.reopenStore,
                locationRecorder: locationRecorder,
                captureOrigin: environment.captureOrigin,
                shouldSeedSegmentFixture: environment.shouldSeedSegmentFixture,
                shouldSeedRouteTemplateFixture: environment.shouldSeedRouteTemplateFixture,
                shouldSeedOutdoorScenarioFixture: environment.shouldSeedOutdoorScenarioFixture,
                shouldSeedDailyReportFixture: environment.shouldSeedDailyReportFixture,
                publicObservationReference: referenceCoordinator
            )
        )
    }

    var body: some Scene {
        WindowGroup {
            DeulsumRootView(coordinator: recordingCoordinator)
        }
    }
}

@MainActor
private struct DeulsumRootView: View {
    private enum Tab: Hashable {
        case records
        case demo
    }

    @ObservedObject var coordinator: TripRecordingCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: Tab = .records

    var body: some View {
        TabView(selection: $selection) {
            NavigationStack {
                TripRecordingScreen(
                    state: coordinator.viewState,
                    actionProvider: { coordinator.actions },
                    segmentEditor: coordinator.segmentEditor,
                    routeTemplates: coordinator.routeTemplates,
                    exposureReport: coordinator.exposureReport,
                    publicObservationReference: coordinator.publicObservationReference,
                    outdoorStationScenario: coordinator.outdoorStationScenario,
                    calculationHistory: coordinator.calculationHistory,
                    dailyReport: coordinator.dailyReport
                )
            }
            .tabItem {
                Label("기록", systemImage: "figure.walk")
                    .accessibilityIdentifier("records-tab")
            }
            .tag(Tab.records)

            ExposureSummaryScreen()
                .tabItem {
                    Label("데모", systemImage: "flask")
                        .accessibilityIdentifier("demo-tab")
                }
                .tag(Tab.demo)
        }
        .task {
            await coordinator.load()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await coordinator.retryStoreAccess() }
            } else {
                coordinator.sceneDidBecomeInactive()
            }
        }
    }
}
