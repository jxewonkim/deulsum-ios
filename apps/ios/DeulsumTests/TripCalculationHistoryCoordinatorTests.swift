import ExposureCore
import Foundation
import TripCore
import XCTest
@testable import Deulsum

@MainActor
final class TripCalculationHistoryCoordinatorTests: XCTestCase {
    func testSaveReopenReadAndDeleteOneHistory() async throws {
        let fixture = try await StoredHistoryFixture()
        let report = try CalculationHistoryTestFixture.report(
            trip: fixture.history.trip,
            segmentRevision: fixture.history.segmentRevision
        )
        let coordinator = TripCalculationHistoryCoordinator(
            now: { CalculationHistoryTestFixture.end.addingTimeInterval(100) }
        )

        await coordinator.open(tripID: fixture.tripID, store: fixture.store)
        await coordinator.save(report, tripID: fixture.tripID, store: fixture.store)
        XCTAssertEqual(coordinator.viewState.status, .ready)
        XCTAssertEqual(coordinator.viewState.items.count, 1)
        XCTAssertEqual(coordinator.viewState.detail?.revisionText, "현재 구간으로 저장한 계산")
        XCTAssertEqual(coordinator.selectedReport?.inputId, report.inputId)

        let relaunched = TripCalculationHistoryCoordinator()
        await relaunched.open(tripID: fixture.tripID, store: fixture.store)
        relaunched.actions.select(report.inputId)
        await waitUntil { relaunched.viewState.detail != nil }
        XCTAssertEqual(relaunched.selectedReport, report)
        XCTAssertEqual(relaunched.viewState.detail?.result?.pm10.doseText, "미산정")

        relaunched.actions.requestDelete(report.inputId)
        relaunched.actions.confirmDelete()
        await waitUntil { relaunched.viewState.items.isEmpty }
        XCTAssertEqual(relaunched.viewState.status, .ready)
        let countsAfterDelete = try await fixture.store.storageCounts()
        XCTAssertEqual(countsAfterDelete.calculationHistories, 0)
    }

    func testPostCommitFailureLocksUntilExactSaveRetryFindsExistingRow() async throws {
        let fixture = try await StoredHistoryFixture()
        let store = ControllableTripStore(base: fixture.store)
        let report = try CalculationHistoryTestFixture.report(
            trip: fixture.history.trip,
            segmentRevision: fixture.history.segmentRevision
        )
        let coordinator = TripCalculationHistoryCoordinator()
        await coordinator.open(tripID: fixture.tripID, store: store)
        await store.failNextCalculationSaveAfterCommit()

        await coordinator.save(report, tripID: fixture.tripID, store: store)
        XCTAssertEqual(coordinator.viewState.status, .pending)
        XCTAssertTrue(coordinator.isInteractionLocked)
        let countsAfterFailure = try await fixture.store.storageCounts()
        XCTAssertEqual(countsAfterFailure.calculationHistories, 1)

        coordinator.invalidate()
        XCTAssertTrue(coordinator.viewState.isPresented)
        coordinator.actions.retryPending()
        await waitUntil { coordinator.viewState.status == .ready }
        XCTAssertFalse(coordinator.isInteractionLocked)
        XCTAssertEqual(coordinator.viewState.items.count, 1)
        let countsAfterRetry = try await fixture.store.storageCounts()
        XCTAssertEqual(countsAfterRetry.calculationHistories, 1)
    }

    func testRawCocoaProtectionFailureAfterCommitKeepsExactSavePendingUntilRetry() async throws {
        let fixture = try await StoredHistoryFixture()
        let protected = try ProtectedTripStore(
            store: fixture.store,
            protector: CocoaFailOnceProtector(failingCall: 2)
        )
        let report = try CalculationHistoryTestFixture.report(
            trip: fixture.history.trip,
            segmentRevision: fixture.history.segmentRevision
        )
        let coordinator = TripCalculationHistoryCoordinator()
        await coordinator.open(tripID: fixture.tripID, store: protected)

        await coordinator.save(report, tripID: fixture.tripID, store: protected)
        XCTAssertEqual(coordinator.viewState.status, .pending)
        XCTAssertTrue(coordinator.isInteractionLocked)
        let countsAfterFailure = try await fixture.store.storageCounts()
        XCTAssertEqual(countsAfterFailure.calculationHistories, 1)

        coordinator.actions.retryPending()
        await waitUntil { coordinator.viewState.status == .ready }
        XCTAssertFalse(coordinator.isInteractionLocked)
        XCTAssertEqual(coordinator.viewState.items.count, 1)
        let countsAfterRetry = try await fixture.store.storageCounts()
        XCTAssertEqual(countsAfterRetry.calculationHistories, 1)
    }

    func testStaleRevisionIsDefinitiveAndDoesNotLeavePendingCommand() async throws {
        let fixture = try await StoredHistoryFixture()
        let report = try CalculationHistoryTestFixture.report(
            trip: fixture.history.trip,
            segmentRevision: fixture.history.segmentRevision
        )
        let coordinator = TripCalculationHistoryCoordinator()
        await coordinator.open(tripID: fixture.tripID, store: fixture.store)
        _ = try await fixture.store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: fixture.tripID,
                operationId: "later-segments",
                expectedSegmentRevision: fixture.history.segmentRevision,
                editedAt: CalculationHistoryTestFixture.end.addingTimeInterval(1),
                segments: []
            )
        )

        await coordinator.save(report, tripID: fixture.tripID, store: fixture.store)
        XCTAssertEqual(coordinator.viewState.status, .failure)
        XCTAssertFalse(coordinator.isInteractionLocked)
        let counts = try await fixture.store.storageCounts()
        XCTAssertEqual(counts.calculationHistories, 0)
    }

    func testPendingHistoryMutationLocksRelatedParentDetailActions() async throws {
        let fixture = try await StoredHistoryFixture()
        let store = ControllableTripStore(base: fixture.store)
        let parent = TripRecordingCoordinator(
            store: .success(store),
            locationRecorder: LocationRecorderSpy(authorization: .notDetermined),
            captureOrigin: .uiTest
        )
        await parent.load()
        parent.actions.selectTrip(fixture.tripID)
        await parent.calculationHistory.open(tripID: fixture.tripID, store: store)
        let preparedReport = try CalculationHistoryTestFixture.report(
            trip: fixture.history.trip,
            segmentRevision: fixture.history.segmentRevision
        )
        parent.outdoorStationScenario.configure(
            tripID: fixture.tripID,
            recordedTrip: preparedReport.inputSnapshot.recordedTrip,
            captureOrigin: .uiTest,
            reference: TripOutdoorStationScenarioCoordinatorTests.reference(
                source: .uiTestFixture
            )
        )
        let scenarioActions = parent.outdoorStationScenario.actions
        scenarioActions.toggleSegment("outdoor")
        scenarioActions.setAgeText("21")
        scenarioActions.setIntensity(.moderate)
        scenarioActions.setStationApplicationConfirmed(true)
        scenarioActions.setAsiaSeoulHourlyEndTimeConfirmed(true)
        scenarioActions.setEPAPopulationMeanConfirmed(true)
        scenarioActions.calculate()
        let report = try XCTUnwrap(parent.outdoorStationScenario.acceptedReport)
        await store.failNextCalculationSaveAfterCommit()
        await parent.calculationHistory.save(report, tripID: fixture.tripID, store: store)
        XCTAssertTrue(parent.calculationHistory.isInteractionLocked)
        let expectedScenarioState = parent.outdoorStationScenario.viewState
        let expectedScenarioReport = parent.outdoorStationScenario.acceptedReport

        for actions in [scenarioActions, parent.outdoorStationScenario.actions] {
            actions.toggleSegment("outdoor")
            actions.setAgeText("45")
            actions.setIntensity(.high)
            actions.setStationApplicationConfirmed(false)
            actions.setAsiaSeoulHourlyEndTimeConfirmed(false)
            actions.setEPAPopulationMeanConfirmed(false)
            actions.calculate()
        }

        parent.actions.closeDetail()
        parent.actions.openSegments(fixture.tripID)
        parent.actions.requestDeleteAll()
        await parent.deleteTrip(id: fixture.tripID)
        for _ in 0..<20 { await Task.yield() }

        XCTAssertEqual(parent.viewState.detail?.id, fixture.tripID)
        XCTAssertFalse(parent.segmentEditor.isPresented)
        XCTAssertFalse(parent.viewState.confirmDeleteAll)
        XCTAssertEqual(parent.outdoorStationScenario.viewState, expectedScenarioState)
        XCTAssertEqual(parent.outdoorStationScenario.acceptedReport, expectedScenarioReport)
        let retainedTrip = try await fixture.store.fetchTripDetails(id: fixture.tripID)
        XCTAssertNotNil(retainedTrip)
    }

    func testUnreadableSelectedHistoryCanStillBeDeletedWithoutHidingOtherRows() async throws {
        let fixture = try await StoredHistoryFixture()
        let goodReport = try CalculationHistoryTestFixture.report(
            trip: fixture.history.trip,
            segmentRevision: fixture.history.segmentRevision,
            age: 21
        )
        let unreadableReport = try CalculationHistoryTestFixture.report(
            trip: fixture.history.trip,
            segmentRevision: fixture.history.segmentRevision,
            age: 31
        )
        let writer = TripCalculationHistoryCoordinator()
        await writer.open(tripID: fixture.tripID, store: fixture.store)
        await writer.save(goodReport, tripID: fixture.tripID, store: fixture.store)
        await writer.save(unreadableReport, tripID: fixture.tripID, store: fixture.store)

        let store = ControllableTripStore(base: fixture.store)
        await store.failCalculationFetch(inputID: unreadableReport.inputId)
        let reader = TripCalculationHistoryCoordinator()
        await reader.open(tripID: fixture.tripID, store: store)
        reader.actions.select(goodReport.inputId)
        await waitUntil { reader.viewState.detail?.id == goodReport.inputId }
        XCTAssertEqual(reader.selectedReport, goodReport)

        reader.actions.select(unreadableReport.inputId)
        await waitUntil { reader.viewState.detail?.id == unreadableReport.inputId }
        XCTAssertNil(reader.selectedReport)
        XCTAssertNotNil(reader.viewState.detail?.unreadableMessage)
        XCTAssertEqual(reader.viewState.items.count, 2)

        reader.actions.requestDelete(unreadableReport.inputId)
        reader.actions.confirmDelete()
        await waitUntil { reader.viewState.items.count == 1 }
        XCTAssertEqual(reader.viewState.items.map(\.id), [goodReport.inputId])
    }

    func testSaveWhoseInitialOpenIsSupersededCannotAdoptNewerSameTripContext() async throws {
        let fixture = try await StoredHistoryFixture()
        let store = ControllableTripStore(base: fixture.store)
        let report = try CalculationHistoryTestFixture.report(
            trip: fixture.history.trip,
            segmentRevision: fixture.history.segmentRevision
        )
        let coordinator = TripCalculationHistoryCoordinator()
        await store.prepareBlockedCalculationHistoryFetch()

        let staleSave = Task {
            await coordinator.save(report, tripID: fixture.tripID, store: store)
        }
        await store.waitUntilCalculationHistoryFetchIsBlocked()
        await coordinator.open(tripID: fixture.tripID, store: store)
        await store.releaseCalculationHistoryFetch()
        await staleSave.value

        XCTAssertEqual(coordinator.viewState.status, .ready)
        XCTAssertTrue(coordinator.viewState.items.isEmpty)
        XCTAssertFalse(coordinator.isInteractionLocked)
        let counts = try await fixture.store.storageCounts()
        XCTAssertEqual(counts.calculationHistories, 0)
    }

    func testRetainedParentHistoryActionCannotReopenSameTripAfterContextChanged() async throws {
        let fixture = try await StoredHistoryFixture()
        let parent = TripRecordingCoordinator(
            store: .success(fixture.store),
            locationRecorder: LocationRecorderSpy(authorization: .notDetermined),
            captureOrigin: .uiTest
        )
        await parent.load()
        parent.actions.selectTrip(fixture.tripID)
        let staleActions = parent.actions

        staleActions.openCalculationHistory(fixture.tripID)
        await waitUntil { parent.calculationHistory.viewState.isPresented }
        parent.calculationHistory.actions.close()
        XCTAssertFalse(parent.calculationHistory.viewState.isPresented)

        staleActions.openCalculationHistory(fixture.tripID)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(parent.calculationHistory.viewState.isPresented)

        parent.actions.openCalculationHistory(fixture.tripID)
        await waitUntil { parent.calculationHistory.viewState.isPresented }
        XCTAssertEqual(parent.calculationHistory.viewState.status, .ready)
    }

    func testRetainedDeleteConfirmationCannotDeleteAChangedSelection() async throws {
        let fixture = try await StoredHistoryFixture()
        let first = try CalculationHistoryTestFixture.report(
            trip: fixture.history.trip,
            segmentRevision: fixture.history.segmentRevision,
            age: 21
        )
        let second = try CalculationHistoryTestFixture.report(
            trip: fixture.history.trip,
            segmentRevision: fixture.history.segmentRevision,
            age: 31
        )
        let coordinator = TripCalculationHistoryCoordinator()
        await coordinator.open(tripID: fixture.tripID, store: fixture.store)
        await coordinator.save(first, tripID: fixture.tripID, store: fixture.store)
        await coordinator.save(second, tripID: fixture.tripID, store: fixture.store)

        coordinator.actions.requestDelete(first.inputId)
        let retainedFirstConfirmation = coordinator.actions
        coordinator.actions.cancelDelete()
        coordinator.actions.requestDelete(second.inputId)
        retainedFirstConfirmation.confirmDelete()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(coordinator.viewState.items.count, 2)
        XCTAssertEqual(coordinator.viewState.confirmDeleteID, second.inputId)

        coordinator.actions.confirmDelete()
        await waitUntil { coordinator.viewState.items.count == 1 }
        XCTAssertEqual(coordinator.viewState.items.map(\.id), [first.inputId])

        coordinator.actions.requestDelete(first.inputId)
        let retainedSameInputConfirmation = coordinator.actions
        retainedSameInputConfirmation.cancelDelete()
        retainedSameInputConfirmation.confirmDelete()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(coordinator.viewState.items.map(\.id), [first.inputId])
        XCTAssertNil(coordinator.viewState.confirmDeleteID)

        coordinator.actions.requestDelete(first.inputId)
        let currentSameInputConfirmation = coordinator.actions
        retainedSameInputConfirmation.confirmDelete()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(coordinator.viewState.items.map(\.id), [first.inputId])
        XCTAssertEqual(coordinator.viewState.confirmDeleteID, first.inputId)

        currentSameInputConfirmation.confirmDelete()
        await waitUntil { coordinator.viewState.items.isEmpty }
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        attempts: Int = 200
    ) async {
        for _ in 0..<attempts {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

private struct StoredHistoryFixture {
    let database: CalculationHistoryTemporaryDatabase
    let store: SQLiteTripStore
    let tripID: String
    let history: TripCalculationHistorySnapshot

    init() async throws {
        let database = try CalculationHistoryTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let tripID = "history-trip"
        _ = try await store.startTrip(
            StartTripCommand(
                id: tripID,
                startedAt: CalculationHistoryTestFixture.start,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "start-history"
            )
        )
        _ = try await store.completeTrip(
            tripId: tripID,
            at: CalculationHistoryTestFixture.end,
            eventId: "complete-history"
        )
        _ = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: tripID,
                operationId: "initial-segments",
                expectedSegmentRevision: 0,
                editedAt: CalculationHistoryTestFixture.end,
                segments: [
                    TripSegmentInput(
                        id: "outdoor",
                        startedAt: CalculationHistoryTestFixture.start,
                        endedAt: CalculationHistoryTestFixture.start.addingTimeInterval(1_200),
                        environment: .outdoor,
                        activity: .walking
                    ),
                    TripSegmentInput(
                        id: "subway",
                        startedAt: CalculationHistoryTestFixture.start.addingTimeInterval(1_200),
                        endedAt: CalculationHistoryTestFixture.end,
                        environment: .subwayCar,
                        activity: .riding
                    ),
                ]
            )
        )
        guard let history = try await store.fetchTripCalculationHistory(tripId: tripID) else {
            throw TripStoreError.tripNotFound(tripID)
        }
        self.database = database
        self.store = store
        self.tripID = tripID
        self.history = history
    }
}

private final class CalculationHistoryTemporaryDatabase {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deulsum-history-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        url = directory.appendingPathComponent("trip.sqlite")
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class CocoaFailOnceProtector: DatabaseArtifactProtecting, @unchecked Sendable {
    private let lock = NSLock()
    private let failingCall: Int
    private var callCount = 0

    init(failingCall: Int) {
        self.failingCall = failingCall
    }

    func prepareDirectory() throws {}

    func protectExistingArtifacts() throws {
        lock.lock()
        defer { lock.unlock() }
        callCount += 1
        if callCount == failingCall {
            throw NSError(domain: NSCocoaErrorDomain, code: 513)
        }
    }
}
