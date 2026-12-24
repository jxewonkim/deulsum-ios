import Foundation
import SQLite3
import XCTest
import TripCore
@testable import Deulsum

@MainActor
final class TripRecordingCoordinatorTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testDailyReportParentActionsCannotReopenOrDismissAnotherSession() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let coordinator = makeCoordinator(
            store: store,
            location: LocationRecorderSpy(authorization: .notDetermined),
            clock: TestClock(start)
        )
        await coordinator.load()

        let firstParentActions = coordinator.actions
        firstParentActions.openDailyReport()
        await waitUntil { coordinator.dailyReport.viewState.status == .ready }
        XCTAssertTrue(coordinator.dailyReport.viewState.isPresented)
        let firstDailyActions = coordinator.dailyReport.actions
        let firstState = coordinator.dailyReport.viewState

        firstParentActions.openDailyReport()
        XCTAssertEqual(coordinator.dailyReport.viewState, firstState)
        firstDailyActions.close()
        XCTAssertFalse(coordinator.dailyReport.viewState.isPresented)

        let secondParentActions = coordinator.actions
        secondParentActions.openDailyReport()
        await waitUntil { coordinator.dailyReport.viewState.status == .ready }
        let secondState = coordinator.dailyReport.viewState
        XCTAssertTrue(secondState.isPresented)

        firstDailyActions.close()
        firstParentActions.openDailyReport()
        XCTAssertEqual(coordinator.dailyReport.viewState, secondState)

        coordinator.sceneDidBecomeInactive()
        XCTAssertEqual(coordinator.dailyReport.viewState.status, .needsRefresh)
        XCTAssertNil(coordinator.dailyReport.viewState.result)
    }

    func testManualStartCompleteDetailAndDeleteReflectCommittedStore() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let location = LocationRecorderSpy(authorization: .notDetermined)
        let clock = TestClock(start)
        let coordinator = makeCoordinator(store: store, location: location, clock: clock)

        await coordinator.load()
        await coordinator.start(wantsGPS: false)

        XCTAssertEqual(coordinator.viewState.active?.state, .recording)
        XCTAssertEqual(coordinator.viewState.active?.recordingMode, "수동")
        XCTAssertEqual(coordinator.viewState.active?.sampleCount, 0)
        XCTAssertEqual(location.authorizationRequestCount, 0)
        XCTAssertEqual(location.startCount, 0)

        clock.value = start.addingTimeInterval(60)
        await coordinator.endActiveTrip()

        XCTAssertNil(coordinator.viewState.active)
        let completed = try XCTUnwrap(coordinator.viewState.trips.first)
        XCTAssertEqual(completed.state, .completed)
        XCTAssertEqual(completed.durationText, "1분 0초")
        coordinator.actions.selectTrip(completed.id)
        XCTAssertEqual(coordinator.viewState.detail?.id, completed.id)

        await coordinator.deleteTrip(id: completed.id)
        XCTAssertTrue(coordinator.viewState.trips.isEmpty)
        XCTAssertNil(coordinator.viewState.detail)
    }

    func testAuthorizedGPSPersistsSampleAndLateOldSessionCallbackIsIgnored() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let location = LocationRecorderSpy(authorization: .authorized)
        let clock = TestClock(start)
        let coordinator = makeCoordinator(store: store, location: location, clock: clock)

        await coordinator.load()
        await coordinator.start(wantsGPS: true)
        let token = try XCTUnwrap(location.preparedToken)
        XCTAssertEqual(location.startCount, 1)

        location.emit(
            token: token,
            locations: [
                CapturedLocation(
                    observedAt: start.addingTimeInterval(1),
                    receivedAt: start.addingTimeInterval(2),
                    latitude: 37.5,
                    longitude: 127,
                    horizontalAccuracy: 5,
                    source: .uiTest
                ),
            ]
        )
        await waitUntil { coordinator.viewState.active?.sampleCount == 1 }
        XCTAssertEqual(coordinator.viewState.active?.sampleCount, 1)

        clock.value = start.addingTimeInterval(10)
        await coordinator.endActiveTrip()
        XCTAssertNil(coordinator.viewState.active)
        location.emit(
            token: token,
            locations: [
                CapturedLocation(
                    observedAt: start.addingTimeInterval(3),
                    receivedAt: start.addingTimeInterval(4),
                    latitude: 37.6,
                    longitude: 127.1,
                    horizontalAccuracy: 4,
                    source: .uiTest
                ),
            ]
        )
        await Task.yield()
        XCTAssertEqual(coordinator.viewState.trips.first?.sampleCount, 1)
        XCTAssertGreaterThanOrEqual(location.stopCount, 1)
    }

    func testLoadRecoversRecordingAsInterruptedWithoutStartingLocation() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        _ = try await store.startTrip(
            StartTripCommand(
                id: "persisted-trip",
                startedAt: start,
                recordingMode: .gps,
                captureOrigin: .uiTest,
                eventId: "persisted-start"
            )
        )
        _ = try await store.checkpoint(
            tripId: "persisted-trip",
            at: start.addingTimeInterval(10)
        )
        let location = LocationRecorderSpy(authorization: .authorized)
        let clock = TestClock(start.addingTimeInterval(30))
        let coordinator = makeCoordinator(store: store, location: location, clock: clock)

        await coordinator.load()

        XCTAssertEqual(coordinator.viewState.active?.state, .interrupted)
        XCTAssertEqual(coordinator.viewState.active?.recordingMode, "GPS 위치")
        XCTAssertEqual(coordinator.viewState.active?.gapCount, 1)
        XCTAssertEqual(location.startCount, 0)

        clock.value = start.addingTimeInterval(40)
        await coordinator.resume(wantsGPS: false)
        XCTAssertEqual(coordinator.viewState.active?.state, .recording)
        XCTAssertEqual(coordinator.viewState.active?.recordingMode, "수동")
        XCTAssertEqual(location.startCount, 0)
    }

    func testPermissionDenialStopsGPSAndKeepsManualTimeRecording() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let location = LocationRecorderSpy(authorization: .notDetermined)
        let clock = TestClock(start)
        let coordinator = makeCoordinator(store: store, location: location, clock: clock)

        await coordinator.load()
        await coordinator.start(wantsGPS: true)
        let token = try XCTUnwrap(location.preparedToken)
        XCTAssertEqual(location.authorizationRequestCount, 1)
        XCTAssertEqual(coordinator.viewState.active?.recordingMode, "수동")

        clock.value = start.addingTimeInterval(1)
        location.authorization = .denied
        location.emit(token: token, signal: .authorizationChanged(.denied, at: clock.value))
        await waitUntil {
            coordinator.viewState.gpsStatusText.contains("권한 없이 수동")
        }

        XCTAssertEqual(coordinator.viewState.active?.state, .recording)
        XCTAssertEqual(coordinator.viewState.active?.recordingMode, "수동")
        XCTAssertGreaterThanOrEqual(location.stopCount, 1)
    }

    func testPersistentProtectionFailureNeverPresentsStartAsSuccessful() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        let protector = FailingAfterOpenProtector()
        let protected = try ProtectedTripStore(store: base, protector: protector)
        let location = LocationRecorderSpy(authorization: .authorized)
        let coordinator = makeCoordinator(
            store: protected,
            location: location,
            clock: TestClock(start)
        )

        await coordinator.load()
        await coordinator.start(wantsGPS: true)

        XCTAssertNotNil(coordinator.viewState.errorMessage)
        XCTAssertNotEqual(coordinator.viewState.active?.state, .recording)
        XCTAssertEqual(location.startCount, 0)
        XCTAssertGreaterThanOrEqual(location.stopCount, 1)
        let persisted = try await base.fetchActiveTrip()
        XCTAssertEqual(persisted?.state, .recording)
    }

    func testCompletionProtectionFailureKeepsActiveUIUntilExactRetryIsSecured() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        let protected = try ProtectedTripStore(
            store: base,
            protector: FailOnceProtector(failingCall: 3)
        )
        let location = LocationRecorderSpy(authorization: .notDetermined)
        let clock = TestClock(start)
        let coordinator = makeCoordinator(store: protected, location: location, clock: clock)

        await coordinator.load()
        await coordinator.start(wantsGPS: false)
        XCTAssertEqual(coordinator.viewState.active?.state, .recording)

        clock.value = start.addingTimeInterval(60)
        await coordinator.endActiveTrip()
        XCTAssertNotNil(coordinator.viewState.errorMessage)
        XCTAssertNotNil(coordinator.viewState.active)

        await coordinator.endActiveTrip()
        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertNil(coordinator.viewState.active)
        XCTAssertEqual(coordinator.viewState.trips.first?.state, .completed)
    }

    func testTransientReadFailureCanRetryTheSameOpenStore() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        let store = ControllableTripStore(base: base, activeFetchFailures: 1)
        let coordinator = makeCoordinator(
            store: store,
            location: LocationRecorderSpy(authorization: .notDetermined),
            clock: TestClock(start)
        )

        await coordinator.load()
        XCTAssertNotNil(coordinator.viewState.errorMessage)

        await coordinator.retryStoreAccess()
        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertFalse(coordinator.viewState.isLoading)
        XCTAssertTrue(coordinator.viewState.trips.isEmpty)
    }

    func testSceneActiveRetryDoesNotInterruptLiveRecordingSession() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let location = LocationRecorderSpy(authorization: .authorized)
        let coordinator = makeCoordinator(
            store: store,
            location: location,
            clock: TestClock(start)
        )

        await coordinator.load()
        await coordinator.start(wantsGPS: true)
        XCTAssertEqual(coordinator.viewState.active?.state, .recording)
        XCTAssertEqual(location.startCount, 1)

        await coordinator.retryStoreAccess()

        XCTAssertEqual(coordinator.viewState.active?.state, .recording)
        XCTAssertEqual(location.startCount, 1)
        XCTAssertEqual(location.stopCount, 0)
        let persisted = try await store.fetchActiveTrip()
        XCTAssertEqual(persisted?.state, .recording)
    }

    func testFailedInterruptTransactionKeepsExactCommandPendingUntilRetry() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        let protected = try ProtectedTripStore(
            store: base,
            protector: FailOnceProtector(failingCall: 2)
        )
        try executeSQLite(
            at: database.url,
            sql: """
            CREATE TRIGGER synthetic_interrupt_failure
            BEFORE UPDATE OF state ON trips
            WHEN NEW.state = 'interrupted'
            BEGIN SELECT RAISE(FAIL, 'synthetic interrupt transaction failure'); END
            """
        )
        let coordinator = makeCoordinator(
            store: protected,
            location: LocationRecorderSpy(authorization: .notDetermined),
            clock: TestClock(start)
        )

        await coordinator.load()
        await coordinator.start(wantsGPS: false)

        XCTAssertNotNil(coordinator.viewState.errorMessage)
        XCTAssertEqual(coordinator.viewState.active?.state, .interrupted)
        let persistedBeforeRetry = try await base.fetchActiveTrip()
        XCTAssertEqual(persistedBeforeRetry?.state, .recording)

        try executeSQLite(at: database.url, sql: "DROP TRIGGER synthetic_interrupt_failure")
        await coordinator.retryStoreAccess()

        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertEqual(coordinator.viewState.active?.state, .interrupted)
        let loadedDetails = try await base.fetchTripDetails(id: coordinator.viewState.active!.id)
        let details = try XCTUnwrap(loadedDetails)
        XCTAssertEqual(
            details.sessionEvents.filter { $0.reason == .storageFailure && $0.kind == .interruption }.count,
            1
        )
    }

    func testPauseWithoutResumeIsClosedWhenTripEnds() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let location = LocationRecorderSpy(authorization: .authorized)
        let clock = TestClock(start)
        let coordinator = makeCoordinator(store: store, location: location, clock: clock)

        await coordinator.load()
        await coordinator.start(wantsGPS: true)
        let token = try XCTUnwrap(location.preparedToken)
        let pausedAt = start.addingTimeInterval(10)
        clock.value = pausedAt
        location.emit(token: token, signal: .paused(at: pausedAt))
        await waitUntil { coordinator.viewState.gpsStatusText.contains("일시 중단") }

        let endedAt = start.addingTimeInterval(30)
        clock.value = endedAt
        await coordinator.endActiveTrip()

        let completed = try XCTUnwrap(coordinator.viewState.trips.first)
        XCTAssertEqual(completed.state, .completed)
        let loadedDetails = try await store.fetchTripDetails(id: completed.id)
        let details = try XCTUnwrap(loadedDetails)
        XCTAssertTrue(details.sessionEvents.contains {
            $0.reason == .osPaused && $0.gapStartedAt == pausedAt && $0.gapEndedAt == endedAt
        })
    }

    func testPauseWithoutResumeIsClosedBeforePermissionDenialSwitchesToManual() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let location = LocationRecorderSpy(authorization: .authorized)
        let clock = TestClock(start)
        let coordinator = makeCoordinator(store: store, location: location, clock: clock)

        await coordinator.load()
        await coordinator.start(wantsGPS: true)
        let token = try XCTUnwrap(location.preparedToken)
        let pausedAt = start.addingTimeInterval(10)
        clock.value = pausedAt
        location.emit(token: token, signal: .paused(at: pausedAt))
        await waitUntil { coordinator.viewState.gpsStatusText.contains("일시 중단") }

        let deniedAt = start.addingTimeInterval(20)
        clock.value = deniedAt
        location.authorization = .denied
        location.emit(token: token, signal: .authorizationChanged(.denied, at: deniedAt))
        await waitUntil { coordinator.viewState.gpsStatusText.contains("권한 없이 수동") }

        let active = try XCTUnwrap(coordinator.viewState.active)
        XCTAssertEqual(active.state, .recording)
        XCTAssertEqual(active.recordingMode, "수동")
        let loadedDetails = try await store.fetchTripDetails(id: active.id)
        let details = try XCTUnwrap(loadedDetails)
        XCTAssertTrue(details.sessionEvents.contains {
            $0.reason == .osPaused && $0.gapStartedAt == pausedAt && $0.gapEndedAt == deniedAt
        })
    }

    func testFailedPauseGapTransactionIsRetriedBeforeInterruption() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let location = LocationRecorderSpy(authorization: .authorized)
        let coordinator = TripRecordingCoordinator(
            store: .success(store),
            locationRecorder: location,
            captureOrigin: .uiTest,
            now: Date.init
        )

        await coordinator.load()
        await coordinator.start(wantsGPS: true)
        let token = try XCTUnwrap(location.preparedToken)
        let pausedAt = Date()
        location.emit(token: token, signal: .paused(at: pausedAt))
        await waitUntil { coordinator.viewState.gpsStatusText.contains("일시 중단") }
        try executeSQLite(
            at: database.url,
            sql: """
            CREATE TRIGGER synthetic_gap_failure
            BEFORE INSERT ON session_events
            WHEN NEW.gap_started_at IS NOT NULL
            BEGIN SELECT RAISE(FAIL, 'synthetic gap transaction failure'); END
            """
        )

        await coordinator.endActiveTrip()
        XCTAssertNotNil(coordinator.viewState.errorMessage)
        let persistedBeforeRetry = try await store.fetchActiveTrip()
        XCTAssertEqual(persistedBeforeRetry?.state, .recording)

        try executeSQLite(at: database.url, sql: "DROP TRIGGER synthetic_gap_failure")
        await coordinator.retryStoreAccess()

        XCTAssertNil(coordinator.viewState.errorMessage)
        let active = try XCTUnwrap(coordinator.viewState.active)
        XCTAssertEqual(active.state, .interrupted)
        let loadedDetails = try await store.fetchTripDetails(id: active.id)
        let details = try XCTUnwrap(loadedDetails)
        let pausedGap = try XCTUnwrap(details.sessionEvents.first {
            $0.reason == .osPaused
                && $0.gapStartedAt?.timeIntervalSince1970 == pausedAt.timeIntervalSince1970
                && $0.gapEndedAt != nil
        })
        let interruption = try XCTUnwrap(details.sessionEvents.first {
            $0.reason == .storageFailure && $0.kind == .interruption
        })
        XCTAssertEqual(interruption.occurredAt, pausedGap.gapEndedAt)
    }

    func testPausedActiveDeleteCommitWithProtectionFailureReconcilesAsDeleted() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        let protected = try ProtectedTripStore(
            store: base,
            protector: FailOnceProtector(failingCall: 6)
        )
        let location = LocationRecorderSpy(authorization: .authorized)
        let clock = TestClock(start)
        let coordinator = makeCoordinator(store: protected, location: location, clock: clock)

        await coordinator.load()
        await coordinator.start(wantsGPS: true)
        let token = try XCTUnwrap(location.preparedToken)
        clock.value = start.addingTimeInterval(10)
        location.emit(token: token, signal: .paused(at: clock.value))
        await waitUntil { coordinator.viewState.gpsStatusText.contains("일시 중단") }
        let tripID = try XCTUnwrap(coordinator.viewState.active?.id)

        clock.value = start.addingTimeInterval(20)
        await coordinator.deleteTrip(id: tripID)
        XCTAssertNotNil(coordinator.viewState.errorMessage)
        let persistedAfterDelete = try await base.fetchTripDetails(id: tripID)
        XCTAssertNil(persistedAfterDelete)

        await coordinator.retryStoreAccess()
        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertNil(coordinator.viewState.active)
        XCTAssertTrue(coordinator.viewState.trips.isEmpty)
    }

    func testReportOpenIsBlockedWhileTripDeletionIsInFlight() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        _ = try await base.startTrip(
            StartTripCommand(
                id: "delete-report-trip",
                startedAt: start,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "delete-report-start"
            )
        )
        _ = try await base.completeTrip(
            tripId: "delete-report-trip",
            at: start.addingTimeInterval(60),
            eventId: "delete-report-complete"
        )
        let store = ControllableTripStore(base: base)
        let referenceLoader = CountingPublicObservationReferenceLoader()
        let referenceCoordinator = TripPublicObservationReferenceCoordinator(
            configurationState: .configured(
                PublicObservationReferenceConfiguration(
                    baseURL: URL(string: "https://reference.test")!,
                    regionID: "test-region"
                )
            ),
            client: referenceLoader
        )
        let coordinator = TripRecordingCoordinator(
            store: .success(store),
            locationRecorder: LocationRecorderSpy(authorization: .notDetermined),
            captureOrigin: .uiTest,
            publicObservationReference: referenceCoordinator,
            now: { self.start.addingTimeInterval(61) }
        )
        await coordinator.load()
        coordinator.actions.selectTrip("delete-report-trip")
        coordinator.actions.openReport("delete-report-trip")
        await waitUntil { coordinator.exposureReport.viewState.status == .ready }
        coordinator.actions.loadPublicReference("delete-report-trip")
        await waitUntil { coordinator.publicObservationReference.viewState.status == .available }
        var referenceCallCount = await referenceLoader.callCount()
        XCTAssertEqual(referenceCallCount, 1)
        await store.prepareBlockedDelete()

        let deletion = Task { await coordinator.deleteTrip(id: "delete-report-trip") }
        await store.waitUntilDeleteIsBlocked()
        XCTAssertTrue(coordinator.viewState.isLoading)
        XCTAssertNil(coordinator.viewState.detail)
        XCTAssertFalse(coordinator.viewState.trips.contains { $0.id == "delete-report-trip" })

        coordinator.actions.openReport("delete-report-trip")
        coordinator.actions.retryReport()
        coordinator.actions.loadPublicReference("delete-report-trip")
        coordinator.actions.retryPublicReference()
        for _ in 0..<20 { await Task.yield() }

        XCTAssertEqual(coordinator.exposureReport.viewState.status, .idle)
        XCTAssertNil(coordinator.exposureReport.viewState.report)
        XCTAssertEqual(coordinator.publicObservationReference.viewState.status, .idle)
        XCTAssertNil(coordinator.publicObservationReference.viewState.result)
        referenceCallCount = await referenceLoader.callCount()
        XCTAssertEqual(referenceCallCount, 1)

        await store.releaseDelete()
        await deletion.value
        XCTAssertTrue(coordinator.viewState.trips.isEmpty)
    }

    func testDeniedManualTripKeepsLocalReportsAvailableAcrossOfflineFailureAndRetry() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let location = LocationRecorderSpy(authorization: .denied)
        let clock = TestClock(CalculationHistoryTestFixture.start)
        let loader = ControlledPublicObservationReferenceLoader()
        let reference = TripPublicObservationReferenceCoordinator(
            configurationState: .configured(
                PublicObservationReferenceConfiguration(
                    baseURL: URL(string: "https://reference.test")!,
                    regionID: "test-region"
                )
            ),
            client: loader
        )
        let coordinator = TripRecordingCoordinator(
            store: .success(store),
            locationRecorder: location,
            captureOrigin: .uiTest,
            publicObservationReference: reference,
            now: { clock.value }
        )

        await coordinator.load()
        await coordinator.start(wantsGPS: true)
        XCTAssertEqual(coordinator.viewState.active?.recordingMode, "수동")
        XCTAssertTrue(coordinator.viewState.gpsStatusText.contains("권한 없이 수동"))
        XCTAssertEqual(location.authorizationRequestCount, 0)
        XCTAssertEqual(location.startCount, 0)

        clock.value = CalculationHistoryTestFixture.end
        await coordinator.endActiveTrip()
        let completed = try XCTUnwrap(coordinator.viewState.trips.first)
        XCTAssertEqual(completed.state, .completed)
        XCTAssertEqual(completed.recordingMode, "수동")
        XCTAssertEqual(completed.sampleCount, 0)
        XCTAssertGreaterThanOrEqual(location.stopCount, 1)
        let completedDetailsValue = try await store.fetchTripDetails(id: completed.id)
        let completedDetails = try XCTUnwrap(completedDetailsValue)
        XCTAssertTrue(completedDetails.sessionEvents.contains { $0.reason == .authorizationDenied })

        let historyValue = try await store.fetchTripCalculationHistory(tripId: completed.id)
        let history = try XCTUnwrap(historyValue)
        let storedReport = try CalculationHistoryTestFixture.report(
            trip: history.trip,
            segmentRevision: history.segmentRevision
        )
        _ = try await store.saveTripCalculation(
            OutdoorStationScenarioArchiveCodec().makeSaveCommand(
                report: storedReport,
                history: history,
                createdAt: CalculationHistoryTestFixture.end.addingTimeInterval(10)
            )
        )
        let publicResult = try await UITestPublicObservationReferenceClient().fetch(
            tripStartedAt: history.trip.startedAt,
            tripEndedAt: try XCTUnwrap(history.trip.endedAt)
        )

        coordinator.actions.selectTrip(completed.id)
        coordinator.actions.openReport(completed.id)
        await waitUntil { coordinator.exposureReport.viewState.status == .ready }
        let readyReportState = coordinator.exposureReport.viewState
        let selectedDetail = coordinator.viewState.detail

        coordinator.actions.loadPublicReference(completed.id)
        await loader.waitUntilRequestCount(1)
        await loader.fail(
            request: 0,
            with: PublicObservationReferenceClientError.transportUnavailable
        )
        await waitUntil { reference.viewState.status == .failure }
        XCTAssertEqual(reference.viewState.status, .failure)
        XCTAssertEqual(
            reference.viewState.message,
            "실외 관측 참고 자료를 불러오지 못했습니다. 잠시 후 다시 시도해 주세요."
        )
        XCTAssertEqual(coordinator.exposureReport.viewState, readyReportState)
        XCTAssertEqual(coordinator.viewState.detail, selectedDetail)

        coordinator.actions.openCalculationHistory(completed.id)
        await waitUntil { coordinator.calculationHistory.viewState.status == .ready }
        XCTAssertEqual(
            coordinator.calculationHistory.viewState.items.map(\.id),
            [storedReport.inputId]
        )
        coordinator.calculationHistory.actions.close()
        XCTAssertFalse(coordinator.calculationHistory.viewState.isPresented)

        coordinator.actions.openDailyReport()
        await waitUntil { coordinator.dailyReport.viewState.status == .ready }
        let dailyTrip = try XCTUnwrap(
            coordinator.dailyReport.viewState.result?.trips.first(where: { $0.id == completed.id })
        )
        XCTAssertEqual(dailyTrip.histories.map(\.id), [storedReport.inputId])
        coordinator.dailyReport.actions.close()

        coordinator.actions.retryPublicReference()
        await loader.waitUntilRequestCount(2)
        await loader.succeed(request: 1, with: publicResult)
        await waitUntil {
            reference.viewState.status == .available
                && coordinator.outdoorStationScenario.viewState.status == .ready
        }

        XCTAssertEqual(reference.viewState.result?.tripID, completed.id)
        XCTAssertEqual(coordinator.exposureReport.viewState, readyReportState)
        XCTAssertEqual(coordinator.viewState.detail, selectedDetail)
        let persistedHistory = try await store.fetchTripCalculationHistory(tripId: completed.id)
        XCTAssertEqual(persistedHistory?.histories.map(\.inputId), [storedReport.inputId])
    }

    func testPublicReferenceLifecycleDropsSupersededSuccessAndFailureAcrossReportContexts() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        _ = try await store.startTrip(
            StartTripCommand(
                id: "reference-trip-a",
                startedAt: start,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "reference-start-a"
            )
        )
        _ = try await store.completeTrip(
            tripId: "reference-trip-a",
            at: start.addingTimeInterval(60),
            eventId: "reference-complete-a"
        )
        _ = try await store.startTrip(
            StartTripCommand(
                id: "reference-trip-b",
                startedAt: start.addingTimeInterval(120),
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "reference-start-b"
            )
        )
        _ = try await store.completeTrip(
            tripId: "reference-trip-b",
            at: start.addingTimeInterval(180),
            eventId: "reference-complete-b"
        )
        let loader = ControlledPublicObservationReferenceLoader()
        let reference = TripPublicObservationReferenceCoordinator(
            configurationState: .configured(
                PublicObservationReferenceConfiguration(
                    baseURL: URL(string: "https://reference.test")!,
                    regionID: "test-region"
                )
            ),
            client: loader
        )
        let coordinator = TripRecordingCoordinator(
            store: .success(store),
            locationRecorder: LocationRecorderSpy(authorization: .notDetermined),
            captureOrigin: .uiTest,
            publicObservationReference: reference,
            now: { self.start.addingTimeInterval(181) }
        )
        let resultA = try await UITestPublicObservationReferenceClient().fetch(
            tripStartedAt: start,
            tripEndedAt: start.addingTimeInterval(60)
        )
        let resultB = try await UITestPublicObservationReferenceClient().fetch(
            tripStartedAt: start.addingTimeInterval(120),
            tripEndedAt: start.addingTimeInterval(180)
        )

        await coordinator.load()
        coordinator.actions.selectTrip("reference-trip-a")
        coordinator.actions.openReport("reference-trip-a")
        await waitUntil { coordinator.exposureReport.viewState.status == .ready }

        coordinator.actions.loadPublicReference("reference-trip-a")
        await loader.waitUntilRequestCount(1)
        coordinator.actions.loadPublicReference("reference-trip-a")
        await loader.waitUntilRequestCount(2)
        await loader.succeed(request: 1, with: resultA)
        await waitUntil {
            reference.viewState.status == .available
                && coordinator.outdoorStationScenario.viewState.status == .ready
        }
        XCTAssertEqual(reference.viewState.result?.tripID, "reference-trip-a")
        coordinator.outdoorStationScenario.actions.setAgeText("21")
        let refreshedState = coordinator.outdoorStationScenario.viewState

        await loader.succeed(request: 0, with: resultA)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(coordinator.outdoorStationScenario.viewState, refreshedState)

        coordinator.actions.loadPublicReference("reference-trip-b")
        coordinator.actions.openReport("reference-trip-b")
        coordinator.actions.openSegments("reference-trip-b")
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(coordinator.outdoorStationScenario.viewState, refreshedState)
        XCTAssertEqual(coordinator.viewState.detail?.id, "reference-trip-a")

        coordinator.actions.openReport("reference-trip-a")
        await waitUntil {
            coordinator.exposureReport.viewState.status == .ready
                && reference.viewState.status == .idle
        }
        coordinator.actions.loadPublicReference("reference-trip-a")
        await loader.waitUntilRequestCount(3)
        coordinator.actions.selectTrip("reference-trip-b")
        await loader.fail(request: 2, with: PublicObservationReferenceClientError.transportUnavailable)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(reference.viewState.status, .idle)
        XCTAssertNil(reference.viewState.result)

        coordinator.actions.openReport("reference-trip-b")
        await waitUntil { coordinator.exposureReport.viewState.status == .ready }
        coordinator.actions.loadPublicReference("reference-trip-b")
        await loader.waitUntilRequestCount(4)
        coordinator.actions.closeDetail()
        await loader.succeed(request: 3, with: resultB)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(reference.viewState.status, .idle)
        XCTAssertNil(reference.viewState.result)

        coordinator.actions.selectTrip("reference-trip-b")
        coordinator.actions.openReport("reference-trip-b")
        await waitUntil { coordinator.exposureReport.viewState.status == .ready }
        coordinator.actions.loadPublicReference("reference-trip-b")
        await loader.waitUntilRequestCount(5)
        coordinator.actions.openSegments("reference-trip-b")
        await loader.succeed(request: 4, with: resultB)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(reference.viewState.status, .idle)
        XCTAssertNil(reference.viewState.result)
        XCTAssertNil(coordinator.viewState.detail)

        coordinator.actions.selectTrip("reference-trip-b")
        coordinator.actions.openReport("reference-trip-b")
        await waitUntil { coordinator.exposureReport.viewState.status == .ready }
        coordinator.actions.loadPublicReference("reference-trip-b")
        await loader.waitUntilRequestCount(6)
        await loader.succeed(request: 5, with: resultB)
        await waitUntil { coordinator.outdoorStationScenario.viewState.status == .ready }
        coordinator.outdoorStationScenario.actions.setAgeText("21")
        let tripBState = coordinator.outdoorStationScenario.viewState

        coordinator.actions.openReport("reference-trip-a")
        coordinator.actions.loadPublicReference("reference-trip-a")
        coordinator.actions.openSegments("reference-trip-a")
        for _ in 0..<20 { await Task.yield() }

        XCTAssertEqual(coordinator.outdoorStationScenario.viewState, tripBState)
        XCTAssertEqual(coordinator.viewState.detail?.id, "reference-trip-b")
    }

    func testLatePublicObservationResultCannotRestoreDeletedTripChildren() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        _ = try await completedTrip(in: store, id: "d16-late-reference", startedAt: start)
        let loader = ControlledPublicObservationReferenceLoader()
        let reference = TripPublicObservationReferenceCoordinator(
            configurationState: .configured(
                PublicObservationReferenceConfiguration(
                    baseURL: URL(string: "https://reference.test")!,
                    regionID: "test-region"
                )
            ),
            client: loader
        )
        let coordinator = TripRecordingCoordinator(
            store: .success(store),
            locationRecorder: LocationRecorderSpy(authorization: .notDetermined),
            captureOrigin: .uiTest,
            publicObservationReference: reference,
            now: { self.start.addingTimeInterval(61) }
        )
        let result = try await UITestPublicObservationReferenceClient().fetch(
            tripStartedAt: start,
            tripEndedAt: start.addingTimeInterval(60)
        )
        await coordinator.load()
        coordinator.actions.selectTrip("d16-late-reference")
        coordinator.actions.openReport("d16-late-reference")
        await waitUntil { coordinator.exposureReport.viewState.status == .ready }
        coordinator.actions.loadPublicReference("d16-late-reference")
        await loader.waitUntilRequestCount(1)

        await coordinator.deleteTrip(id: "d16-late-reference")
        await loader.succeed(request: 0, with: result)
        for _ in 0..<20 { await Task.yield() }

        XCTAssertTrue(coordinator.viewState.trips.isEmpty)
        XCTAssertNil(coordinator.viewState.detail)
        XCTAssertEqual(reference.viewState.status, .idle)
        XCTAssertNil(reference.viewState.result)
        XCTAssertEqual(coordinator.outdoorStationScenario.viewState.status, .idle)
    }

    func testProtectionFailureLatchBlocksReadsUntilProtectionRecovers() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        let protection = RecoverableProtectionState()
        let protected = try ProtectedTripStore(
            store: base,
            protector: RecoverableProtector(state: protection)
        )
        let clock = TestClock(start)
        let coordinator = makeCoordinator(
            store: protected,
            location: LocationRecorderSpy(authorization: .notDetermined),
            clock: clock
        )

        await coordinator.load()
        await coordinator.start(wantsGPS: false)
        protection.setFailureEnabled(true)
        clock.value = start.addingTimeInterval(60)
        await coordinator.endActiveTrip()

        XCTAssertNotNil(coordinator.viewState.errorMessage)
        let persistedTrips = try await base.fetchTrips()
        XCTAssertEqual(persistedTrips.first?.state, .completed)

        await coordinator.retryStoreAccess()
        XCTAssertNotNil(coordinator.viewState.errorMessage)
        XCTAssertNotNil(coordinator.viewState.active)

        protection.setFailureEnabled(false)
        await coordinator.retryStoreAccess()
        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertNil(coordinator.viewState.active)
        XCTAssertEqual(coordinator.viewState.trips.first?.state, .completed)
    }

    func testClockRollbackRejectsCompletionWithoutFalseStorageInterruption() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let clock = TestClock(start)
        let coordinator = makeCoordinator(
            store: store,
            location: LocationRecorderSpy(authorization: .notDetermined),
            clock: clock
        )

        await coordinator.load()
        await coordinator.start(wantsGPS: false)
        let tripID = try XCTUnwrap(coordinator.viewState.active?.id)
        _ = try await store.checkpoint(tripId: tripID, at: start.addingTimeInterval(100))

        clock.value = start.addingTimeInterval(50)
        await coordinator.endActiveTrip()
        XCTAssertNotNil(coordinator.viewState.errorMessage)
        XCTAssertEqual(coordinator.viewState.active?.state, .interrupted)
        let loadedRejectedDetails = try await store.fetchTripDetails(id: tripID)
        let rejectedDetails = try XCTUnwrap(loadedRejectedDetails)
        XCTAssertEqual(rejectedDetails.trip.state, .recording)
        XCTAssertFalse(rejectedDetails.sessionEvents.contains { $0.reason == .storageFailure })

        clock.value = start.addingTimeInterval(120)
        await coordinator.endActiveTrip()
        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertNil(coordinator.viewState.active)
        let loadedCompletedDetails = try await store.fetchTripDetails(id: tripID)
        let completedDetails = try XCTUnwrap(loadedCompletedDetails)
        XCTAssertEqual(completedDetails.trip.state, .completed)
        XCTAssertFalse(completedDetails.sessionEvents.contains { $0.reason == .storageFailure })
    }

    func testPausedGapRemainsOpenAcrossClockRollbackUntilValidResumeBoundary() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let location = LocationRecorderSpy(authorization: .authorized)
        let clock = TestClock(start)
        let coordinator = makeCoordinator(store: store, location: location, clock: clock)

        await coordinator.load()
        await coordinator.start(wantsGPS: true)
        let token = try XCTUnwrap(location.preparedToken)
        let pausedAt = start.addingTimeInterval(10)
        clock.value = pausedAt
        location.emit(token: token, signal: .paused(at: pausedAt))
        await waitUntil { coordinator.viewState.gpsStatusText.contains("일시 중단") }
        let tripID = try XCTUnwrap(coordinator.viewState.active?.id)
        _ = try await store.checkpoint(tripId: tripID, at: start.addingTimeInterval(100))

        clock.value = start.addingTimeInterval(50)
        await coordinator.endActiveTrip()
        XCTAssertNotNil(coordinator.viewState.errorMessage)
        XCTAssertEqual(coordinator.viewState.active?.state, .interrupted)
        let loadedAfterRollback = try await store.fetchTripDetails(id: tripID)
        let afterRollback = try XCTUnwrap(loadedAfterRollback)
        XCTAssertEqual(afterRollback.trip.state, .recording)
        XCTAssertFalse(afterRollback.sessionEvents.contains { $0.gapEndedAt != nil })

        let validResume = start.addingTimeInterval(120)
        clock.value = validResume
        await coordinator.resume(wantsGPS: false)
        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertEqual(coordinator.viewState.active?.state, .recording)
        let loadedResumed = try await store.fetchTripDetails(id: tripID)
        let resumed = try XCTUnwrap(loadedResumed)
        XCTAssertEqual(resumed.trip.state, .recording)
        let gaps = resumed.sessionEvents.filter { $0.gapEndedAt != nil }
        XCTAssertTrue(gaps.contains { $0.gapStartedAt == pausedAt && $0.gapEndedAt == validResume })
        XCTAssertFalse(gaps.contains { $0.gapEndedAt == start.addingTimeInterval(50) })
        XCTAssertTrue(resumed.sessionEvents.contains {
            $0.kind == .interruption && $0.reason == .awaitingUserResume
        })
        XCTAssertFalse(resumed.sessionEvents.contains { $0.reason == .storageFailure })
    }

    func testStoppedPresentationCanResumeAfterClockRecovers() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let location = LocationRecorderSpy(authorization: .notDetermined)
        let clock = TestClock(start)
        let coordinator = makeCoordinator(store: store, location: location, clock: clock)

        await coordinator.load()
        await coordinator.start(wantsGPS: false)
        let tripID = try XCTUnwrap(coordinator.viewState.active?.id)
        _ = try await store.checkpoint(tripId: tripID, at: start.addingTimeInterval(100))

        clock.value = start.addingTimeInterval(50)
        await coordinator.endActiveTrip()
        XCTAssertEqual(coordinator.viewState.active?.state, .interrupted)

        clock.value = start.addingTimeInterval(120)
        await coordinator.resume(wantsGPS: false)
        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertEqual(coordinator.viewState.active?.state, .recording)
        XCTAssertEqual(coordinator.viewState.active?.recordingMode, "수동")

        let loadedDetails = try await store.fetchTripDetails(id: tripID)
        let details = try XCTUnwrap(loadedDetails)
        XCTAssertTrue(details.sessionEvents.contains {
            $0.kind == .interruption && $0.reason == .awaitingUserResume
        })
        XCTAssertFalse(details.sessionEvents.contains { $0.reason == .storageFailure })
    }

    func testStalePendingBoundaryIsDiscardedAfterTransientFetchFailure() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        let store = ControllableTripStore(base: base)
        let location = LocationRecorderSpy(authorization: .authorized)
        let clock = TestClock(start)
        let coordinator = makeCoordinator(store: store, location: location, clock: clock)

        await coordinator.load()
        await coordinator.start(wantsGPS: true)
        let token = try XCTUnwrap(location.preparedToken)
        let pausedAt = start.addingTimeInterval(10)
        clock.value = pausedAt
        location.emit(token: token, signal: .paused(at: pausedAt))
        await waitUntil { coordinator.viewState.gpsStatusText.contains("일시 중단") }
        let tripID = try XCTUnwrap(coordinator.viewState.active?.id)
        _ = try await base.checkpoint(tripId: tripID, at: start.addingTimeInterval(100))
        await store.failNextActiveFetch()

        clock.value = start.addingTimeInterval(50)
        await coordinator.endActiveTrip()
        XCTAssertNotNil(coordinator.viewState.errorMessage)
        XCTAssertEqual(coordinator.viewState.active?.state, .interrupted)

        clock.value = start.addingTimeInterval(120)
        await coordinator.retryStoreAccess()
        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertEqual(coordinator.viewState.active?.state, .interrupted)
        await coordinator.endActiveTrip()

        XCTAssertNil(coordinator.viewState.active)
        let loadedDetails = try await base.fetchTripDetails(id: tripID)
        let details = try XCTUnwrap(loadedDetails)
        XCTAssertEqual(details.trip.state, .completed)
        XCTAssertTrue(details.sessionEvents.contains {
            $0.reason == .osPaused
                && $0.gapStartedAt == pausedAt
                && $0.gapEndedAt == start.addingTimeInterval(120)
        })
        XCTAssertFalse(details.sessionEvents.contains { $0.reason == .storageFailure })
    }

    func testLateOldSignalFailureCannotStopResumedSessionForSameTrip() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        let store = ControllableTripStore(base: base)
        let location = LocationRecorderSpy(authorization: .authorized)
        let clock = TestClock(start)
        let coordinator = makeCoordinator(store: store, location: location, clock: clock)

        await coordinator.load()
        await coordinator.start(wantsGPS: true)
        let oldToken = try XCTUnwrap(location.preparedToken)
        await store.prepareLateUnavailableFailureAndAppendFailure()
        clock.value = start.addingTimeInterval(10)
        location.emit(token: oldToken, signal: .temporarilyUnavailable(at: clock.value))
        await store.waitUntilUnavailableEventIsBlocked()

        location.emit(
            token: oldToken,
            locations: [
                CapturedLocation(
                    observedAt: start.addingTimeInterval(1),
                    receivedAt: start.addingTimeInterval(2),
                    latitude: 37.5,
                    longitude: 127,
                    horizontalAccuracy: 5,
                    source: .uiTest
                ),
            ]
        )
        await waitUntil { coordinator.viewState.active?.state == .interrupted }
        XCTAssertNotNil(coordinator.viewState.errorMessage)

        clock.value = start.addingTimeInterval(20)
        await coordinator.retryStoreAccess()
        XCTAssertNil(coordinator.viewState.errorMessage)
        await coordinator.resume(wantsGPS: false)
        XCTAssertEqual(coordinator.viewState.active?.state, .recording)
        let stopCountAfterResume = location.stopCount

        await store.releaseUnavailableFailure()
        for _ in 0..<20 { await Task.yield() }

        XCTAssertEqual(coordinator.viewState.active?.state, .recording)
        XCTAssertEqual(coordinator.viewState.active?.recordingMode, "수동")
        XCTAssertEqual(location.stopCount, stopCountAfterResume)
        XCTAssertNil(coordinator.viewState.errorMessage)
    }

    func testPostCommitTripDeleteReconcilesReadOnlyAndPreservesRecreatedID() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        _ = try await completedTrip(in: base, id: "d16-trip", startedAt: start)
        let oldHistoryValue = try await base.fetchTripCalculationHistory(tripId: "d16-trip")
        let oldHistory = try XCTUnwrap(oldHistoryValue)
        let store = ControllableTripStore(base: base)
        let coordinator = makeCoordinator(
            store: store,
            location: LocationRecorderSpy(authorization: .notDetermined),
            clock: TestClock(start.addingTimeInterval(61))
        )
        await coordinator.load()
        coordinator.actions.selectTrip("d16-trip")
        await store.failNextTripDeleteAfterCommit()

        await coordinator.deleteTrip(id: "d16-trip")

        XCTAssertTrue(coordinator.viewState.isLoading)
        XCTAssertNotNil(coordinator.viewState.errorMessage)
        XCTAssertFalse(coordinator.viewState.trips.contains { $0.id == "d16-trip" })
        let deletedDetails = try await base.fetchTripDetails(id: "d16-trip")
        XCTAssertNil(deletedDetails)
        coordinator.actions.requestDeleteAll()
        coordinator.actions.requestDeleteTrip("d16-trip")
        XCTAssertFalse(coordinator.viewState.confirmDeleteAll)

        _ = try await completedTrip(
            in: base,
            id: "d16-trip",
            startedAt: start.addingTimeInterval(120)
        )
        let recreatedHistoryValue = try await base.fetchTripCalculationHistory(tripId: "d16-trip")
        let recreatedHistory = try XCTUnwrap(recreatedHistoryValue)
        XCTAssertNotEqual(recreatedHistory.context.generation, oldHistory.context.generation)

        await coordinator.retryStoreAccess()

        XCTAssertFalse(coordinator.viewState.isLoading)
        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertEqual(coordinator.viewState.trips.map(\.id), ["d16-trip"])
        let preservedDetails = try await base.fetchTripDetails(id: "d16-trip")
        let tripDeleteCount = await store.tripDeleteCount()
        XCTAssertNotNil(preservedDetails)
        XCTAssertEqual(tripDeleteCount, 1)
    }

    func testInactivePostCommitDeleteAllReconcilesReadOnlyAndPreservesNewRows() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        _ = try await completedTrip(in: base, id: "d16-before-all", startedAt: start)
        let store = ControllableTripStore(base: base)
        let coordinator = makeCoordinator(
            store: store,
            location: LocationRecorderSpy(authorization: .notDetermined),
            clock: TestClock(start.addingTimeInterval(61))
        )
        await coordinator.load()
        coordinator.sceneDidBecomeInactive()
        await store.failNextDeleteAllAfterCommit()

        await coordinator.deleteAll()

        XCTAssertTrue(coordinator.viewState.isLoading)
        XCTAssertNotNil(coordinator.viewState.errorMessage)
        XCTAssertTrue(coordinator.viewState.trips.isEmpty)
        let deletedTrips = try await base.fetchTrips()
        XCTAssertTrue(deletedTrips.isEmpty)
        _ = try await completedTrip(
            in: base,
            id: "d16-after-all",
            startedAt: start.addingTimeInterval(120)
        )

        await coordinator.retryStoreAccess()

        XCTAssertFalse(coordinator.viewState.isLoading)
        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertEqual(coordinator.viewState.trips.map(\.id), ["d16-after-all"])
        let preservedDetails = try await base.fetchTripDetails(id: "d16-after-all")
        let deleteAllCount = await store.deleteAllCount()
        XCTAssertNotNil(preservedDetails)
        XCTAssertEqual(deleteAllCount, 1)
    }

    func testRetainedDestructiveActionsCannotDeleteAnotherTripOrConfirmNewPurge() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        _ = try await completedTrip(in: base, id: "d16-action-a", startedAt: start)
        _ = try await completedTrip(
            in: base,
            id: "d16-action-b",
            startedAt: start.addingTimeInterval(120)
        )
        let store = ControllableTripStore(base: base)
        let coordinator = makeCoordinator(
            store: store,
            location: LocationRecorderSpy(authorization: .notDetermined),
            clock: TestClock(start.addingTimeInterval(181))
        )
        await coordinator.load()

        coordinator.actions.selectTrip("d16-action-a")
        let staleTripActions = coordinator.actions
        coordinator.actions.selectTrip("d16-action-b")
        staleTripActions.requestDeleteTrip("d16-action-a")
        for _ in 0..<20 { await Task.yield() }
        let tripsAfterStaleIndividual = try await base.fetchTrips()
        let tripDeleteCount = await store.tripDeleteCount()
        XCTAssertEqual(tripsAfterStaleIndividual.count, 2)
        XCTAssertEqual(tripDeleteCount, 0)

        coordinator.actions.closeDetail()
        coordinator.actions.requestDeleteAll()
        XCTAssertTrue(coordinator.viewState.confirmDeleteAll)
        let staleConfirmationID = try XCTUnwrap(coordinator.viewState.deleteAllConfirmationID)
        let staleConfirmation = coordinator.actions
        staleConfirmation.cancelDeleteAll(staleConfirmationID)
        coordinator.actions.requestDeleteAll()
        XCTAssertTrue(coordinator.viewState.confirmDeleteAll)
        let currentConfirmationID = try XCTUnwrap(coordinator.viewState.deleteAllConfirmationID)

        staleConfirmation.confirmDeleteAll(staleConfirmationID)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(coordinator.viewState.confirmDeleteAll)
        let tripsAfterStaleConfirmation = try await base.fetchTrips()
        let staleDeleteAllCount = await store.deleteAllCount()
        XCTAssertEqual(tripsAfterStaleConfirmation.count, 2)
        XCTAssertEqual(staleDeleteAllCount, 0)

        coordinator.actions.confirmDeleteAll(currentConfirmationID)
        await waitUntil { coordinator.viewState.trips.isEmpty }
        let finalDeleteAllCount = await store.deleteAllCount()
        XCTAssertEqual(finalDeleteAllCount, 1)
    }

    func testRetainedSameTripConfirmationCannotDeleteAfterCancelOrReconfirmation() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        _ = try await completedTrip(in: base, id: "d16-same-trip", startedAt: start)
        let store = ControllableTripStore(base: base)
        let coordinator = makeCoordinator(
            store: store,
            location: LocationRecorderSpy(authorization: .notDetermined),
            clock: TestClock(start.addingTimeInterval(61))
        )
        await coordinator.load()
        coordinator.actions.selectTrip("d16-same-trip")

        coordinator.actions.requestDeleteTrip("d16-same-trip")
        XCTAssertEqual(coordinator.viewState.deleteTripConfirmationID, "d16-same-trip")
        let staleConfirmation = coordinator.actions
        staleConfirmation.cancelDeleteTrip()
        XCTAssertNil(coordinator.viewState.deleteTripConfirmationID)

        staleConfirmation.confirmDeleteTrip()
        for _ in 0..<20 { await Task.yield() }
        var persistedTrip = try await base.fetchTripDetails(id: "d16-same-trip")
        XCTAssertNotNil(persistedTrip)
        var deleteCount = await store.tripDeleteCount()
        XCTAssertEqual(deleteCount, 0)

        coordinator.actions.requestDeleteTrip("d16-same-trip")
        XCTAssertEqual(coordinator.viewState.deleteTripConfirmationID, "d16-same-trip")
        let currentConfirmation = coordinator.actions
        staleConfirmation.confirmDeleteTrip()
        for _ in 0..<20 { await Task.yield() }

        XCTAssertEqual(coordinator.viewState.deleteTripConfirmationID, "d16-same-trip")
        persistedTrip = try await base.fetchTripDetails(id: "d16-same-trip")
        XCTAssertNotNil(persistedTrip)
        deleteCount = await store.tripDeleteCount()
        XCTAssertEqual(deleteCount, 0)

        currentConfirmation.confirmDeleteTrip()
        XCTAssertNil(coordinator.viewState.detail)
        await waitUntil { coordinator.viewState.trips.isEmpty }
        deleteCount = await store.tripDeleteCount()
        XCTAssertEqual(deleteCount, 1)
    }

    func testPreCommitDeleteFailureHidesOnlyTargetUntilReadOnlyReconciliationRestoresIt() async throws {
        let database = try TestDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        _ = try await completedTrip(in: base, id: "d16-delete-target", startedAt: start)
        _ = try await completedTrip(
            in: base,
            id: "d16-delete-other",
            startedAt: start.addingTimeInterval(120)
        )
        let store = ControllableTripStore(base: base)
        let coordinator = makeCoordinator(
            store: store,
            location: LocationRecorderSpy(authorization: .notDetermined),
            clock: TestClock(start.addingTimeInterval(181))
        )
        await coordinator.load()
        coordinator.actions.selectTrip("d16-delete-target")
        await store.failNextTripDeleteBeforeCommit()

        await coordinator.deleteTrip(id: "d16-delete-target")

        XCTAssertTrue(coordinator.viewState.isLoading)
        XCTAssertNil(coordinator.viewState.detail)
        XCTAssertEqual(coordinator.viewState.trips.map(\.id), ["d16-delete-other"])
        let persistedTarget = try await base.fetchTripDetails(id: "d16-delete-target")
        XCTAssertNotNil(persistedTarget)

        await coordinator.retryStoreAccess()

        XCTAssertFalse(coordinator.viewState.isLoading)
        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertEqual(
            Set(coordinator.viewState.trips.map(\.id)),
            ["d16-delete-target", "d16-delete-other"]
        )
        XCTAssertNotNil(coordinator.viewState.trips.first { $0.id == "d16-delete-target" })
    }

    func testCorruptCalculationHeaderDoesNotBlockListIndividualDeleteOrPurge() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let corruptTrip = try await completedTrip(
            in: store,
            id: "d16-corrupt-history",
            startedAt: CalculationHistoryTestFixture.start,
            duration: CalculationHistoryTestFixture.end.timeIntervalSince(
                CalculationHistoryTestFixture.start
            )
        )
        _ = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: corruptTrip.id,
                operationId: "d16-corrupt-segments",
                expectedSegmentRevision: 0,
                editedAt: CalculationHistoryTestFixture.end,
                segments: [
                    TripSegmentInput(
                        id: "d16-corrupt-outdoor",
                        startedAt: corruptTrip.startedAt,
                        endedAt: try XCTUnwrap(corruptTrip.endedAt),
                        environment: .outdoor,
                        activity: .walking
                    ),
                ]
            )
        )
        let loadedHistoryValue = try await store.fetchTripCalculationHistory(tripId: corruptTrip.id)
        let loadedHistory = try XCTUnwrap(loadedHistoryValue)
        let report = try CalculationHistoryTestFixture.report(
            trip: loadedHistory.trip,
            segmentRevision: loadedHistory.segmentRevision
        )
        _ = try await store.saveTripCalculation(
            OutdoorStationScenarioArchiveCodec().makeSaveCommand(
                report: report,
                history: loadedHistory,
                createdAt: CalculationHistoryTestFixture.end.addingTimeInterval(10)
            )
        )
        _ = try await completedTrip(
            in: store,
            id: "d16-normal-history",
            startedAt: CalculationHistoryTestFixture.end.addingTimeInterval(120)
        )
        try executeSQLite(
            at: database.url,
            sql: "UPDATE trip_calculation_history SET policy_version = '' WHERE trip_id = 'd16-corrupt-history'"
        )
        do {
            _ = try await store.fetchTripCalculationHistory(tripId: corruptTrip.id)
            XCTFail("The fixture must make the calculation header unreadable")
        } catch {
            guard case .corruptStoredValue = error as? TripStoreError else {
                return XCTFail("Expected corrupt calculation header, got \(error)")
            }
        }

        let coordinator = makeCoordinator(
            store: store,
            location: LocationRecorderSpy(authorization: .notDetermined),
            clock: TestClock(CalculationHistoryTestFixture.end.addingTimeInterval(181))
        )
        await coordinator.load()
        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertEqual(Set(coordinator.viewState.trips.map(\.id)), ["d16-corrupt-history", "d16-normal-history"])

        await coordinator.deleteTrip(id: "d16-normal-history")
        XCTAssertEqual(coordinator.viewState.trips.map(\.id), ["d16-corrupt-history"])

        await coordinator.deleteAll()
        XCTAssertTrue(coordinator.viewState.trips.isEmpty)
        let counts = try await store.storageCounts()
        XCTAssertEqual(counts, StoreCounts(trips: 0, locationSamples: 0, sessionEvents: 0))
    }

    func testDeleteAllCanRecoverWhenCorruptTripMetadataPreventsInitialLoad() async throws {
        let database = try TestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        _ = try await completedTrip(in: store, id: "d16-corrupt-trip", startedAt: start)
        try executeSQLite(
            at: database.url,
            sql: """
            PRAGMA ignore_check_constraints = ON;
            UPDATE trips SET state = 'synthetic-corrupt-state' WHERE id = 'd16-corrupt-trip';
            """
        )
        let coordinator = makeCoordinator(
            store: store,
            location: LocationRecorderSpy(authorization: .notDetermined),
            clock: TestClock(start.addingTimeInterval(61))
        )

        await coordinator.load()
        XCTAssertNotNil(coordinator.viewState.errorMessage)
        XCTAssertFalse(coordinator.viewState.isLoading)

        coordinator.actions.requestDeleteAll()
        XCTAssertTrue(coordinator.viewState.confirmDeleteAll)
        let confirmationID = try XCTUnwrap(coordinator.viewState.deleteAllConfirmationID)
        coordinator.actions.confirmDeleteAll(confirmationID)
        await waitUntil {
            !coordinator.viewState.isLoading
                && !coordinator.viewState.confirmDeleteAll
                && coordinator.viewState.errorMessage == nil
        }

        XCTAssertNil(coordinator.viewState.errorMessage)
        let counts = try await store.storageCounts()
        XCTAssertEqual(counts, StoreCounts(trips: 0, locationSamples: 0, sessionEvents: 0))
    }

    private func makeCoordinator(
        store: any TripStore,
        location: LocationRecorderSpy,
        clock: TestClock
    ) -> TripRecordingCoordinator {
        TripRecordingCoordinator(
            store: .success(store),
            locationRecorder: location,
            captureOrigin: .uiTest,
            now: { clock.value }
        )
    }

    private func completedTrip(
        in store: SQLiteTripStore,
        id: String,
        startedAt: Date,
        duration: TimeInterval = 60
    ) async throws -> TripRecord {
        _ = try await store.startTrip(
            StartTripCommand(
                id: id,
                startedAt: startedAt,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "\(id)-start"
            )
        )
        return try await store.completeTrip(
            tripId: id,
            at: startedAt.addingTimeInterval(duration),
            eventId: "\(id)-complete"
        )
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        attempts: Int = 600
    ) async {
        for _ in 0..<attempts {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

actor ControllableTripStore: TripStore {
    private let base: any TripStore
    private var activeFetchFailures: Int
    private var failNextAppend = false
    private var blockNextUnavailableEvent = false
    private var blockedUnavailableEvent = false
    private var blockedWaiters: [CheckedContinuation<Void, Never>] = []
    private var unavailableRelease: CheckedContinuation<Void, Never>?
    private var blockNextDelete = false
    private var deleteIsBlocked = false
    private var deleteWaiters: [CheckedContinuation<Void, Never>] = []
    private var deleteRelease: CheckedContinuation<Void, Never>?
    private var tripDeleteFailuresAfterCommit = 0
    private var tripDeleteFailuresBeforeCommit = 0
    private var deleteAllFailuresAfterCommit = 0
    private var tripDeleteCounter = 0
    private var deleteAllCounter = 0
    private var calculationSaveFailuresAfterCommit = 0
    private var calculationFetchFailures = Set<String>()
    private var blockNextCalculationHistoryFetch = false
    private var calculationHistoryFetchIsBlocked = false
    private var calculationHistoryFetchWaiters: [CheckedContinuation<Void, Never>] = []
    private var calculationHistoryFetchRelease: CheckedContinuation<Void, Never>?
    private var blockNextDailyFetch = false
    private var dailyFetchIsBlocked = false
    private var dailyFetchWaiters: [CheckedContinuation<Void, Never>] = []
    private var dailyFetchRelease: CheckedContinuation<Void, Never>?
    private var dailyFetchCounter = 0
    private var dailyFetchCompletedCounter = 0

    init(base: any TripStore, activeFetchFailures: Int = 0) {
        self.base = base
        self.activeFetchFailures = activeFetchFailures
    }

    func failNextActiveFetch() {
        activeFetchFailures += 1
    }

    func prepareLateUnavailableFailureAndAppendFailure() {
        blockNextUnavailableEvent = true
        failNextAppend = true
    }

    func waitUntilUnavailableEventIsBlocked() async {
        if blockedUnavailableEvent { return }
        await withCheckedContinuation { blockedWaiters.append($0) }
    }

    func releaseUnavailableFailure() {
        unavailableRelease?.resume()
        unavailableRelease = nil
    }

    func prepareBlockedDelete() {
        blockNextDelete = true
    }

    func waitUntilDeleteIsBlocked() async {
        if deleteIsBlocked { return }
        await withCheckedContinuation { deleteWaiters.append($0) }
    }

    func releaseDelete() {
        deleteRelease?.resume()
        deleteRelease = nil
    }

    func failNextTripDeleteAfterCommit() {
        tripDeleteFailuresAfterCommit += 1
    }

    func failNextTripDeleteBeforeCommit() {
        tripDeleteFailuresBeforeCommit += 1
    }

    func failNextDeleteAllAfterCommit() {
        deleteAllFailuresAfterCommit += 1
    }

    func tripDeleteCount() -> Int { tripDeleteCounter }
    func deleteAllCount() -> Int { deleteAllCounter }

    func failNextCalculationSaveAfterCommit() {
        calculationSaveFailuresAfterCommit += 1
    }

    func failCalculationFetch(inputID: String) {
        calculationFetchFailures.insert(inputID)
    }

    func prepareBlockedCalculationHistoryFetch() {
        blockNextCalculationHistoryFetch = true
    }

    func waitUntilCalculationHistoryFetchIsBlocked() async {
        if calculationHistoryFetchIsBlocked { return }
        await withCheckedContinuation { calculationHistoryFetchWaiters.append($0) }
    }

    func releaseCalculationHistoryFetch() {
        calculationHistoryFetchRelease?.resume()
        calculationHistoryFetchRelease = nil
    }

    func prepareBlockedDailyFetch() {
        blockNextDailyFetch = true
    }

    func waitUntilDailyFetchIsBlocked() async {
        if dailyFetchIsBlocked { return }
        await withCheckedContinuation { dailyFetchWaiters.append($0) }
    }

    func releaseDailyFetch() {
        dailyFetchRelease?.resume()
        dailyFetchRelease = nil
    }

    func dailyFetchCount() -> Int { dailyFetchCounter }
    func completedDailyFetchCount() -> Int { dailyFetchCompletedCounter }

    func startTrip(_ command: StartTripCommand) async throws -> TripRecord {
        try await base.startTrip(command)
    }

    func appendLocationSamples(
        tripId: String,
        samples: [LocationSampleInput],
        committedAt: Date,
        operationId: String
    ) async throws -> LocationAppendResult {
        if failNextAppend {
            failNextAppend = false
            throw TripStoreError.databaseFailure("synthetic append failure")
        }
        return try await base.appendLocationSamples(
            tripId: tripId,
            samples: samples,
            committedAt: committedAt,
            operationId: operationId
        )
    }

    func checkpoint(tripId: String, at: Date) async throws -> TripRecord {
        try await base.checkpoint(tripId: tripId, at: at)
    }

    func recordSessionEvent(
        tripId: String,
        event: SessionEventInput,
        committedAt: Date
    ) async throws {
        if blockNextUnavailableEvent, event.kind == .locationUnavailable {
            blockNextUnavailableEvent = false
            blockedUnavailableEvent = true
            let waiters = blockedWaiters
            blockedWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
            await withCheckedContinuation { unavailableRelease = $0 }
            throw TripStoreError.databaseFailure("synthetic late signal failure")
        }
        try await base.recordSessionEvent(tripId: tripId, event: event, committedAt: committedAt)
    }

    func changeRecordingMode(
        tripId: String,
        to mode: RecordingMode,
        at: Date,
        eventId: String,
        reason: SessionEventReason
    ) async throws -> TripRecord {
        try await base.changeRecordingMode(
            tripId: tripId,
            to: mode,
            at: at,
            eventId: eventId,
            reason: reason
        )
    }

    func recoverRecordingTrip(at: Date, eventId: String) async throws -> RecoveryResult? {
        try await base.recoverRecordingTrip(at: at, eventId: eventId)
    }

    func interruptTrip(
        tripId: String,
        at: Date,
        eventId: String,
        reason: SessionEventReason
    ) async throws -> TripRecord {
        try await base.interruptTrip(tripId: tripId, at: at, eventId: eventId, reason: reason)
    }

    func resumeInterruptedTrip(tripId: String, at: Date, eventId: String) async throws -> TripRecord {
        try await base.resumeInterruptedTrip(tripId: tripId, at: at, eventId: eventId)
    }

    func completeTrip(tripId: String, at: Date, eventId: String) async throws -> TripRecord {
        try await base.completeTrip(tripId: tripId, at: at, eventId: eventId)
    }

    func fetchActiveTrip() async throws -> TripRecord? {
        if activeFetchFailures > 0 {
            activeFetchFailures -= 1
            throw TripStoreError.databaseFailure("synthetic transient read failure")
        }
        return try await base.fetchActiveTrip()
    }

    func fetchTrips() async throws -> [TripRecord] {
        try await base.fetchTrips()
    }

    func fetchTripDetails(id: String) async throws -> TripDetails? {
        try await base.fetchTripDetails(id: id)
    }

    func replaceTripSegments(
        _ command: ReplaceTripSegmentsCommand
    ) async throws -> TripSegmentSnapshot {
        try await base.replaceTripSegments(command)
    }

    func fetchTripSegmentSnapshot(tripId: String) async throws -> TripSegmentSnapshot? {
        try await base.fetchTripSegmentSnapshot(tripId: tripId)
    }

    func fetchTripSegmentHistory(tripId: String) async throws -> [TripSegmentSnapshot] {
        try await base.fetchTripSegmentHistory(tripId: tripId)
    }

    func createTripRouteTemplate(
        _ command: CreateTripRouteTemplateCommand
    ) async throws -> TripRouteTemplate {
        try await base.createTripRouteTemplate(command)
    }

    func fetchTripRouteTemplates() async throws -> [TripRouteTemplateSummary] {
        try await base.fetchTripRouteTemplates()
    }

    func fetchTripRouteTemplate(id: String) async throws -> TripRouteTemplate? {
        try await base.fetchTripRouteTemplate(id: id)
    }

    func deleteTripRouteTemplate(_ command: DeleteTripRouteTemplateCommand) async throws {
        try await base.deleteTripRouteTemplate(command)
    }

    func materializeTripRouteTemplate(
        _ command: MaterializeTripRouteTemplateCommand
    ) async throws -> MaterializedTripRouteTemplate {
        try await base.materializeTripRouteTemplate(command)
    }

    func saveTripCalculation(
        _ command: SaveTripCalculationCommand
    ) async throws -> TripCalculationHistoryRecord {
        let record = try await base.saveTripCalculation(command)
        if calculationSaveFailuresAfterCommit > 0 {
            calculationSaveFailuresAfterCommit -= 1
            throw TripStoreError.databaseFailure("synthetic post-commit calculation failure")
        }
        return record
    }

    func fetchTripCalculationHistory(
        tripId: String
    ) async throws -> TripCalculationHistorySnapshot? {
        if blockNextCalculationHistoryFetch {
            blockNextCalculationHistoryFetch = false
            calculationHistoryFetchIsBlocked = true
            let waiters = calculationHistoryFetchWaiters
            calculationHistoryFetchWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
            await withCheckedContinuation { calculationHistoryFetchRelease = $0 }
        }
        return try await base.fetchTripCalculationHistory(tripId: tripId)
    }

    func fetchTripCalculation(
        tripId: String,
        inputId: String
    ) async throws -> TripCalculationHistoryRecord? {
        if calculationFetchFailures.contains(inputId) {
            throw TripStoreError.corruptStoredValue("tripCalculation.payload")
        }
        return try await base.fetchTripCalculation(tripId: tripId, inputId: inputId)
    }

    func fetchTripDeletionCommand(id: String) async throws -> DeleteTripCommand? {
        try await base.fetchTripDeletionCommand(id: id)
    }

    func fetchDailyTripCalculationSnapshot(
        _ request: DailyTripCalculationSnapshotRequest
    ) async throws -> DailyTripCalculationSnapshot {
        dailyFetchCounter += 1
        if blockNextDailyFetch {
            blockNextDailyFetch = false
            dailyFetchIsBlocked = true
            let waiters = dailyFetchWaiters
            dailyFetchWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
            await withCheckedContinuation { dailyFetchRelease = $0 }
        }
        do {
            let value = try await base.fetchDailyTripCalculationSnapshot(request)
            finishDailyFetch()
            return value
        } catch {
            finishDailyFetch()
            throw error
        }
    }

    private func finishDailyFetch() {
        dailyFetchCompletedCounter += 1
    }

    func deleteTripCalculation(
        _ command: DeleteTripCalculationCommand
    ) async throws -> DeleteTripCalculationResult {
        try await base.deleteTripCalculation(command)
    }

    func deleteTrip(_ command: DeleteTripCommand) async throws {
        tripDeleteCounter += 1
        if blockNextDelete {
            blockNextDelete = false
            deleteIsBlocked = true
            let waiters = deleteWaiters
            deleteWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
            await withCheckedContinuation { deleteRelease = $0 }
        }
        if tripDeleteFailuresBeforeCommit > 0 {
            tripDeleteFailuresBeforeCommit -= 1
            throw TripStoreError.databaseFailure("synthetic pre-commit trip delete failure")
        }
        try await base.deleteTrip(command)
        if tripDeleteFailuresAfterCommit > 0 {
            tripDeleteFailuresAfterCommit -= 1
            throw TripStoreError.databaseFailure("synthetic post-commit trip delete failure")
        }
    }

    func deleteAll() async throws {
        deleteAllCounter += 1
        try await base.deleteAll()
        if deleteAllFailuresAfterCommit > 0 {
            deleteAllFailuresAfterCommit -= 1
            throw TripStoreError.databaseFailure("synthetic post-commit delete-all failure")
        }
    }

    func storageCounts() async throws -> StoreCounts {
        try await base.storageCounts()
    }
}

@MainActor
final class LocationRecorderSpy: LocationRecording {
    var authorization: LocationAuthorization
    var onLocations: ((UUID, [CapturedLocation]) -> Void)?
    var onSignal: ((UUID, LocationRecorderSignal) -> Void)?
    private(set) var preparedToken: UUID?
    private(set) var authorizationRequestCount = 0
    private(set) var startCount = 0
    private(set) var stopCount = 0

    init(authorization: LocationAuthorization) {
        self.authorization = authorization
    }

    func prepare(sessionToken: UUID) {
        preparedToken = sessionToken
    }

    func requestWhenInUseAuthorization() {
        authorizationRequestCount += 1
    }

    func startUpdatingLocation() {
        startCount += 1
    }

    func stopUpdatingLocation() {
        stopCount += 1
        preparedToken = nil
    }

    func emit(token: UUID, locations: [CapturedLocation]) {
        onLocations?(token, locations)
    }

    func emit(token: UUID, signal: LocationRecorderSignal) {
        onSignal?(token, signal)
    }
}

private actor CountingPublicObservationReferenceLoader: PublicObservationReferenceLoading {
    private var calls = 0

    func fetch(
        tripStartedAt: Date,
        tripEndedAt: Date
    ) async throws -> PublicObservationReferenceResult {
        calls += 1
        return try await UITestPublicObservationReferenceClient().fetch(
            tripStartedAt: tripStartedAt,
            tripEndedAt: tripEndedAt
        )
    }

    func callCount() -> Int { calls }
}

private actor ControlledPublicObservationReferenceLoader: PublicObservationReferenceLoading {
    private var continuations: [Int: CheckedContinuation<PublicObservationReferenceResult, Error>] = [:]
    private var requestCount = 0
    private var requestCountWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func fetch(
        tripStartedAt: Date,
        tripEndedAt: Date
    ) async throws -> PublicObservationReferenceResult {
        let request = requestCount
        requestCount += 1
        let ready = requestCountWaiters.filter { requestCount >= $0.0 }
        requestCountWaiters.removeAll { requestCount >= $0.0 }
        for (_, waiter) in ready { waiter.resume() }
        return try await withCheckedThrowingContinuation { continuation in
            continuations[request] = continuation
        }
    }

    func waitUntilRequestCount(_ expected: Int) async {
        guard requestCount < expected else { return }
        await withCheckedContinuation { continuation in
            requestCountWaiters.append((expected, continuation))
        }
    }

    func succeed(request: Int, with result: PublicObservationReferenceResult) {
        continuations.removeValue(forKey: request)?.resume(returning: result)
    }

    func fail(request: Int, with error: Error) {
        continuations.removeValue(forKey: request)?.resume(throwing: error)
    }
}

@MainActor
private final class TestClock {
    var value: Date

    init(_ value: Date) {
        self.value = value
    }
}

private struct FailingAfterOpenProtector: DatabaseArtifactProtecting {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var protectionCallCount = 0
    }

    private let state = State()

    func prepareDirectory() throws {}

    func protectExistingArtifacts() throws {
        state.lock.lock()
        defer { state.lock.unlock() }
        state.protectionCallCount += 1
        if state.protectionCallCount > 1 {
            throw TripStoreError.databaseFailure("synthetic protection failure")
        }
    }
}

private struct FailOnceProtector: DatabaseArtifactProtecting {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var protectionCallCount = 0
    }

    private let failingCall: Int
    private let state = State()

    init(failingCall: Int) {
        self.failingCall = failingCall
    }

    func prepareDirectory() throws {}

    func protectExistingArtifacts() throws {
        state.lock.lock()
        defer { state.lock.unlock() }
        state.protectionCallCount += 1
        if state.protectionCallCount == failingCall {
            throw TripStoreError.databaseFailure("synthetic one-time protection failure")
        }
    }
}

private final class RecoverableProtectionState: @unchecked Sendable {
    private let lock = NSLock()
    private var failureEnabled = false

    func setFailureEnabled(_ enabled: Bool) {
        lock.lock()
        failureEnabled = enabled
        lock.unlock()
    }

    func shouldFail() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return failureEnabled
    }
}

private struct RecoverableProtector: DatabaseArtifactProtecting {
    let state: RecoverableProtectionState

    func prepareDirectory() throws {}

    func protectExistingArtifacts() throws {
        if state.shouldFail() {
            throw TripStoreError.databaseFailure("synthetic persistent protection failure")
        }
    }
}

private final class TestDatabase {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeulsumCoordinatorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("trips.sqlite3")
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

private func executeSQLite(at url: URL, sql: String) throws {
    var database: OpaquePointer?
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
          let database else {
        defer { if let database { sqlite3_close(database) } }
        throw TripStoreError.databaseFailure("synthetic test database open failed")
    }
    defer { sqlite3_close(database) }

    var errorMessage: UnsafeMutablePointer<CChar>?
    let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
    guard result == SQLITE_OK else {
        let message = errorMessage.map { String(cString: $0) }
            ?? String(cString: sqlite3_errmsg(database))
        sqlite3_free(errorMessage)
        throw TripStoreError.databaseFailure(message)
    }
}
