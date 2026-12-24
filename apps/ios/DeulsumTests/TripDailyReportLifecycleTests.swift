import ExposureCore
import Foundation
import TripCore
import XCTest
@testable import Deulsum

@MainActor
final class TripDailyReportLifecycleTests: XCTestCase {
    func testSegmentEditRetainsSelectionButMakesDoseUnavailableAndArchiveDeleteClearsIt() async throws {
        let fixture = try await LifecycleFixture()
        let coordinator = TripDailyReportCoordinator(now: { fixture.now })
        coordinator.open(store: fixture.store, origin: .uiTest)
        await waitReady(coordinator)
        coordinator.actions.selectHistory(fixture.tripID, fixture.report.inputId)
        await waitReady(coordinator, selected: fixture.report.inputId)

        _ = try await fixture.store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: fixture.tripID, operationId: "lifecycle-edit", expectedSegmentRevision: 1,
                editedAt: CalculationHistoryTestFixture.end.addingTimeInterval(20), segments: []
            )
        )
        coordinator.actions.refresh()
        await waitReady(coordinator, selected: fixture.report.inputId)
        let stale = try XCTUnwrap(coordinator.viewState.result?.trips.first)
        XCTAssertEqual(stale.selectedInputID, fixture.report.inputId)
        XCTAssertEqual(stale.pm25.doseText, "산정 결과 없음")
        XCTAssertTrue(stale.statusText.contains("구간 수정 전 계산"))

        let loadedHistory = try await fixture.store.fetchTripCalculationHistory(tripId: fixture.tripID)
        let history = try XCTUnwrap(loadedHistory)
        _ = try await fixture.store.deleteTripCalculation(
            DeleteTripCalculationCommand(
                tripId: fixture.tripID, inputId: fixture.report.inputId,
                expectedGeneration: history.context.generation, expectedDeletionEpoch: history.context.deletionEpoch
            )
        )
        coordinator.actions.refresh()
        await waitReady(coordinator)
        let cleared = try XCTUnwrap(coordinator.viewState.result?.trips.first)
        XCTAssertNil(cleared.selectedInputID)
        XCTAssertFalse(coordinator.viewState.hasRetainedSelections)
        XCTAssertTrue(coordinator.viewState.message?.contains("다시 선택") == true)
    }

    func testDateAndOriginChangesClearSelectionsAndOldActionsCannotAct() async throws {
        let fixture = try await LifecycleFixture()
        let coordinator = TripDailyReportCoordinator(now: { fixture.now })
        coordinator.open(store: fixture.store, origin: .uiTest)
        await waitReady(coordinator)
        coordinator.actions.selectHistory(fixture.tripID, fixture.report.inputId)
        await waitReady(coordinator, selected: fixture.report.inputId)

        let oldActions = coordinator.actions
        oldActions.setDate(fixture.now.addingTimeInterval(86_400))
        await waitReady(coordinator)
        XCTAssertFalse(coordinator.viewState.hasRetainedSelections)
        XCTAssertEqual(coordinator.viewState.selectedOrigin, .uiTest)

        oldActions.setOrigin(.device)
        oldActions.refresh()
        oldActions.selectHistory(fixture.tripID, fixture.report.inputId)
        XCTAssertEqual(coordinator.viewState.selectedOrigin, .uiTest)
        XCTAssertFalse(coordinator.viewState.hasRetainedSelections)

        coordinator.actions.setDate(fixture.now)
        await waitReady(coordinator)
        coordinator.actions.selectHistory(fixture.tripID, fixture.report.inputId)
        await waitReady(coordinator, selected: fixture.report.inputId)

        let originActions = coordinator.actions
        originActions.setOrigin(.device)
        await waitReady(coordinator)
        XCTAssertEqual(coordinator.viewState.selectedOrigin, .device)
        XCTAssertFalse(coordinator.viewState.hasRetainedSelections)
    }

    func testInactiveLateFetchRefreshAndStoreReplacementProtectOldState() async throws {
        let fixture = try await LifecycleFixture()
        let controlled = ControllableTripStore(base: fixture.store)
        let coordinator = TripDailyReportCoordinator(now: { fixture.now })
        coordinator.open(store: controlled, origin: .uiTest)
        await waitReady(coordinator)
        coordinator.actions.selectHistory(fixture.tripID, fixture.report.inputId)
        await waitReady(coordinator, selected: fixture.report.inputId)

        await controlled.prepareBlockedDailyFetch()
        let lateActions = coordinator.actions
        lateActions.refresh()
        await controlled.waitUntilDailyFetchIsBlocked()
        let lateFetchMinimum = await controlled.dailyFetchCount()

        coordinator.invalidateForInactiveScene()
        XCTAssertEqual(coordinator.viewState.status, .needsRefresh)
        XCTAssertNil(coordinator.viewState.result)
        await controlled.releaseDailyFetch()
        let lateFetchCompleted = await waitUntilDailyFetchCompletes(
            controlled,
            minimum: lateFetchMinimum
        )
        XCTAssertTrue(lateFetchCompleted)
        XCTAssertEqual(coordinator.viewState.status, .needsRefresh)
        XCTAssertNil(coordinator.viewState.result, "late result must not restore an inactive screen")

        coordinator.actions.refresh()
        await waitReady(coordinator, selected: fixture.report.inputId)
        XCTAssertTrue(coordinator.viewState.hasRetainedSelections)

        let fetchesBeforeReplacement = await controlled.dailyFetchCount()
        coordinator.replaceStore(nil)
        let nilStoreState = coordinator.viewState
        let nilStoreActions = coordinator.actions
        nilStoreActions.setDate(fixture.now.addingTimeInterval(86_400))
        nilStoreActions.setOrigin(.device)
        XCTAssertEqual(coordinator.viewState, nilStoreState)
        lateActions.refresh()
        let fetchesAfterNilReplacement = await controlled.dailyFetchCount()
        XCTAssertEqual(fetchesAfterNilReplacement, fetchesBeforeReplacement)
        XCTAssertEqual(coordinator.viewState.status, .needsRefresh)
        XCTAssertNil(coordinator.viewState.result)

        let replacementDatabase = try LifecycleDatabase()
        let replacementStore = try SQLiteTripStore(databaseURL: replacementDatabase.url)
        let replacementControlled = ControllableTripStore(base: replacementStore)
        coordinator.replaceStore(replacementControlled)
        coordinator.actions.refresh()
        await waitReady(coordinator)
        XCTAssertTrue(coordinator.viewState.result?.trips.isEmpty == true)
        lateActions.refresh()
        let fetchesAfterNewStoreReplacement = await controlled.dailyFetchCount()
        XCTAssertEqual(fetchesAfterNewStoreReplacement, fetchesBeforeReplacement)
        XCTAssertTrue(coordinator.viewState.result?.trips.isEmpty == true, "old protected-store action cannot reload after replacement")
    }

    func testTripDeletionClearsOnlyItsSelectionAndAllDeletionPurgesDailyState() async throws {
        let fixture = try await LifecycleFixture()
        let otherTripID = "daily-lifecycle-other"
        _ = try await fixture.store.startTrip(
            StartTripCommand(
                id: otherTripID,
                startedAt: CalculationHistoryTestFixture.start,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "other-start"
            )
        )
        _ = try await fixture.store.completeTrip(
            tripId: otherTripID,
            at: CalculationHistoryTestFixture.end,
            eventId: "other-end"
        )
        _ = try await fixture.store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: otherTripID,
                operationId: "other-segments",
                expectedSegmentRevision: 0,
                editedAt: CalculationHistoryTestFixture.end,
                segments: [
                    TripSegmentInput(
                        id: "other-outdoor",
                        startedAt: CalculationHistoryTestFixture.start,
                        endedAt: CalculationHistoryTestFixture.start.addingTimeInterval(1_200),
                        environment: .outdoor,
                        activity: .walking
                    ),
                    TripSegmentInput(
                        id: "other-subway",
                        startedAt: CalculationHistoryTestFixture.start.addingTimeInterval(1_200),
                        endedAt: CalculationHistoryTestFixture.end,
                        environment: .subwayCar,
                        activity: .riding
                    ),
                ]
            )
        )
        let otherHistoryValue = try await fixture.store.fetchTripCalculationHistory(tripId: otherTripID)
        let otherHistory = try XCTUnwrap(otherHistoryValue)
        let otherReport = try CalculationHistoryTestFixture.report(
            trip: otherHistory.trip,
            segmentRevision: otherHistory.segmentRevision,
            age: 31
        )
        _ = try await fixture.store.saveTripCalculation(
            OutdoorStationScenarioArchiveCodec().makeSaveCommand(
                report: otherReport,
                history: otherHistory,
                createdAt: CalculationHistoryTestFixture.end.addingTimeInterval(11)
            )
        )

        let coordinator = TripDailyReportCoordinator(now: { fixture.now })
        coordinator.open(store: fixture.store, origin: .uiTest)
        await waitReady(coordinator)
        coordinator.actions.selectHistory(fixture.tripID, fixture.report.inputId)
        await waitReady(coordinator)
        coordinator.actions.selectHistory(otherTripID, otherReport.inputId)
        await waitReady(coordinator)
        XCTAssertTrue(coordinator.viewState.hasRetainedSelections)

        coordinator.invalidateForTripDeletion(fixture.tripID)
        XCTAssertEqual(coordinator.viewState.status, .needsRefresh)
        XCTAssertNil(coordinator.viewState.result)
        XCTAssertTrue(coordinator.viewState.hasRetainedSelections)
        coordinator.actions.refresh()
        await waitReady(coordinator)
        let refreshedTrips = try XCTUnwrap(coordinator.viewState.result?.trips)
        XCTAssertNil(refreshedTrips.filter { $0.id == fixture.tripID }.first?.selectedInputID)
        XCTAssertEqual(
            refreshedTrips.filter { $0.id == otherTripID }.first?.selectedInputID,
            otherReport.inputId
        )

        let staleActions = coordinator.actions
        coordinator.purgeForAllDeletion()
        XCTAssertEqual(coordinator.viewState, TripDailyReportViewState())
        staleActions.refresh()
        staleActions.selectHistory(otherTripID, otherReport.inputId)
        XCTAssertEqual(coordinator.viewState, TripDailyReportViewState())
    }

    private func waitReady(
        _ coordinator: TripDailyReportCoordinator,
        selected: String? = nil,
        timeout: TimeInterval = 3
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if coordinator.viewState.status == .ready,
               selected == nil || coordinator.viewState.result?.trips.first?.selectedInputID == selected { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for daily report readiness")
    }

    private func waitUntilDailyFetchCompletes(
        _ store: ControllableTripStore,
        minimum: Int,
        timeout: TimeInterval = 3
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await store.completedDailyFetchCount() >= minimum { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }
}

@MainActor
private struct LifecycleFixture {
    let database: LifecycleDatabase
    let store: SQLiteTripStore
    let tripID = "daily-lifecycle-trip"
    let report: OutdoorStationScenarioReport
    let now = CalculationHistoryTestFixture.start.addingTimeInterval(3_600)

    init() async throws {
        let database = try LifecycleDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        _ = try await store.startTrip(.init(id: tripID, startedAt: CalculationHistoryTestFixture.start, recordingMode: .manual, captureOrigin: .uiTest, eventId: "lifecycle-start"))
        _ = try await store.completeTrip(tripId: tripID, at: CalculationHistoryTestFixture.end, eventId: "lifecycle-end")
        _ = try await store.replaceTripSegments(
            .init(
                tripId: tripID, operationId: "lifecycle-segments", expectedSegmentRevision: 0,
                editedAt: CalculationHistoryTestFixture.end,
                segments: [
                    .init(id: "lifecycle-outdoor", startedAt: CalculationHistoryTestFixture.start, endedAt: CalculationHistoryTestFixture.start.addingTimeInterval(1_200), environment: .outdoor, activity: .walking),
                    .init(id: "lifecycle-subway", startedAt: CalculationHistoryTestFixture.start.addingTimeInterval(1_200), endedAt: CalculationHistoryTestFixture.end, environment: .subwayCar, activity: .riding),
                ]
            )
        )
        let loadedHistory = try await store.fetchTripCalculationHistory(tripId: tripID)
        let history = try XCTUnwrap(loadedHistory)
        let report = try CalculationHistoryTestFixture.report(trip: history.trip, segmentRevision: history.segmentRevision)
        _ = try await store.saveTripCalculation(
            OutdoorStationScenarioArchiveCodec().makeSaveCommand(report: report, history: history, createdAt: CalculationHistoryTestFixture.end.addingTimeInterval(10))
        )
        self.database = database
        self.store = store
        self.report = report
    }
}

private final class LifecycleDatabase {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("deulsum-daily-lifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("trip.sqlite")
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}
