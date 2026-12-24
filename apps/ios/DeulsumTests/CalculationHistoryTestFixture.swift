import ExposureCore
import Foundation
import TripCore

enum CalculationHistoryTestFixture {
    static let start = ISO8601DateFormatter().date(from: "2026-09-14T00:30:00Z")!
    static let end = ISO8601DateFormatter().date(from: "2026-09-14T01:00:00Z")!

    static func trip(
        id: String = "history-trip",
        revision: Int = 3,
        captureOrigin: CaptureOrigin = .uiTest
    ) -> TripRecord {
        TripRecord(
            id: id,
            startedAt: start,
            endedAt: end,
            state: .completed,
            timeZone: "Asia/Seoul",
            revision: revision,
            recordingMode: .manual,
            lastCheckpointAt: end,
            captureOrigin: captureOrigin
        )
    }

    static func history(
        trip: TripRecord = trip(),
        segmentRevision: Int = 2,
        generation: String = "generation-history",
        deletionEpoch: Int = 0,
        histories: [TripCalculationHistoryHeader] = []
    ) -> TripCalculationHistorySnapshot {
        TripCalculationHistorySnapshot(
            trip: trip,
            segmentRevision: segmentRevision,
            context: TripCalculationContext(
                tripId: trip.id,
                generation: generation,
                deletionEpoch: deletionEpoch
            ),
            histories: histories
        )
    }

    static func report(
        trip: TripRecord = trip(),
        segmentRevision: Int = 2,
        age: Double = 21,
        intensity: EPAIntensityClass = .moderate,
        pm25Value: Double = 13
    ) throws -> OutdoorStationScenarioReport {
        let endedAt = trip.endedAt ?? end
        let request = OutdoorStationScenarioRequest(
            recordedTrip: CompletedTripExposureReportRequest(
                trip: TripInput(
                    id: trip.id,
                    startedAt: trip.startedAt,
                    endedAt: endedAt,
                    timeZone: trip.timeZone
                ),
                tripState: .completed,
                tripRevision: trip.revision,
                segmentRevision: segmentRevision,
                segments: [
                    CompletedTripReportSegment(
                        id: "outdoor",
                        startedAt: trip.startedAt,
                        endedAt: trip.startedAt.addingTimeInterval(1_200),
                        environment: .outdoor,
                        activity: .walking
                    ),
                    CompletedTripReportSegment(
                        id: "subway",
                        startedAt: trip.startedAt.addingTimeInterval(1_200),
                        endedAt: endedAt,
                        environment: .subwayCar,
                        activity: .riding
                    ),
                ]
            ),
            tripOrigin: origin(trip.captureOrigin),
            observationSource: .syntheticFixture,
            collectionStatus: .succeeded,
            selectedSegmentIds: ["outdoor"],
            station: OutdoorStationScenarioStation(
                id: "station",
                name: "합성 측정소",
                regionId: "seoul-test"
            ),
            referenceRange: OutdoorStationScenarioReferenceRange(
                startedAt: Date(
                    timeIntervalSince1970: floor(trip.startedAt.timeIntervalSince1970 * 1_000) / 1_000
                ),
                endedAt: Date(
                    timeIntervalSince1970: ceil((endedAt.timeIntervalSince1970 + 3_600) * 1_000) / 1_000
                )
            ),
            observations: [
                observation(
                    id: "pm25",
                    pollutant: .pm25,
                    rawValue: String(pm25Value),
                    value: pm25Value,
                    quality: .valueUnverified,
                    qualityReason: "semantic_validation_pending"
                ),
                observation(
                    id: "pm10",
                    pollutant: .pm10,
                    rawValue: nil,
                    value: nil,
                    quality: .missing,
                    qualityReason: "upstream_missing_value"
                ),
            ],
            ageYears: age,
            intensity: intensity,
            assumptions: OutdoorStationScenarioAssumptions(
                stationApplicationConfirmed: true,
                asiaSeoulHourlyEndTimeConfirmed: true,
                epaPopulationMeanConfirmed: true
            )
        )
        let result = try OutdoorStationScenarioBuilder().build(request)
        guard let report = result.report else {
            throw OutdoorStationScenarioError.calculationFailed
        }
        return report
    }

    static func header(
        report: OutdoorStationScenarioReport,
        archive: Data,
        createdAt: Date = start.addingTimeInterval(2_000),
        archiveFormat: String = TripCalculationArchiveFormat.outdoorStationArchiveV1.rawValue
    ) -> TripCalculationHistoryHeader {
        TripCalculationHistoryHeader(
            inputId: report.inputId,
            tripId: report.inputReference.tripId,
            kind: TripCalculationKind.outdoorStationScenario.rawValue,
            policyVersion: report.policyVersion,
            modelVersion: report.modelVersion,
            archiveFormat: archiveFormat,
            tripRevision: report.inputReference.tripRevision,
            segmentRevision: report.inputReference.segmentRevision,
            tripStartedAt: report.inputSnapshot.recordedTrip.trip.startedAt,
            tripEndedAt: report.inputSnapshot.recordedTrip.trip.endedAt,
            timeZone: report.inputSnapshot.recordedTrip.trip.timeZone,
            captureOrigin: .uiTest,
            isSynthetic: report.isSynthetic,
            createdAt: createdAt,
            payloadByteCount: archive.count,
            payloadDigest: String(repeating: "0", count: 64)
        )
    }

    private static func observation(
        id: String,
        pollutant: Pollutant,
        rawValue: String?,
        value: Double?,
        quality: OutdoorStationObservationQuality,
        qualityReason: String
    ) -> OutdoorStationScenarioObservation {
        let received = ISO8601DateFormatter().date(from: "2026-09-14T01:03:00Z")!
        return OutdoorStationScenarioObservation(
            source: .syntheticFixture,
            recordReference: ConcentrationRecordReference(
                recordId: id,
                revision: 1,
                sourceId: "synthetic_airkorea",
                adapterVersion: "synthetic-airkorea-outdoor-v1"
            ),
            stationId: "station",
            stationName: "합성 측정소",
            stationNameOrigin: "request_scope",
            regionId: "seoul-test",
            pollutant: pollutant,
            unit: "ug/m3",
            rawTime: "2026-09-14 10:00",
            observedAt: ISO8601DateFormatter().date(from: "2026-09-14T01:00:00Z")!,
            timeZoneAssumption: "Asia/Seoul",
            receivedAt: received,
            lastReceivedAt: received,
            rawValuePresent: true,
            rawValue: rawValue,
            rawFlagPresent: true,
            rawFlag: nil,
            valueUgPerM3: value,
            quality: quality,
            qualityReason: qualityReason,
            semanticValidationStatus: .pending,
            exposureEligible: false,
            intervalStartedAt: nil,
            intervalEndedAt: nil
        )
    }

    private static func origin(_ value: CaptureOrigin) -> OutdoorStationScenarioTripOrigin {
        switch value {
        case .device: .device
        case .simulator: .simulator
        case .uiTest: .uiTest
        }
    }
}
