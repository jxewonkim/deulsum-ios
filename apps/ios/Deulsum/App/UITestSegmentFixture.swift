#if DEBUG
import ExposureCore
import Foundation
import TripCore

enum UITestSegmentFixture {
    static let tripId = "ui-segment-trip"
    static let segmentId = "ui-segment-seed-confirmed"
    static let routeTargetTripId = "ui-route-target-trip"
    static let outdoorScenarioTripId = "ui-outdoor-scenario-trip"
    static let outdoorScenarioSegmentId = "ui-outdoor-scenario-segment"
    static let dailyReportPrimaryTripId = "ui-daily-report-primary"
    static let dailyReportOverlapTripId = "ui-daily-report-overlap"
    static let dailyReportPrimarySegmentId = "ui-daily-report-outdoor"

    static func seed(in store: any TripStore) async throws {
        let startedAt = try fixtureDate(
            year: 2026,
            month: 9,
            day: 10,
            hour: 23,
            minute: 50
        )
        let endedAt = startedAt.addingTimeInterval(30 * 60)
        if try await store.fetchTripDetails(id: tripId) == nil {
            _ = try await store.startTrip(
                StartTripCommand(
                    id: tripId,
                    startedAt: startedAt,
                    recordingMode: .manual,
                    captureOrigin: .uiTest,
                    eventId: "ui-segment-start"
                )
            )
            _ = try await store.completeTrip(
                tripId: tripId,
                at: endedAt,
                eventId: "ui-segment-complete"
            )
        }

        guard let snapshot = try await store.fetchTripSegmentSnapshot(tripId: tripId) else {
            throw TripStoreError.tripNotFound(tripId)
        }
        guard snapshot.revision == 0 else { return }
        _ = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: tripId,
                operationId: "ui-segment-seed-operation",
                expectedSegmentRevision: 0,
                editedAt: endedAt.addingTimeInterval(1),
                segments: [
                    TripSegmentInput(
                        id: segmentId,
                        startedAt: startedAt.addingTimeInterval(5 * 60),
                        endedAt: startedAt.addingTimeInterval(15 * 60),
                        environment: .subwayCar,
                        activity: .riding,
                        lineLabel: "합성 노선",
                        originStationLabel: "합성 출발",
                        destinationStationLabel: "합성 도착",
                        isTransfer: true
                    )
                ]
            )
        )
    }

    static func seedRouteTarget(in store: any TripStore) async throws {
        let startedAt = try fixtureDate(
            year: 2026,
            month: 9,
            day: 12,
            hour: 7,
            minute: 0
        )
        guard try await store.fetchTripDetails(id: routeTargetTripId) == nil else { return }
        _ = try await store.startTrip(
            StartTripCommand(
                id: routeTargetTripId,
                startedAt: startedAt,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "ui-route-target-start"
            )
        )
        _ = try await store.completeTrip(
            tripId: routeTargetTripId,
            at: startedAt.addingTimeInterval(30 * 60),
            eventId: "ui-route-target-complete"
        )
    }

    static func seedOutdoorScenario(in store: any TripStore) async throws {
        let startedAt = try fixtureDate(
            year: 2026,
            month: 9,
            day: 10,
            hour: 23,
            minute: 50
        )
        let endedAt = startedAt.addingTimeInterval(30 * 60)
        if try await store.fetchTripDetails(id: outdoorScenarioTripId) == nil {
            _ = try await store.startTrip(
                StartTripCommand(
                    id: outdoorScenarioTripId,
                    startedAt: startedAt,
                    recordingMode: .manual,
                    captureOrigin: .uiTest,
                    eventId: "ui-outdoor-scenario-start"
                )
            )
            _ = try await store.completeTrip(
                tripId: outdoorScenarioTripId,
                at: endedAt,
                eventId: "ui-outdoor-scenario-complete"
            )
        }
        guard let snapshot = try await store.fetchTripSegmentSnapshot(
            tripId: outdoorScenarioTripId
        ) else {
            throw TripStoreError.tripNotFound(outdoorScenarioTripId)
        }
        guard snapshot.revision == 0 else { return }
        _ = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: outdoorScenarioTripId,
                operationId: "ui-outdoor-scenario-segments",
                expectedSegmentRevision: 0,
                editedAt: endedAt.addingTimeInterval(1),
                segments: [
                    TripSegmentInput(
                        id: outdoorScenarioSegmentId,
                        startedAt: startedAt,
                        endedAt: startedAt.addingTimeInterval(20 * 60),
                        environment: .outdoor,
                        activity: .walking
                    ),
                    TripSegmentInput(
                        id: "ui-outdoor-scenario-subway",
                        startedAt: startedAt.addingTimeInterval(20 * 60),
                        endedAt: endedAt,
                        environment: .subwayCar,
                        activity: .riding
                    ),
                ]
            )
        )
    }

    static func seedDailyReport(in store: any TripStore, now: Date) async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: SQLiteTripStore.supportedTimeZone)!
        let day = calendar.startOfDay(for: now)
        guard let primaryStart = calendar.date(byAdding: .hour, value: 10, to: day) else {
            throw TripStoreError.invalidTime
        }
        let primaryEnd = primaryStart.addingTimeInterval(30 * 60)
        let overlapStart = primaryStart.addingTimeInterval(20 * 60)
        let overlapEnd = primaryStart.addingTimeInterval(40 * 60)

        try await seedCompletedTrip(
            id: dailyReportPrimaryTripId,
            start: primaryStart,
            end: primaryEnd,
            store: store
        )
        try await seedCompletedTrip(
            id: dailyReportOverlapTripId,
            start: overlapStart,
            end: overlapEnd,
            store: store
        )

        guard let segmentSnapshot = try await store.fetchTripSegmentSnapshot(
            tripId: dailyReportPrimaryTripId
        ) else {
            throw TripStoreError.tripNotFound(dailyReportPrimaryTripId)
        }
        if segmentSnapshot.revision == 0 {
            _ = try await store.replaceTripSegments(
                ReplaceTripSegmentsCommand(
                    tripId: dailyReportPrimaryTripId,
                    operationId: "ui-daily-report-segments",
                    expectedSegmentRevision: 0,
                    editedAt: primaryEnd.addingTimeInterval(1),
                    segments: [
                        TripSegmentInput(
                            id: dailyReportPrimarySegmentId,
                            startedAt: primaryStart,
                            endedAt: primaryEnd,
                            environment: .outdoor,
                            activity: .walking
                        )
                    ]
                )
            )
        }

        guard let history = try await store.fetchTripCalculationHistory(
            tripId: dailyReportPrimaryTripId
        ), let endedAt = history.trip.endedAt else {
            throw TripStoreError.tripNotFound(dailyReportPrimaryTripId)
        }
        let report = try dailyReportScenario(
            history: history,
            endedAt: endedAt,
            calendar: calendar
        )
        let codec = OutdoorStationScenarioArchiveCodec()
        let existingArchive = try await store.fetchTripCalculation(
            tripId: dailyReportPrimaryTripId,
            inputId: report.inputId
        )?.archive
        let command = try codec.makeSaveCommand(
            report: report,
            history: history,
            createdAt: primaryEnd.addingTimeInterval(2),
            existingArchive: existingArchive
        )
        _ = try await store.saveTripCalculation(command)
    }

    private static func seedCompletedTrip(
        id: String,
        start: Date,
        end: Date,
        store: any TripStore
    ) async throws {
        guard try await store.fetchTripDetails(id: id) == nil else { return }
        _ = try await store.startTrip(
            StartTripCommand(
                id: id,
                startedAt: start,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "\(id)-start"
            )
        )
        _ = try await store.completeTrip(
            tripId: id,
            at: end,
            eventId: "\(id)-complete"
        )
    }

    private static func dailyReportScenario(
        history: TripCalculationHistorySnapshot,
        endedAt: Date,
        calendar: Calendar
    ) throws -> OutdoorStationScenarioReport {
        let trip = history.trip
        guard let observationEnd = calendar.date(
            bySettingHour: calendar.component(.hour, from: trip.startedAt) + 1,
            minute: 0,
            second: 0,
            of: trip.startedAt
        ) else {
            throw TripStoreError.invalidTime
        }
        let rawTime = rawObservationTime(observationEnd, calendar: calendar)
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
                segmentRevision: history.segmentRevision,
                segments: [
                    CompletedTripReportSegment(
                        id: dailyReportPrimarySegmentId,
                        startedAt: trip.startedAt,
                        endedAt: endedAt,
                        environment: .outdoor,
                        activity: .walking
                    )
                ]
            ),
            tripOrigin: .uiTest,
            observationSource: .syntheticFixture,
            collectionStatus: .succeeded,
            selectedSegmentIds: [dailyReportPrimarySegmentId],
            station: OutdoorStationScenarioStation(
                id: "ui-daily-station",
                name: "UI 시험용 합성 측정소",
                regionId: "ui-daily-region"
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
                dailyObservation(
                    id: "ui-daily-pm25",
                    pollutant: .pm25,
                    rawTime: rawTime,
                    observedAt: observationEnd,
                    rawValue: "5",
                    value: 5,
                    quality: .valueUnverified,
                    reason: "semantic_validation_pending"
                ),
                dailyObservation(
                    id: "ui-daily-pm10",
                    pollutant: .pm10,
                    rawTime: rawTime,
                    observedAt: observationEnd,
                    rawValue: nil,
                    value: nil,
                    quality: .missing,
                    reason: "upstream_missing_value"
                )
            ],
            ageYears: 21,
            intensity: .moderate,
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

    private static func dailyObservation(
        id: String,
        pollutant: Pollutant,
        rawTime: String,
        observedAt: Date,
        rawValue: String?,
        value: Double?,
        quality: OutdoorStationObservationQuality,
        reason: String
    ) -> OutdoorStationScenarioObservation {
        OutdoorStationScenarioObservation(
            source: .syntheticFixture,
            recordReference: ConcentrationRecordReference(
                recordId: id,
                revision: 1,
                sourceId: "synthetic_airkorea",
                adapterVersion: "synthetic-airkorea-outdoor-v1"
            ),
            stationId: "ui-daily-station",
            stationName: "UI 시험용 합성 측정소",
            stationNameOrigin: "request_scope",
            regionId: "ui-daily-region",
            pollutant: pollutant,
            unit: "ug/m3",
            rawTime: rawTime,
            observedAt: observedAt,
            timeZoneAssumption: "Asia/Seoul",
            receivedAt: observedAt.addingTimeInterval(180),
            lastReceivedAt: observedAt.addingTimeInterval(180),
            rawValuePresent: true,
            rawValue: rawValue,
            rawFlagPresent: true,
            rawFlag: nil,
            valueUgPerM3: value,
            quality: quality,
            qualityReason: reason,
            semanticValidationStatus: .pending,
            exposureEligible: false,
            intervalStartedAt: nil,
            intervalEndedAt: nil
        )
    }

    private static func rawObservationTime(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(
            format: "%04d-%02d-%02d %02d:%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0,
            components.hour ?? 0,
            components.minute ?? 0
        )
    }

    private static func fixtureDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int
    ) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: SQLiteTripStore.supportedTimeZone)!
        guard let date = calendar.date(
            from: DateComponents(
                year: year,
                month: month,
                day: day,
                hour: hour,
                minute: minute,
                second: 0
            )
        ) else {
            throw TripStoreError.invalidTime
        }
        return date
    }
}
#endif
