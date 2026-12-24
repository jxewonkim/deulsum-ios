import ExposureCore
import Foundation
import TripCore
import XCTest
@testable import Deulsum

@MainActor
final class TripDailyReportCoordinatorTests: XCTestCase {
    func testExplicitSelectionBuildsPartialReportAndPreservesProvenance() async throws {
        let fixture = try await DailyReportAppFixture()
        let coordinator = TripDailyReportCoordinator(now: { fixture.now })

        coordinator.open(store: fixture.store, origin: .uiTest)
        await waitUntil { coordinator.viewState.status == .ready }
        let initialTrip = try XCTUnwrap(coordinator.viewState.result?.trips.first)
        XCTAssertNil(initialTrip.selectedInputID)
        XCTAssertEqual(initialTrip.histories.map(\.id), [fixture.report.inputId])
        XCTAssertEqual(initialTrip.pm25.doseText, "산정 결과 없음")

        let staleActions = coordinator.actions
        coordinator.actions.selectHistory(fixture.tripID, fixture.report.inputId)
        await waitUntil {
            coordinator.viewState.status == .ready
                && coordinator.viewState.result?.trips.first?.selectedInputID != nil
        }
        let result = try XCTUnwrap(coordinator.viewState.result)
        let selected = try XCTUnwrap(result.trips.first)
        XCTAssertTrue(selected.pm25.doseText.contains("산정 가능한 구간의 소계"))
        XCTAssertTrue(selected.pm25.coverageText.contains("20분 0초 / 기록 30분 0초"))
        XCTAssertEqual(selected.pm25.modeledText, "모델 농도 적용 20분 0초")
        XCTAssertEqual(selected.pm25.contributionText, "전체 합계 기여도 100%")
        XCTAssertTrue(selected.provenanceText?.contains("synthetic_airkorea") == true)
        XCTAssertEqual(selected.pm10.doseText, "산정 결과 없음")
        XCTAssertTrue(selected.provenanceText?.contains("원 관측 의미 검증 대기") == true)
        XCTAssertTrue(selected.provenanceText?.contains("outdoor_station_scenario_v1") == true)
        XCTAssertTrue(coordinator.viewState.hasRetainedSelections)

        let selectedState = coordinator.viewState
        staleActions.selectHistory(fixture.tripID, nil)
        staleActions.setOrigin(.device)
        staleActions.setDate(fixture.now.addingTimeInterval(86_400))
        staleActions.refresh()
        XCTAssertEqual(coordinator.viewState, selectedState)

        coordinator.actions.clearSelections()
        await waitUntil {
            coordinator.viewState.status == .ready
                && coordinator.viewState.result?.trips.first?.selectedInputID == nil
        }
        XCTAssertFalse(coordinator.viewState.hasRetainedSelections)
    }

    func testLateOpenAndRetainedActionsCannotReplaceReopenedSameDayState() async throws {
        let fixture = try await DailyReportAppFixture()
        let controlled = ControllableTripStore(base: fixture.store)
        await controlled.prepareBlockedDailyFetch()
        let coordinator = TripDailyReportCoordinator(now: { fixture.now })

        coordinator.open(store: controlled, origin: .uiTest)
        let firstActions = coordinator.actions
        await controlled.waitUntilDailyFetchIsBlocked()
        firstActions.close()
        coordinator.open(store: controlled, origin: .uiTest)
        await waitUntil { coordinator.viewState.status == .ready }
        coordinator.actions.selectHistory(fixture.tripID, fixture.report.inputId)
        await waitUntil {
            coordinator.viewState.status == .ready
                && coordinator.viewState.result?.trips.first?.selectedInputID != nil
        }
        let reopenedState = coordinator.viewState
        let fetchesBeforeStaleActions = await controlled.dailyFetchCount()

        firstActions.refresh()
        firstActions.selectHistory(fixture.tripID, nil)
        firstActions.setOrigin(.device)
        firstActions.clearSelections()
        await controlled.releaseDailyFetch()
        let lateFetchCompleted = await waitUntilDailyFetchCompletes(
            controlled,
            minimum: fetchesBeforeStaleActions
        )
        XCTAssertTrue(lateFetchCompleted)

        XCTAssertEqual(coordinator.viewState, reopenedState)
        let fetchesAfterStaleActions = await controlled.dailyFetchCount()
        XCTAssertEqual(fetchesAfterStaleActions, fetchesBeforeStaleActions)
    }

    func testPendingInteractionBlocksAllDailyMutationsBeforeChangingState() async throws {
        let fixture = try await DailyReportAppFixture()
        let gate = DailyInteractionGate()
        let controlled = ControllableTripStore(base: fixture.store)
        let coordinator = TripDailyReportCoordinator(
            now: { fixture.now },
            interactionAllowed: { gate.allowed }
        )
        coordinator.open(store: controlled, origin: .uiTest)
        await waitUntil { coordinator.viewState.status == .ready }
        let actions = coordinator.actions
        let initialState = coordinator.viewState
        let initialFetches = await controlled.dailyFetchCount()

        gate.allowed = false
        actions.setDate(fixture.now.addingTimeInterval(86_400))
        actions.setOrigin(.device)
        actions.selectHistory(fixture.tripID, fixture.report.inputId)
        actions.refresh()
        actions.clearSelections()

        XCTAssertEqual(coordinator.viewState, initialState)
        let finalFetches = await controlled.dailyFetchCount()
        XCTAssertEqual(finalFetches, initialFetches)
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        attempts: Int = 400
    ) async {
        for _ in 0..<attempts {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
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
private final class DailyInteractionGate {
    var allowed = true
}

@MainActor
private struct DailyReportAppFixture {
    let database: DailyReportTemporaryDatabase
    let store: SQLiteTripStore
    let tripID: String
    let report: OutdoorStationScenarioReport
    let now: Date

    init() async throws {
        let database = try DailyReportTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let tripID = "daily-report-trip"
        _ = try await store.startTrip(
            StartTripCommand(
                id: tripID,
                startedAt: CalculationHistoryTestFixture.start,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "daily-start"
            )
        )
        _ = try await store.completeTrip(
            tripId: tripID,
            at: CalculationHistoryTestFixture.end,
            eventId: "daily-end"
        )
        _ = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: tripID,
                operationId: "daily-segments",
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
        let report = try CalculationHistoryTestFixture.report(
            trip: history.trip,
            segmentRevision: history.segmentRevision
        )
        let codec = OutdoorStationScenarioArchiveCodec()
        _ = try await store.saveTripCalculation(
            codec.makeSaveCommand(
                report: report,
                history: history,
                createdAt: CalculationHistoryTestFixture.end.addingTimeInterval(10)
            )
        )
        self.database = database
        self.store = store
        self.tripID = tripID
        self.report = report
        now = CalculationHistoryTestFixture.start.addingTimeInterval(3_600)
    }
}

private final class DailyReportTemporaryDatabase {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deulsum-daily-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("trip.sqlite")
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}
