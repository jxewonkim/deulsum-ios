import XCTest
@testable import ExposureCore

final class OutdoorStationScenarioBuilderTests: XCTestCase {
    private let start = OutdoorStationScenarioBuilderTests.utc("2026-09-14T00:30:00Z")
    private let end = OutdoorStationScenarioBuilderTests.utc("2026-09-14T01:00:00Z")

    func testExplicitPublicScenarioCalculatesPM25AndKeepsMissingPM10Uncalculated() throws {
        let request = makeRequest(
            observations: [
                observation(id: "pm25", pollutant: .pm25, value: 10, quality: .valueUnverified),
                observation(id: "pm10", pollutant: .pm10, value: nil, quality: .missing),
            ]
        )

        let result = try OutdoorStationScenarioBuilder().build(request)
        let report = try XCTUnwrap(result.report)

        XCTAssertEqual(result.status, .calculated)
        XCTAssertFalse(report.isSynthetic)
        XCTAssertEqual(try XCTUnwrap(report.calculation.pollutants.pm25.doseUg), 8.4, accuracy: 1e-12)
        XCTAssertNil(report.calculation.pollutants.pm10.doseUg)
        XCTAssertEqual(report.calculation.pollutants.pm25.scopeSeconds, 1_800)
        XCTAssertEqual(report.calculation.pollutants.pm25.calculatedSeconds, 1_800)
        XCTAssertEqual(report.calculation.pollutants.pm25.modeledConcentrationSeconds, 1_800)
        XCTAssertEqual(report.calculation.pollutants.pm25.coverage, .full)
        XCTAssertEqual(report.calculation.pollutants.pm10.calculatedSeconds, 0)
        XCTAssertEqual(report.calculation.pollutants.pm10.coverage, .none)
        XCTAssertEqual(
            report.calculation.pollutants.pm25.sourceReferences,
            [ConcentrationSourceReference(
                sourceId: "airkorea",
                sourceVersion: "airkorea-outdoor-v1",
                status: .modeled
            )]
        )
        XCTAssertEqual(report.coverage.selectedSegmentSeconds, 1_800)
        XCTAssertEqual(report.observations.first(where: { $0.id == "pm25" })?.reasons, [.applied])
        XCTAssertEqual(
            report.intervals.first?.pm10.reasons,
            [.sourceMissing]
        )
        XCTAssertEqual(report.exposureInput.modelVersion, OutdoorStationScenarioBuilder.modelVersion)
        XCTAssertEqual(report.modelVersion, "outdoor_station_scenario_v1")
        XCTAssertEqual(report.observationSource, .publicAirKorea)
        XCTAssertEqual(report.inputSnapshot.collectionStatus, .succeeded)
        XCTAssertEqual(report.inputSnapshot.observations.map(\.recordReference.recordId), ["pm10", "pm25"])
        XCTAssertEqual(Set(report.inputSnapshot.observations), Set(request.observations))
        XCTAssertFalse(report.exposureInput.isSynthetic)
    }

    func testMissingChoicesReturnStableUnavailableReasonsWithoutAReport() throws {
        let request = makeRequest(
            selectedSegmentIds: [],
            observations: [observation(id: "pm25", pollutant: .pm25, value: 10)],
            ageYears: nil,
            intensity: nil,
            assumptions: OutdoorStationScenarioAssumptions(
                stationApplicationConfirmed: false,
                asiaSeoulHourlyEndTimeConfirmed: false,
                epaPopulationMeanConfirmed: false
            )
        )

        let result = try OutdoorStationScenarioBuilder().build(request)

        XCTAssertEqual(result.status, .unavailable)
        XCTAssertNil(result.report)
        XCTAssertEqual(
            result.unavailableReasons,
            [
                .ageMissing,
                .asiaSeoulHourlyEndTimeNotConfirmed,
                .epaPopulationMeanNotConfirmed,
                .intensityMissing,
                .segmentSelectionMissing,
                .stationApplicationNotConfirmed,
            ]
        )

        let child = try OutdoorStationScenarioBuilder().build(
            makeRequest(
                observations: [observation(id: "pm25", pollutant: .pm25, value: 10)],
                ageYears: 16
            )
        )
        XCTAssertEqual(child.unavailableReasons, [.ageOutOfScope])
    }

    func testNonHourlyAndFlagMissingCandidatesStayAuditedAndDoNotCreateCoverage() throws {
        let nonHourly = observation(
            id: "non-hourly",
            pollutant: .pm25,
            rawTime: "2026-09-14 09:45",
            observedAt: Self.utc("2026-09-14T00:45:00Z"),
            value: 7
        )
        let flagMissing = observation(
            id: "flag-missing",
            pollutant: .pm10,
            value: 9,
            rawFlagPresent: false,
            qualityReason: "flag_field_missing"
        )
        let result = try OutdoorStationScenarioBuilder().build(
            makeRequest(observations: [nonHourly, flagMissing])
        )
        let report = try XCTUnwrap(result.report)

        XCTAssertNil(report.calculation.pollutants.pm25.doseUg)
        XCTAssertNil(report.calculation.pollutants.pm10.doseUg)
        XCTAssertEqual(
            report.observations.first(where: { $0.id == "non-hourly" })?.reasons,
            [.nonHourlyObservation]
        )
        XCTAssertEqual(
            report.observations.first(where: { $0.id == "flag-missing" })?.reasons,
            [.flagFieldMissing]
        )
        XCTAssertEqual(report.intervals.flatMap(\.pm25.reasons), [.noObservation])
        XCTAssertTrue(report.intervals.flatMap(\.pm10.reasons).contains(.flagFieldMissing))

        let combined = observation(
            id: "combined",
            pollutant: .pm25,
            rawTime: "2026-09-14 09:45",
            observedAt: Self.utc("2026-09-14T00:45:00Z"),
            value: 7,
            rawFlagPresent: false
        )
        let combinedReport = try XCTUnwrap(
            OutdoorStationScenarioBuilder().build(makeRequest(observations: [combined])).report
        )
        XCTAssertEqual(
            combinedReport.observations.first?.reasons,
            [.flagFieldMissing, .nonHourlyObservation]
        )
        XCTAssertEqual(combinedReport.intervals.first?.pm25.reasons, [.noObservation])
    }

    func testInputIdIsOrderIndependentAndChangesWithRevisionAndSyntheticProvenance() throws {
        let first = observation(id: "pm25", pollutant: .pm25, value: 10)
        let second = observation(id: "pm10", pollutant: .pm10, value: 20)
        let builder = OutdoorStationScenarioBuilder()
        let a = try XCTUnwrap(builder.build(makeRequest(observations: [first, second])).report)
        let b = try XCTUnwrap(builder.build(makeRequest(observations: [second, first])).report)
        XCTAssertEqual(a.inputId, b.inputId)

        let changed = observation(id: "pm25", revision: 2, pollutant: .pm25, value: 10)
        let changedReport = try XCTUnwrap(
            builder.build(makeRequest(observations: [changed, second])).report
        )
        XCTAssertNotEqual(a.inputId, changedReport.inputId)

        let synthetic = observation(
            id: "fixture",
            pollutant: .pm25,
            value: 10,
            source: .syntheticFixture
        )
        let syntheticReport = try XCTUnwrap(
            builder.build(makeRequest(
                observations: [synthetic],
                observationSource: .syntheticFixture
            )).report
        )
        XCTAssertTrue(syntheticReport.isSynthetic)
        XCTAssertTrue(syntheticReport.exposureInput.isSynthetic)
        XCTAssertEqual(
            syntheticReport.calculation.pollutants.pm25.sourceReferences.first?.sourceId,
            "synthetic_airkorea"
        )

        let changedCollection = copyRequest(
            makeRequest(observations: [first, second]),
            collectionStatus: .failed
        )
        XCTAssertNotEqual(
            a.inputId,
            try XCTUnwrap(builder.build(changedCollection).report).inputId
        )

        let changedSegment = CompletedTripReportSegment(
            id: "outdoor",
            startedAt: start,
            endedAt: end,
            environment: .outdoor,
            activity: .running
        )
        let changedSnapshot = copyRequest(
            makeRequest(observations: [first, second]),
            recordedTrip: CompletedTripExposureReportRequest(
                trip: makeRequest(observations: []).recordedTrip.trip,
                tripState: .completed,
                tripRevision: 2,
                segmentRevision: 1,
                segments: [changedSegment]
            )
        )
        XCTAssertNotEqual(
            a.inputId,
            try XCTUnwrap(builder.build(changedSnapshot).report).inputId
        )
    }

    func testAsiaSeoulMidnightAndTwentyFourHourLabelSplitOnlyThisTripByDay() throws {
        let midnightStart = Self.utc("2026-09-14T14:50:00Z")
        let midnightEnd = Self.utc("2026-09-14T15:20:00Z")
        let first = observation(
            id: "before-midnight",
            pollutant: .pm25,
            rawTime: "2026-09-14 24:00",
            observedAt: Self.utc("2026-09-14T15:00:00Z"),
            value: 10
        )
        let second = observation(
            id: "after-midnight",
            pollutant: .pm25,
            rawTime: "2026-09-15 01:00",
            observedAt: Self.utc("2026-09-14T16:00:00Z"),
            value: 10
        )
        let base = makeRequest(observations: [first, second])
        let request = OutdoorStationScenarioRequest(
            recordedTrip: CompletedTripExposureReportRequest(
                trip: TripInput(
                    id: "midnight-trip",
                    startedAt: midnightStart,
                    endedAt: midnightEnd,
                    timeZone: ExposureCalculator.supportedTimeZone
                ),
                tripState: .completed,
                tripRevision: 2,
                segmentRevision: 1,
                segments: [
                    CompletedTripReportSegment(
                        id: "outdoor",
                        startedAt: midnightStart,
                        endedAt: midnightEnd,
                        environment: .outdoor,
                        activity: .walking
                    ),
                ]
            ),
            tripOrigin: base.tripOrigin,
            observationSource: base.observationSource,
            collectionStatus: base.collectionStatus,
            selectedSegmentIds: base.selectedSegmentIds,
            station: base.station,
            referenceRange: OutdoorStationScenarioReferenceRange(
                startedAt: midnightStart,
                endedAt: midnightEnd.addingTimeInterval(3_600)
            ),
            observations: base.observations,
            ageYears: base.ageYears,
            intensity: base.intensity,
            assumptions: base.assumptions
        )

        let report = try XCTUnwrap(OutdoorStationScenarioBuilder().build(request).report)

        XCTAssertEqual(report.days.map(\.date), ["2026-09-14", "2026-09-15"])
        XCTAssertEqual(report.days[0].pollutants.pm25.scopeSeconds, 600)
        XCTAssertEqual(report.days[0].pollutants.pm25.calculatedSeconds, 600)
        XCTAssertEqual(report.days[1].pollutants.pm25.scopeSeconds, 1_200)
        XCTAssertEqual(report.days[1].pollutants.pm25.calculatedSeconds, 1_200)
        XCTAssertEqual(report.calculation.pollutants.pm25.calculatedSeconds, 1_800)
    }

    func testDuplicateLogicalIdentityAndSourceDiscriminatorConflictAreRejected() throws {
        let first = observation(id: "a", pollutant: .pm25, value: 10)
        let duplicate = observation(id: "b", pollutant: .pm25, value: 11)
        XCTAssertThrowsError(
            try OutdoorStationScenarioBuilder().build(
                makeRequest(observations: [first, duplicate])
            )
        ) { error in
            XCTAssertEqual(error as? OutdoorStationScenarioError, .duplicateObservationIdentity("b"))
        }

        var invalidSource = observation(id: "bad", pollutant: .pm25, value: 10)
        invalidSource = OutdoorStationScenarioObservation(
            source: .syntheticFixture,
            recordReference: invalidSource.recordReference,
            stationId: invalidSource.stationId,
            stationName: invalidSource.stationName,
            stationNameOrigin: invalidSource.stationNameOrigin,
            regionId: invalidSource.regionId,
            pollutant: invalidSource.pollutant,
            unit: invalidSource.unit,
            rawTime: invalidSource.rawTime,
            observedAt: invalidSource.observedAt,
            timeZoneAssumption: invalidSource.timeZoneAssumption,
            receivedAt: invalidSource.receivedAt,
            lastReceivedAt: invalidSource.lastReceivedAt,
            rawValuePresent: invalidSource.rawValuePresent,
            rawValue: invalidSource.rawValue,
            rawFlagPresent: invalidSource.rawFlagPresent,
            rawFlag: invalidSource.rawFlag,
            valueUgPerM3: invalidSource.valueUgPerM3,
            quality: invalidSource.quality,
            qualityReason: invalidSource.qualityReason,
            semanticValidationStatus: invalidSource.semanticValidationStatus,
            exposureEligible: invalidSource.exposureEligible,
            intervalStartedAt: nil,
            intervalEndedAt: nil
        )
        XCTAssertThrowsError(
            try OutdoorStationScenarioBuilder().build(makeRequest(
                observations: [invalidSource],
                observationSource: .syntheticFixture
            ))
        ) { error in
            XCTAssertEqual(error as? OutdoorStationScenarioError, .invalidObservation("bad"))
        }

        let synthetic = observation(
            id: "synthetic",
            pollutant: .pm10,
            value: 8,
            source: .syntheticFixture
        )
        XCTAssertThrowsError(
            try OutdoorStationScenarioBuilder().build(
                makeRequest(observations: [first, synthetic])
            )
        ) { error in
            XCTAssertEqual(
                error as? OutdoorStationScenarioError,
                .observationSourceMismatch("synthetic")
            )
        }

        let emptySynthetic = try XCTUnwrap(
            OutdoorStationScenarioBuilder().build(
                makeRequest(observations: [], observationSource: .syntheticFixture)
            ).report
        )
        XCTAssertTrue(emptySynthetic.isSynthetic)
        XCTAssertEqual(emptySynthetic.observationSource, .syntheticFixture)
        XCTAssertEqual(emptySynthetic.inputSnapshot.observationSource, .syntheticFixture)
    }

    func testStrictRawQualityCombinationsRejectContradictorySnapshots() throws {
        let contradictory: [OutdoorStationScenarioObservation] = [
            observation(
                id: "bogus-value",
                pollutant: .pm25,
                value: 10,
                rawValueOverride: .some("bogus")
            ),
            observation(
                id: "numeric-missing",
                pollutant: .pm25,
                value: nil,
                quality: .missing,
                rawValueOverride: .some("10")
            ),
            observation(
                id: "numeric-invalid",
                pollutant: .pm25,
                value: nil,
                quality: .invalidValue,
                rawValueOverride: .some("10")
            ),
        ]
        for item in contradictory {
            XCTAssertThrowsError(
                try OutdoorStationScenarioBuilder().build(makeRequest(observations: [item]))
            ) { error in
                XCTAssertEqual(
                    error as? OutdoorStationScenarioError,
                    .invalidObservation(item.recordReference.recordId)
                )
            }
        }

        let absent = observation(
            id: "absent",
            pollutant: .pm10,
            value: nil,
            quality: .missing,
            qualityReason: "value_field_missing",
            rawValuePresent: false,
            rawValueOverride: .some(nil)
        )
        XCTAssertNoThrow(
            try OutdoorStationScenarioBuilder().build(makeRequest(observations: [absent]))
        )
    }

    func testDuplicateRecordedSegmentsRejectBeforeDictionaryAndVeryLongTripRejectsPreflight() throws {
        let base = makeRequest(observations: [])
        let duplicate = base.recordedTrip.segments[0]
        let duplicatedRequest = copyRequest(
            base,
            recordedTrip: CompletedTripExposureReportRequest(
                trip: base.recordedTrip.trip,
                tripState: .completed,
                tripRevision: 2,
                segmentRevision: 1,
                segments: [duplicate, duplicate]
            )
        )
        XCTAssertThrowsError(try OutdoorStationScenarioBuilder().build(duplicatedRequest)) {
            XCTAssertEqual(
                $0 as? OutdoorStationScenarioError,
                .duplicateRecordedSegment("outdoor")
            )
        }

        let farEnd = start.addingTimeInterval(1_000_000_000_000)
        let longTrip = TripInput(
            id: "long",
            startedAt: start,
            endedAt: farEnd,
            timeZone: ExposureCalculator.supportedTimeZone
        )
        let longRequest = copyRequest(
            base,
            recordedTrip: CompletedTripExposureReportRequest(
                trip: longTrip,
                tripState: .completed,
                tripRevision: 1,
                segmentRevision: 0,
                segments: []
            ),
            referenceRange: OutdoorStationScenarioReferenceRange(
                startedAt: start,
                endedAt: farEnd.addingTimeInterval(3_600)
            ),
            selectedSegmentIds: []
        )
        XCTAssertThrowsError(try OutdoorStationScenarioBuilder().build(longRequest)) {
            XCTAssertEqual($0 as? OutdoorStationScenarioError, .invalidReferenceRange)
        }
    }

    func testNormalizedInputSnapshotRoundTripsWithoutChangingRawObservationFields() throws {
        let flagged = observation(
            id: "flagged",
            revision: 4,
            pollutant: .pm10,
            value: nil,
            quality: .flagged,
            rawValueOverride: .some("46"),
            rawFlagOverride: .some("점검중")
        )
        let request = makeRequest(
            observations: [flagged],
            observationSource: .syntheticFixture
        )
        // A synthetic discriminator requires the matching literal source pair.
        let syntheticFlagged = observation(
            id: "flagged",
            revision: 4,
            pollutant: .pm10,
            value: nil,
            quality: .flagged,
            source: .syntheticFixture,
            rawValueOverride: .some("46"),
            rawFlagOverride: .some("점검중")
        )
        let validRequest = copyRequest(request, observations: [syntheticFlagged])
        let report = try XCTUnwrap(OutdoorStationScenarioBuilder().build(validRequest).report)
        let encoded = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(OutdoorStationScenarioReport.self, from: encoded)

        XCTAssertEqual(decoded.inputSnapshot, report.inputSnapshot)
        XCTAssertEqual(decoded.inputSnapshot.observations, [syntheticFlagged])
        XCTAssertEqual(decoded.inputSnapshot.observations[0].rawValue, "46")
        XCTAssertEqual(decoded.inputSnapshot.observations[0].rawFlag, "점검중")
        XCTAssertEqual(decoded.inputSnapshot.observations[0].semanticValidationStatus, .pending)
        XCTAssertFalse(decoded.inputSnapshot.observations[0].exposureEligible)
        XCTAssertNil(decoded.inputSnapshot.observations[0].intervalStartedAt)
        XCTAssertNil(decoded.inputSnapshot.observations[0].intervalEndedAt)
        let rebuilt = try XCTUnwrap(
            OutdoorStationScenarioBuilder().build(decoded.inputSnapshot).report
        )
        XCTAssertEqual(rebuilt.inputId, decoded.inputId)
        XCTAssertEqual(rebuilt.inputSnapshot, decoded.inputSnapshot)
    }

    func testInputIdDistinguishesAbsentRawTextFromLiteralNilText() throws {
        let absent = observation(
            id: "flagged",
            pollutant: .pm25,
            value: nil,
            quality: .flagged,
            rawValueOverride: .some(nil),
            rawFlagOverride: .some("점검")
        )
        let literal = observation(
            id: "flagged",
            pollutant: .pm25,
            value: nil,
            quality: .flagged,
            rawValueOverride: .some("nil"),
            rawFlagOverride: .some("점검")
        )
        let builder = OutdoorStationScenarioBuilder()
        let absentReport = try XCTUnwrap(builder.build(makeRequest(observations: [absent])).report)
        let literalReport = try XCTUnwrap(builder.build(makeRequest(observations: [literal])).report)

        XCTAssertNotEqual(absentReport.inputSnapshot, literalReport.inputSnapshot)
        XCTAssertNotEqual(absentReport.inputId, literalReport.inputId)
    }

    func testSyntheticProvenanceUsesBothTypedSourcesAcrossEveryTripOrigin() throws {
        let origins: [OutdoorStationScenarioTripOrigin] = [.device, .simulator, .uiTest]
        let sources: [OutdoorStationScenarioObservationSource] = [
            .publicAirKorea,
            .syntheticFixture,
        ]
        for origin in origins {
            for source in sources {
                let item = observation(
                    id: "\(origin.rawValue)-\(source.rawValue)",
                    pollutant: .pm25,
                    value: 0,
                    source: source
                )
                let base = makeRequest(observations: [item], observationSource: source)
                let request = OutdoorStationScenarioRequest(
                    recordedTrip: base.recordedTrip,
                    tripOrigin: origin,
                    observationSource: source,
                    collectionStatus: base.collectionStatus,
                    selectedSegmentIds: base.selectedSegmentIds,
                    station: base.station,
                    referenceRange: base.referenceRange,
                    observations: base.observations,
                    ageYears: base.ageYears,
                    intensity: base.intensity,
                    assumptions: base.assumptions
                )
                let report = try XCTUnwrap(OutdoorStationScenarioBuilder().build(request).report)
                XCTAssertEqual(report.isSynthetic, origin != .device || source != .publicAirKorea)
                XCTAssertEqual(report.exposureInput.isSynthetic, report.isSynthetic)
                XCTAssertEqual(report.observationSource.sourceId, item.recordReference.sourceId)
                XCTAssertEqual(
                    report.observationSource.adapterVersion,
                    item.recordReference.adapterVersion
                )
                XCTAssertEqual(report.calculation.pollutants.pm25.doseUg, 0)
            }
        }
    }
}

private extension OutdoorStationScenarioBuilderTests {
    func makeRequest(
        selectedSegmentIds: [String] = ["outdoor"],
        observations: [OutdoorStationScenarioObservation],
        observationSource: OutdoorStationScenarioObservationSource = .publicAirKorea,
        ageYears: Double? = 45,
        intensity: EPAIntensityClass? = .moderate,
        assumptions: OutdoorStationScenarioAssumptions = OutdoorStationScenarioAssumptions(
            stationApplicationConfirmed: true,
            asiaSeoulHourlyEndTimeConfirmed: true,
            epaPopulationMeanConfirmed: true
        )
    ) -> OutdoorStationScenarioRequest {
        OutdoorStationScenarioRequest(
            recordedTrip: CompletedTripExposureReportRequest(
                trip: TripInput(
                    id: "trip",
                    startedAt: start,
                    endedAt: end,
                    timeZone: ExposureCalculator.supportedTimeZone
                ),
                tripState: .completed,
                tripRevision: 2,
                segmentRevision: 1,
                segments: [
                    CompletedTripReportSegment(
                        id: "outdoor",
                        startedAt: start,
                        endedAt: end,
                        environment: .outdoor,
                        activity: .walking
                    ),
                ]
            ),
            tripOrigin: .device,
            observationSource: observationSource,
            collectionStatus: .succeeded,
            selectedSegmentIds: selectedSegmentIds,
            station: OutdoorStationScenarioStation(
                id: "station-1",
                name: "종로구",
                regionId: "seoul-jongno"
            ),
            referenceRange: OutdoorStationScenarioReferenceRange(
                startedAt: start,
                endedAt: end.addingTimeInterval(3_600)
            ),
            observations: observations,
            ageYears: ageYears,
            intensity: intensity,
            assumptions: assumptions
        )
    }

    func observation(
        id: String,
        revision: Int = 1,
        pollutant: Pollutant,
        rawTime: String = "2026-09-14 10:00",
        observedAt: Date? = nil,
        value: Double?,
        quality: OutdoorStationObservationQuality = .valueUnverified,
        rawFlagPresent: Bool = true,
        qualityReason: String? = nil,
        source: OutdoorStationScenarioObservationSource = .publicAirKorea,
        rawValuePresent: Bool = true,
        rawValueOverride: String?? = nil,
        rawFlagOverride: String?? = nil
    ) -> OutdoorStationScenarioObservation {
        let derivedRawValue: String? = switch quality {
        case .valueUnverified: value.map { String($0) }
        case .missing: nil
        case .invalidValue: "invalid"
        case .flagged: value.map { String($0) }
        }
        let rawValue = rawValueOverride != nil ? rawValueOverride! : derivedRawValue
        let derivedRawFlag: String? = quality == .flagged ? "점검중" : nil
        let rawFlag = rawFlagOverride != nil ? rawFlagOverride! : derivedRawFlag
        let reason = qualityReason ?? {
            switch quality {
            case .valueUnverified: return rawFlagPresent
                ? "semantic_validation_pending"
                : "flag_field_missing"
            case .missing: return "upstream_missing_value"
            case .invalidValue: return "upstream_invalid_value"
            case .flagged: return "upstream_flag_present"
            }
        }()
        return OutdoorStationScenarioObservation(
            source: source,
            recordReference: ConcentrationRecordReference(
                recordId: id,
                revision: revision,
                sourceId: source == .publicAirKorea ? "airkorea" : "synthetic_airkorea",
                adapterVersion: source == .publicAirKorea
                    ? "airkorea-outdoor-v1"
                    : "synthetic-airkorea-outdoor-v1"
            ),
            stationId: "station-1",
            stationName: "종로구",
            stationNameOrigin: "request_scope",
            regionId: "seoul-jongno",
            pollutant: pollutant,
            unit: "ug/m3",
            rawTime: rawTime,
            observedAt: observedAt ?? Self.utc("2026-09-14T01:00:00Z"),
            timeZoneAssumption: ExposureCalculator.supportedTimeZone,
            receivedAt: Self.utc("2026-09-14T01:02:00Z"),
            lastReceivedAt: Self.utc("2026-09-14T01:03:00Z"),
            rawValuePresent: rawValuePresent,
            rawValue: rawValue,
            rawFlagPresent: rawFlagPresent,
            rawFlag: rawFlag,
            valueUgPerM3: quality == .valueUnverified ? value : nil,
            quality: quality,
            qualityReason: reason,
            semanticValidationStatus: .pending,
            exposureEligible: false,
            intervalStartedAt: nil,
            intervalEndedAt: nil
        )
    }

    static func utc(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    func copyRequest(
        _ request: OutdoorStationScenarioRequest,
        recordedTrip: CompletedTripExposureReportRequest? = nil,
        observationSource: OutdoorStationScenarioObservationSource? = nil,
        collectionStatus: OutdoorStationScenarioCollectionStatus? = nil,
        referenceRange: OutdoorStationScenarioReferenceRange? = nil,
        selectedSegmentIds: [String]? = nil,
        observations: [OutdoorStationScenarioObservation]? = nil
    ) -> OutdoorStationScenarioRequest {
        OutdoorStationScenarioRequest(
            recordedTrip: recordedTrip ?? request.recordedTrip,
            tripOrigin: request.tripOrigin,
            observationSource: observationSource ?? request.observationSource,
            collectionStatus: collectionStatus ?? request.collectionStatus,
            selectedSegmentIds: selectedSegmentIds ?? request.selectedSegmentIds,
            station: request.station,
            referenceRange: referenceRange ?? request.referenceRange,
            observations: observations ?? request.observations,
            ageYears: request.ageYears,
            intensity: request.intensity,
            assumptions: request.assumptions
        )
    }
}
