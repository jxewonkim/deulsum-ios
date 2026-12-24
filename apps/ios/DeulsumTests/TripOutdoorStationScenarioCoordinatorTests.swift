import ExposureCore
import XCTest
@testable import Deulsum

@MainActor
final class TripOutdoorStationScenarioCoordinatorTests: XCTestCase {
    func testDefaultsRequireExplicitSegmentAgeIntensityAndThreeAssumptions() throws {
        let coordinator = TripOutdoorStationScenarioCoordinator()
        coordinator.configure(
            tripID: "trip",
            recordedTrip: Self.recordedTrip(),
            captureOrigin: .device,
            reference: Self.reference()
        )

        XCTAssertEqual(coordinator.viewState.status, .ready)
        XCTAssertEqual(coordinator.viewState.ageText, "")
        XCTAssertNil(coordinator.viewState.intensity)
        XCTAssertFalse(coordinator.viewState.stationApplicationConfirmed)
        XCTAssertFalse(coordinator.viewState.asiaSeoulHourlyEndTimeConfirmed)
        XCTAssertFalse(coordinator.viewState.epaPopulationMeanConfirmed)
        XCTAssertEqual(coordinator.viewState.segments.map(\.id), ["outdoor"])
        XCTAssertFalse(try XCTUnwrap(coordinator.viewState.segments.first).isSelected)

        coordinator.actions.calculate()

        XCTAssertEqual(coordinator.viewState.status, .unavailable)
        let message = try XCTUnwrap(coordinator.viewState.message)
        XCTAssertTrue(message.contains("실외 구간"))
        XCTAssertTrue(message.contains("연령"))
        XCTAssertTrue(message.contains("EPA 강도"))
        XCTAssertTrue(message.contains("측정소 적용"))
        XCTAssertNil(coordinator.acceptedReport)
    }

    func testExplicitScenarioCalculatesSelectedOutdoorTimeAndKeepsPMMissingIndependent() throws {
        let coordinator = TripOutdoorStationScenarioCoordinator()
        coordinator.configure(
            tripID: "trip",
            recordedTrip: Self.recordedTrip(),
            captureOrigin: .uiTest,
            reference: Self.reference(source: .uiTestFixture)
        )
        coordinator.actions.toggleSegment("outdoor")
        coordinator.actions.setAgeText("21")
        coordinator.actions.setIntensity(.moderate)
        coordinator.actions.setStationApplicationConfirmed(true)
        coordinator.actions.setAsiaSeoulHourlyEndTimeConfirmed(true)
        coordinator.actions.setEPAPopulationMeanConfirmed(true)
        coordinator.actions.calculate()

        XCTAssertEqual(coordinator.viewState.status, .calculated)
        let report = try XCTUnwrap(coordinator.acceptedReport)
        XCTAssertTrue(report.isSynthetic)
        XCTAssertEqual(report.coverage.totalSeconds, 1_800)
        XCTAssertEqual(report.coverage.selectedSegmentSeconds, 1_200)
        XCTAssertEqual(report.calculation.pollutants.pm25.calculatedSeconds, 1_200)
        XCTAssertEqual(report.calculation.pollutants.pm25.doseUg, 0)
        XCTAssertEqual(report.calculation.pollutants.pm10.calculatedSeconds, 0)
        XCTAssertNil(report.calculation.pollutants.pm10.doseUg)
        XCTAssertEqual(report.exposureInput.modelVersion, "outdoor_station_scenario_v1")
        XCTAssertEqual(report.inputSnapshot.observationSource, .syntheticFixture)
        let snapshotPM25 = try XCTUnwrap(
            report.inputSnapshot.observations.first(where: { $0.pollutant == .pm25 })
        )
        XCTAssertEqual(snapshotPM25.rawValue, "0")
        XCTAssertFalse(snapshotPM25.exposureEligible)
        XCTAssertNil(snapshotPM25.intervalStartedAt)

        let presentation = try XCTUnwrap(coordinator.viewState.result)
        XCTAssertEqual(presentation.pm25.doseText, "산정 가능한 구간 소계 0 µg")
        XCTAssertEqual(presentation.pm10.doseText, "미산정")
        XCTAssertTrue(presentation.pm10.reasonText.contains("원자료 값 없음"))
        XCTAssertTrue(presentation.intervalReasonTexts.contains(where: { $0.contains("실외가 아닌 구간") }))
    }

    func testAnyDraftChangeInvalidatesCalculatedSnapshotWithoutChangingReference() throws {
        let coordinator = configuredAndCalculatedCoordinator()
        let previous = try XCTUnwrap(coordinator.acceptedReport)

        coordinator.actions.setAgeText("45")

        XCTAssertEqual(coordinator.viewState.status, .ready)
        XCTAssertNil(coordinator.viewState.result)
        XCTAssertNil(coordinator.acceptedReport)
        XCTAssertEqual(coordinator.viewState.stationText, previous.station.name)
        XCTAssertEqual(coordinator.viewState.ageText, "45")

        coordinator.actions.calculate()
        XCTAssertEqual(coordinator.viewState.status, .calculated)
        XCTAssertNotEqual(coordinator.acceptedReport?.inputId, previous.inputId)

        coordinator.invalidate()
        XCTAssertEqual(coordinator.viewState.status, .idle)
        XCTAssertNil(coordinator.acceptedReport)
    }

    func testWrongTripAndMalformedReferenceStayFailureWithoutSyntheticFallback() {
        let coordinator = TripOutdoorStationScenarioCoordinator()
        coordinator.configure(
            tripID: "wrong",
            recordedTrip: Self.recordedTrip(),
            captureOrigin: .device,
            reference: Self.reference()
        )
        XCTAssertEqual(coordinator.viewState.status, .failure)
        XCTAssertNil(coordinator.acceptedReport)

        coordinator.configure(
            tripID: "trip",
            recordedTrip: Self.recordedTrip(),
            captureOrigin: .device,
            reference: Self.reference(collectionStatus: "unknown")
        )
        coordinator.actions.toggleSegment("outdoor")
        coordinator.actions.setAgeText("21")
        coordinator.actions.setIntensity(.moderate)
        coordinator.actions.setStationApplicationConfirmed(true)
        coordinator.actions.setAsiaSeoulHourlyEndTimeConfirmed(true)
        coordinator.actions.setEPAPopulationMeanConfirmed(true)
        coordinator.actions.calculate()
        XCTAssertEqual(coordinator.viewState.status, .failure)
        XCTAssertNil(coordinator.acceptedReport)
    }

    func testRetainedActionsCannotMutateSameTripRefreshOrAnotherTrip() {
        for targetID in ["trip", "trip-b"] {
            let coordinator = TripOutdoorStationScenarioCoordinator()
            coordinator.configure(
                tripID: "trip",
                recordedTrip: Self.recordedTrip(),
                captureOrigin: .uiTest,
                reference: Self.reference(source: .uiTestFixture)
            )
            let staleActions = coordinator.actions
            coordinator.invalidate()
            coordinator.configure(
                tripID: targetID,
                recordedTrip: Self.recordedTrip(id: targetID),
                captureOrigin: .uiTest,
                reference: Self.reference(source: .uiTestFixture)
            )
            let expected = coordinator.viewState

            staleActions.toggleSegment("outdoor")
            staleActions.setAgeText("21")
            staleActions.setIntensity(.moderate)
            staleActions.setStationApplicationConfirmed(true)
            staleActions.setAsiaSeoulHourlyEndTimeConfirmed(true)
            staleActions.setEPAPopulationMeanConfirmed(true)
            staleActions.calculate()

            XCTAssertEqual(coordinator.viewState, expected)
            XCTAssertNil(coordinator.acceptedReport)
        }
    }

    func testReuseCarriesOnlyAgeAndIntensityAndRequiresCurrentSelectionsAndAssumptionsAgain() throws {
        let coordinator = configuredAndCalculatedCoordinator()
        let prior = try XCTUnwrap(coordinator.acceptedReport)
        let staleActions = coordinator.actions

        coordinator.reuseInputs(from: prior)

        XCTAssertEqual(coordinator.viewState.status, .ready)
        XCTAssertEqual(coordinator.viewState.ageText, "21")
        XCTAssertEqual(coordinator.viewState.intensity, .moderate)
        XCTAssertTrue(coordinator.viewState.segments.allSatisfy { !$0.isSelected })
        XCTAssertFalse(coordinator.viewState.stationApplicationConfirmed)
        XCTAssertFalse(coordinator.viewState.asiaSeoulHourlyEndTimeConfirmed)
        XCTAssertFalse(coordinator.viewState.epaPopulationMeanConfirmed)
        XCTAssertNil(coordinator.acceptedReport)
        XCTAssertTrue(coordinator.viewState.message?.contains("다시 선택") == true)

        staleActions.setAgeText("45")
        staleActions.setStationApplicationConfirmed(true)
        staleActions.calculate()
        XCTAssertEqual(coordinator.viewState.ageText, "21")
        XCTAssertFalse(coordinator.viewState.stationApplicationConfirmed)

        coordinator.actions.calculate()
        XCTAssertEqual(coordinator.viewState.status, .unavailable)
        XCTAssertNil(coordinator.acceptedReport)
    }

    private func configuredAndCalculatedCoordinator() -> TripOutdoorStationScenarioCoordinator {
        let coordinator = TripOutdoorStationScenarioCoordinator()
        coordinator.configure(
            tripID: "trip",
            recordedTrip: Self.recordedTrip(),
            captureOrigin: .uiTest,
            reference: Self.reference(source: .uiTestFixture)
        )
        coordinator.actions.toggleSegment("outdoor")
        coordinator.actions.setAgeText("21")
        coordinator.actions.setIntensity(.moderate)
        coordinator.actions.setStationApplicationConfirmed(true)
        coordinator.actions.setAsiaSeoulHourlyEndTimeConfirmed(true)
        coordinator.actions.setEPAPopulationMeanConfirmed(true)
        coordinator.actions.calculate()
        return coordinator
    }
}

extension TripOutdoorStationScenarioCoordinatorTests {
    static let start = utc("2026-09-14T00:30:00Z")
    static let end = utc("2026-09-14T01:00:00Z")

    static func recordedTrip(id: String = "trip") -> CompletedTripExposureReportRequest {
        CompletedTripExposureReportRequest(
            trip: TripInput(
                id: id,
                startedAt: start,
                endedAt: end,
                timeZone: "Asia/Seoul"
            ),
            tripState: .completed,
            tripRevision: 3,
            segmentRevision: 2,
            segments: [
                CompletedTripReportSegment(
                    id: "outdoor",
                    startedAt: start,
                    endedAt: start.addingTimeInterval(1_200),
                    environment: .outdoor,
                    activity: .walking
                ),
                CompletedTripReportSegment(
                    id: "subway",
                    startedAt: start.addingTimeInterval(1_200),
                    endedAt: end,
                    environment: .subwayCar,
                    activity: .riding
                ),
            ]
        )
    }

    static func reference(
        source: PublicObservationReferenceSource = .airKoreaServer,
        collectionStatus: String = "succeeded"
    ) -> PublicObservationReferenceResult {
        let sourceID: String
        let adapter: String
        switch source {
        case .airKoreaServer:
            sourceID = "airkorea"
            adapter = "airkorea-outdoor-v1"
#if DEBUG
        case .uiTestFixture:
            sourceID = "synthetic_airkorea"
            adapter = "synthetic-airkorea-outdoor-v1"
#endif
        }
        let received = utc("2026-09-14T01:03:00Z")
        return PublicObservationReferenceResult(
            source: source,
            stationID: "station",
            stationName: "종로구",
            regionID: "seoul-jongno",
            requestedFrom: start,
            requestedTo: end.addingTimeInterval(3_600),
            requestedFromText: "2026-09-14T00:30:00.000Z",
            requestedToText: "2026-09-14T02:00:00.000Z",
            collectionStatus: collectionStatus,
            items: [
                item(
                    id: "pm25",
                    pollutant: "pm25",
                    value: 0,
                    quality: .valueUnverified,
                    sourceID: sourceID,
                    adapter: adapter,
                    received: received
                ),
                item(
                    id: "pm10",
                    pollutant: "pm10",
                    value: nil,
                    quality: .missing,
                    sourceID: sourceID,
                    adapter: adapter,
                    received: received
                ),
            ]
        )
    }

    static func item(
        id: String,
        pollutant: String,
        value: Double?,
        quality: PublicObservationReferenceQuality,
        sourceID: String,
        adapter: String,
        received: Date
    ) -> PublicObservationReferenceItem {
        PublicObservationReferenceItem(
            id: id,
            revision: 1,
            sourceID: sourceID,
            adapterVersion: adapter,
            stationID: "station",
            rawTime: "2026-09-14 10:00",
            observedAt: utc("2026-09-14T01:00:00Z"),
            timeZoneAssumption: "Asia/Seoul",
            receivedAt: received,
            lastReceivedAt: received,
            pollutant: pollutant,
            unit: "ug/m3",
            stationNameOrigin: "request_scope",
            rawValuePresent: true,
            rawValue: value.map { $0 == 0 ? "0" : String($0) },
            rawFlagPresent: true,
            rawFlag: nil,
            valueUgPerM3: value,
            quality: quality,
            qualityReason: quality == .missing
                ? "upstream_missing_value"
                : "semantic_validation_pending",
            semanticValidationStatus: "pending",
            exposureEligible: false,
            intervalStartedAt: nil,
            intervalEndedAt: nil
        )
    }

    static func utc(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }
}
