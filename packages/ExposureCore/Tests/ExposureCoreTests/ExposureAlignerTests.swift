import Foundation
import XCTest
@testable import ExposureCore

final class ExposureAlignerTests: XCTestCase {
    private let aligner = ExposureAligner()
    private let calculator = ExposureCalculator()
    private let origin = Date(timeIntervalSince1970: 1_800_057_000.125)

    func testSyntheticHandCalculationUsesExplicitEPAInterval() throws {
        let aligned = try aligner.align(
            request(
                segments: [segment()],
                concentrations: [concentration(value: 40)],
                ventilations: [ventilation(intensity: .moderate)]
            )
        )
        let calculated = try calculator.calculate(aligned.exposureInput)

        XCTAssertEqual(aligned.alignmentMethodId, "explicit_interval_alignment")
        XCTAssertEqual(aligned.alignmentVersion, "1.0.0")
        XCTAssertEqual(aligned.concentrationPolicy, "synthetic_explicit_interval_only_v1")
        XCTAssertEqual(aligned.exposureInput.modelVersion, "exposure_alignment_synthetic_v1")
        XCTAssertEqual(aligned.exposureInput.slices.count, 1)
        XCTAssertEqual(try XCTUnwrap(calculated.pollutants.pm25.doseUg), 31.2, accuracy: 0.000_001)
        XCTAssertEqual(calculated.pollutants.pm25.scopeSeconds, 1_800)
        XCTAssertEqual(calculated.pollutants.pm25.calculatedSeconds, 1_800)
        XCTAssertNil(calculated.pollutants.pm10.doseUg)
        XCTAssertEqual(calculated.pollutants.pm10.calculatedSeconds, 0)
        XCTAssertEqual(aligned.sliceBindings[0].pm25.reasons, [])
        XCTAssertEqual(aligned.sliceBindings[0].ventilation.reasons, [])
    }

    func testPMBoundariesAreMergedIndependentlyAndValidZeroIsCalculated() throws {
        let aligned = try aligner.align(
            request(
                segments: [segment()],
                concentrations: [
                    concentration(id: "pm25", value: 40, applied: (0, 1_200)),
                    concentration(
                        id: "pm10",
                        pollutant: .pm10,
                        value: 0,
                        applied: (600, 1_800)
                    ),
                ],
                ventilations: [ventilation(intensity: .light)]
            )
        )
        let calculated = try calculator.calculate(aligned.exposureInput)

        XCTAssertEqual(aligned.exposureInput.slices.map(\.startedAt), [date(0), date(600), date(1_200)])
        XCTAssertEqual(aligned.exposureInput.slices.map(\.endedAt), [date(600), date(1_200), date(1_800)])
        XCTAssertEqual(try XCTUnwrap(calculated.pollutants.pm25.doseUg), 9.6, accuracy: 0.000_001)
        XCTAssertEqual(calculated.pollutants.pm25.calculatedSeconds, 1_200)
        XCTAssertEqual(calculated.pollutants.pm25.coverage, .partial)
        XCTAssertEqual(calculated.pollutants.pm25.modeledConcentrationSeconds, 0)
        XCTAssertEqual(try XCTUnwrap(calculated.pollutants.pm10.doseUg), 0)
        XCTAssertEqual(calculated.pollutants.pm10.calculatedSeconds, 1_200)
        XCTAssertEqual(calculated.pollutants.pm10.coverage, .partial)
        XCTAssertEqual(calculated.pollutants.pm10.modeledConcentrationSeconds, 0)
    }

    func testTripIsFullyCoveredWithClippedSegmentsAndExplicitUnknownGap() throws {
        let first = segment(id: "first", start: -300.25, end: 600.5)
        let second = segment(id: "second", start: 900.75, end: 2_400.5)
        let aligned = try aligner.align(request(segments: [second, first]))
        let slices = aligned.exposureInput.slices

        XCTAssertEqual(slices.count, 3)
        XCTAssertEqual(slices[0].startedAt, date(0))
        XCTAssertEqual(slices[0].endedAt, date(600.5))
        XCTAssertEqual(slices[1].startedAt, date(600.5))
        XCTAssertEqual(slices[1].endedAt, date(900.75))
        XCTAssertEqual(slices[1].environment, .unknown)
        XCTAssertEqual(slices[1].activity, .unknown)
        XCTAssertNil(slices[1].ventilation)
        XCTAssertEqual(slices[2].endedAt, date(1_800))
        XCTAssertEqual(aligned.sliceBindings[1].pm25.reasons, [
            .activityUnknown,
            .concentrationDataMissing,
            .environmentUnknown,
            .segmentUnconfirmed,
            .ventilationIntervalMissing,
        ])
    }

    func testPublicObservationsRemainUnavailableEvenWithValuesAndEligibleFlags() throws {
        let publicPM25 = concentration(
            id: "public-pm25",
            origin: .publicObservation,
            value: 40,
            sourceId: "airkorea-outdoor-v1",
            adapterVersion: "trusted-looking-version"
        )
        let publicPM10 = concentration(
            id: "public-pm10",
            pollutant: .pm10,
            origin: .publicObservation,
            value: 0,
            sourceId: "synthetic-looking-source",
            adapterVersion: "exposure_alignment_synthetic_v1"
        )
        let aligned = try aligner.align(
            request(
                segments: [segment()],
                concentrations: [publicPM25, publicPM10],
                ventilations: [ventilation()]
            )
        )
        let calculated = try calculator.calculate(aligned.exposureInput)

        XCTAssertEqual(aligned.exposureInput.slices.count, 1)
        XCTAssertNil(aligned.exposureInput.slices[0].concentrations.pm25)
        XCTAssertNil(aligned.exposureInput.slices[0].concentrations.pm10)
        XCTAssertNil(calculated.pollutants.pm25.doseUg)
        XCTAssertNil(calculated.pollutants.pm10.doseUg)
        XCTAssertEqual(calculated.pollutants.pm25.calculatedSeconds, 0)
        XCTAssertEqual(calculated.pollutants.pm10.calculatedSeconds, 0)
        XCTAssertTrue(
            aligned.concentrationBindings.allSatisfy {
                $0.reasons.contains(.publicObservationValidationPending)
                    && $0.selectedSliceIds.isEmpty
            }
        )
    }

    func testUnavailablePublicCandidateDoesNotConflictWithEligibleSyntheticCandidate() throws {
        let publicCandidate = concentration(
            id: "public",
            origin: .publicObservation,
            value: 999
        )
        let syntheticCandidate = concentration(id: "synthetic", value: 12)
        let aligned = try aligner.align(
            request(
                segments: [segment()],
                concentrations: [publicCandidate, syntheticCandidate],
                ventilations: [ventilation()]
            )
        )

        let slice = try XCTUnwrap(aligned.exposureInput.slices.first)
        XCTAssertEqual(slice.concentrations.pm25?.valueUgPerM3, 12)
        XCTAssertEqual(aligned.sliceBindings[0].pm25.bindingId, "synthetic")
        XCTAssertEqual(
            aligned.concentrationBindings.first { $0.bindingId == "public" }?.reasons,
            [.publicObservationValidationPending]
        )
    }

    func testSyntheticConcentrationCannotBeRelabeledByNonSyntheticInput() {
        let input = request(
            isSynthetic: false,
            segments: [segment()],
            concentrations: [concentration(value: 1)]
        )

        XCTAssertThrowsError(try aligner.align(input)) { error in
            XCTAssertEqual(
                error as? ExposureAlignmentError,
                .syntheticConcentrationRequiresSyntheticInput("concentration")
            )
        }
    }

    func testSpatialAndQualityFailuresStayAuditableWithoutCreatingBoundaries() throws {
        let missingStation = concentration(
            id: "missing-station",
            pollutant: .pm25,
            value: 1,
            sourceStationId: nil,
            quality: .missing,
            qualityReason: "instrument_missing"
        )
        let mismatch = concentration(
            id: "mismatch",
            pollutant: .pm10,
            value: 2,
            sourceEnvironment: .subwayCar,
            sourceStationId: "other",
            quality: .flagged,
            qualityReason: "inspection_flag"
        )
        let aligned = try aligner.align(
            request(segments: [segment()], concentrations: [missingStation, mismatch])
        )

        XCTAssertEqual(aligned.exposureInput.slices.count, 1)
        XCTAssertEqual(
            aligned.concentrationBindings.first { $0.bindingId == "missing-station" }?.reasons,
            [.sourceQualityMissing, .stationMissing]
        )
        XCTAssertEqual(
            aligned.concentrationBindings.first { $0.bindingId == "mismatch" }?.reasons,
            [.sourceEnvironmentMismatch, .sourceQualityFlagged, .stationMismatch]
        )
        XCTAssertEqual(
            aligned.concentrationBindings.first { $0.bindingId == "mismatch" }?.sourceQualityReason,
            "inspection_flag"
        )
    }

    func testUnknownActivityKeepsConcentrationReferenceButNeverAppliesVentilation() throws {
        let aligned = try aligner.align(
            request(
                segments: [segment(activity: .unknown)],
                concentrations: [concentration(value: 20)],
                ventilations: [ventilation()]
            )
        )
        let slice = try XCTUnwrap(aligned.exposureInput.slices.first)

        XCTAssertNotNil(slice.concentrations.pm25)
        XCTAssertNil(slice.ventilation)
        XCTAssertEqual(aligned.sliceBindings[0].pm25.recordReference?.recordId, "record-concentration")
        XCTAssertEqual(aligned.sliceBindings[0].pm25.reasons, [.activityUnknown])
        XCTAssertEqual(aligned.sliceBindings[0].ventilation.reasons, [.activityUnknown])
        XCTAssertNoThrow(try calculator.calculate(aligned.exposureInput))
        XCTAssertNil(try calculator.calculate(aligned.exposureInput).pollutants.pm25.doseUg)
    }

    func testUnavailableVentilationDoesNotCreateBoundaryAndPreservesCandidateAudit() throws {
        let unavailable = ventilation(start: 600, end: 1_200, age: nil)
        let aligned = try aligner.align(
            request(
                segments: [segment()],
                concentrations: [concentration(value: 20)],
                ventilations: [unavailable]
            )
        )

        XCTAssertEqual(aligned.exposureInput.slices.count, 1)
        XCTAssertNil(aligned.exposureInput.slices[0].ventilation)
        XCTAssertEqual(aligned.ventilationBindings.count, 1)
        XCTAssertEqual(aligned.ventilationBindings[0].reasons, [.ventilationScenarioInputMissing])
        XCTAssertEqual(aligned.ventilationBindings[0].bindingResult.unavailableReason, .ageMissing)
        XCTAssertEqual(aligned.ventilationBindings[0].selectedSliceIds, [])
        XCTAssertNil(aligned.sliceBindings[0].ventilation.bindingId)
        XCTAssertEqual(
            aligned.sliceBindings[0].ventilation.reasons,
            [.ventilationScenarioInputMissing]
        )
    }

    func testInputOrderAndIdenticalRetriesDoNotChangeOutput() throws {
        let firstSegment = segment(id: "a", start: 0, end: 900)
        let secondSegment = segment(id: "b", start: 900, end: 1_800)
        let firstConcentration = concentration(
            id: "a-pm25",
            segmentId: "a",
            value: 10,
            applied: (0, 900)
        )
        let secondConcentration = concentration(
            id: "b-pm25",
            segmentId: "b",
            value: 20,
            applied: (900, 1_800)
        )
        let firstVentilation = ventilation(id: "a-v", segmentId: "a", start: 0, end: 900)
        let secondVentilation = ventilation(id: "b-v", segmentId: "b", start: 900, end: 1_800)
        let forward = request(
            segments: [firstSegment, secondSegment],
            concentrations: [firstConcentration, secondConcentration],
            ventilations: [firstVentilation, secondVentilation]
        )
        let reversedWithRetries = request(
            segments: [secondSegment, firstSegment, secondSegment],
            concentrations: [secondConcentration, firstConcentration, secondConcentration],
            ventilations: [secondVentilation, firstVentilation, secondVentilation]
        )

        XCTAssertEqual(try aligner.align(forward), try aligner.align(reversedWithRetries))
    }

    func testSameIdDifferentPayloadIsRejected() {
        let original = concentration(id: "same", value: 1)
        let conflict = concentration(id: "same", value: 2)

        XCTAssertThrowsError(
            try aligner.align(
                request(segments: [segment()], concentrations: [original, conflict])
            )
        ) { error in
            XCTAssertEqual(
                error as? ExposureAlignmentError,
                .conflictingConcentrationBindingId("same")
            )
        }
    }

    func testOverlapsRejectWithoutChoosingWinnerButDifferentPollutantsMayOverlap() throws {
        let first = concentration(id: "first", value: 1, applied: (0, 1_200))
        let second = concentration(id: "second", value: 1, applied: (600, 1_800))
        XCTAssertThrowsError(
            try aligner.align(
                request(segments: [segment()], concentrations: [second, first])
            )
        ) { error in
            XCTAssertEqual(
                error as? ExposureAlignmentError,
                .overlappingConcentrationBindings(firstId: "first", secondId: "second")
            )
        }

        let pm10 = concentration(
            id: "pm10",
            pollutant: .pm10,
            value: 2,
            applied: (600, 1_800)
        )
        XCTAssertNoThrow(
            try aligner.align(
                request(segments: [segment()], concentrations: [first, pm10])
            )
        )

        let v1 = ventilation(id: "v1", start: 0, end: 1_200, age: nil)
        let v2 = ventilation(id: "v2", start: 600, end: 1_800, age: nil)
        XCTAssertThrowsError(
            try aligner.align(
                request(segments: [segment()], ventilations: [v2, v1])
            )
        ) { error in
            XCTAssertEqual(
                error as? ExposureAlignmentError,
                .overlappingVentilationBindings(firstId: "v1", secondId: "v2")
            )
        }
    }

    func testSegmentOverlapAndUnknownReferencesAreRejected() {
        let overlapping = segment(id: "overlap", start: 600, end: 1_800)
        XCTAssertThrowsError(
            try aligner.align(request(segments: [segment(), overlapping]))
        ) { error in
            XCTAssertEqual(
                error as? ExposureAlignmentError,
                .overlappingSegments(firstId: "segment", secondId: "overlap")
            )
        }

        XCTAssertThrowsError(
            try aligner.align(
                request(
                    segments: [segment()],
                    concentrations: [concentration(segmentId: "missing", value: 1)]
                )
            )
        ) { error in
            XCTAssertEqual(
                error as? ExposureAlignmentError,
                .unknownSegmentReference(bindingId: "concentration", segmentId: "missing")
            )
        }
    }

    func testInvalidIntervalsValuesRevisionsAndQualityReasonsAreRejected() {
        let invalidInterval = concentration(value: 1, applied: (100, 100))
        assertAlignmentError(
            request(segments: [segment()], concentrations: [invalidInterval]),
            equals: .invalidConcentrationInterval("concentration")
        )
        let halfInterval = ExposureConcentrationBinding(
            id: "half",
            segmentId: "segment",
            pollutant: .pm25,
            recordReference: reference(),
            sourceEnvironment: .outdoor,
            sourceStationId: "station",
            origin: .synthetic,
            valueUgPerM3: 1,
            appliedStartedAt: date(0),
            appliedEndedAt: nil,
            semanticValidationStatus: .validated,
            exposureEligible: true,
            sourceQualityStatus: .valid,
            sourceQualityReason: nil
        )
        assertAlignmentError(
            request(segments: [segment()], concentrations: [halfInterval]),
            equals: .invalidConcentrationInterval("half")
        )
        assertAlignmentError(
            request(segments: [segment()], concentrations: [concentration(value: -.infinity)]),
            equals: .invalidConcentrationValue("concentration")
        )
        assertAlignmentError(
            request(
                segments: [segment()],
                concentrations: [concentration(value: 1, revision: 0)]
            ),
            equals: .invalidConcentrationRevision("concentration")
        )
        assertAlignmentError(
            request(
                segments: [segment()],
                concentrations: [concentration(value: 1, qualityReason: "bad reason")]
            ),
            equals: .invalidSourceQualityReason("concentration")
        )
    }

    func testOutOfRangeCandidateIsNotMovedIntoTrip() throws {
        let outside = concentration(value: 100, applied: (-1_800, -900))
        let aligned = try aligner.align(
            request(
                segments: [segment()],
                concentrations: [outside],
                ventilations: [ventilation()]
            )
        )

        XCTAssertEqual(aligned.exposureInput.slices.count, 1)
        XCTAssertNil(aligned.exposureInput.slices[0].concentrations.pm25)
        XCTAssertEqual(aligned.concentrationBindings[0].reasons, [.outsideApplicableScope])
    }

    func testCompletelyOutOfRangeSegmentAndBindingsDoNotTrapOrShiftTime() throws {
        let outsideSegment = segment(id: "outside", start: 3_600, end: 4_200)
        let outsideConcentration = concentration(
            id: "outside-concentration",
            segmentId: "outside",
            value: 100,
            applied: (3_600, 4_200)
        )
        let outsideVentilation = ventilation(
            id: "outside-ventilation",
            segmentId: "outside",
            start: 3_600,
            end: 4_200
        )
        let aligned = try aligner.align(
            request(
                segments: [outsideSegment],
                concentrations: [outsideConcentration],
                ventilations: [outsideVentilation]
            )
        )

        XCTAssertEqual(aligned.exposureInput.slices.count, 1)
        XCTAssertEqual(aligned.exposureInput.slices[0].startedAt, date(0))
        XCTAssertEqual(aligned.exposureInput.slices[0].endedAt, date(1_800))
        XCTAssertEqual(aligned.exposureInput.slices[0].environment, .unknown)
        XCTAssertEqual(aligned.concentrationBindings[0].reasons, [.outsideApplicableScope])
        XCTAssertEqual(aligned.ventilationBindings[0].reasons, [.outsideApplicableScope])
    }

    func testPendingMissingCandidateReasonsAreDeduplicatedInLexicalOrder() throws {
        let candidate = concentration(
            origin: .publicObservation,
            value: nil,
            applied: nil,
            semantic: .pending,
            eligible: false,
            quality: .invalid,
            qualityReason: "upstream_invalid_value"
        )
        let aligned = try aligner.align(
            request(segments: [segment()], concentrations: [candidate])
        )

        XCTAssertEqual(aligned.concentrationBindings[0].reasons, [
            .concentrationIntervalMissing,
            .concentrationValueMissing,
            .exposureEligibilityPending,
            .publicObservationValidationPending,
            .semanticValidationPending,
            .sourceQualityInvalid,
        ])
    }

    func testUnknownEnvironmentBlocksOtherwiseEligibleConcentration() throws {
        let aligned = try aligner.align(
            request(
                segments: [segment(environment: .unknown)],
                concentrations: [
                    concentration(value: 10, sourceEnvironment: .unknown),
                ],
                ventilations: [ventilation()]
            )
        )

        XCTAssertNil(aligned.exposureInput.slices[0].concentrations.pm25)
        XCTAssertEqual(aligned.concentrationBindings[0].reasons, [.environmentUnknown])
    }

    func testInputCapsRejectBeforeSilentTruncation() {
        assertAlignmentError(
            request(segments: Array(repeating: segment(), count: 129)),
            equals: .tooManySegments
        )
        assertAlignmentError(
            request(
                concentrations: Array(
                    repeating: concentration(value: 1),
                    count: 513
                )
            ),
            equals: .tooManyConcentrationBindings
        )
        assertAlignmentError(
            request(
                ventilations: Array(
                    repeating: ventilation(),
                    count: 129
                )
            ),
            equals: .tooManyVentilationBindings
        )
    }

    func testAlignmentResultRoundTripsWithoutChangingNullsOrAudit() throws {
        let aligned = try aligner.align(
            request(
                segments: [segment()],
                concentrations: [
                    concentration(
                        origin: .publicObservation,
                        value: nil,
                        applied: nil,
                        semantic: .pending,
                        eligible: false,
                        quality: .missing,
                        qualityReason: "field_missing"
                    ),
                ],
                ventilations: [ventilation(age: nil, intensity: nil, basis: nil)]
            )
        )
        let data = try ExposureCoding.makeJSONEncoder().encode(aligned)
        let decoded = try ExposureCoding.makeJSONDecoder().decode(
            ExposureAlignmentResult.self,
            from: data
        )

        XCTAssertEqual(decoded, aligned)
        XCTAssertNil(decoded.exposureInput.slices[0].concentrations.pm25)
        XCTAssertNil(decoded.exposureInput.slices[0].ventilation)
    }

    private func request(
        isSynthetic: Bool = true,
        segments: [ExposureAlignmentSegment] = [],
        concentrations: [ExposureConcentrationBinding] = [],
        ventilations: [ExposureVentilationBinding] = []
    ) -> ExposureAlignmentRequest {
        ExposureAlignmentRequest(
            inputId: "alignment-input",
            trip: TripInput(
                id: "trip",
                startedAt: date(0),
                endedAt: date(1_800),
                timeZone: "Asia/Seoul"
            ),
            isSynthetic: isSynthetic,
            segments: segments,
            concentrationBindings: concentrations,
            ventilationBindings: ventilations
        )
    }

    private func segment(
        id: String = "segment",
        start: TimeInterval = 0,
        end: TimeInterval = 1_800,
        environment: TravelEnvironment = .outdoor,
        activity: Activity = .walking,
        stationId: String? = "station"
    ) -> ExposureAlignmentSegment {
        ExposureAlignmentSegment(
            id: id,
            startedAt: date(start),
            endedAt: date(end),
            environment: environment,
            activity: activity,
            stationId: stationId
        )
    }

    private func concentration(
        id: String = "concentration",
        segmentId: String = "segment",
        pollutant: Pollutant = .pm25,
        origin: ConcentrationBindingOrigin = .synthetic,
        value: Double?,
        applied: (TimeInterval, TimeInterval)? = (0, 1_800),
        sourceEnvironment: TravelEnvironment = .outdoor,
        sourceStationId: String? = "station",
        sourceId: String = "synthetic:concentration",
        adapterVersion: String = "synthetic-v1",
        revision: Int = 1,
        semantic: ConcentrationSemanticValidationStatus = .validated,
        eligible: Bool = true,
        quality: ConcentrationSourceQualityStatus = .valid,
        qualityReason: String? = nil
    ) -> ExposureConcentrationBinding {
        ExposureConcentrationBinding(
            id: id,
            segmentId: segmentId,
            pollutant: pollutant,
            recordReference: reference(
                id: "record-\(id)",
                revision: revision,
                sourceId: sourceId,
                adapterVersion: adapterVersion
            ),
            sourceEnvironment: sourceEnvironment,
            sourceStationId: sourceStationId,
            origin: origin,
            valueUgPerM3: value,
            appliedStartedAt: applied.map { date($0.0) },
            appliedEndedAt: applied.map { date($0.1) },
            semanticValidationStatus: semantic,
            exposureEligible: eligible,
            sourceQualityStatus: quality,
            sourceQualityReason: qualityReason
        )
    }

    private func reference(
        id: String = "record-concentration",
        revision: Int = 1,
        sourceId: String = "synthetic:concentration",
        adapterVersion: String = "synthetic-v1"
    ) -> ConcentrationRecordReference {
        ConcentrationRecordReference(
            recordId: id,
            revision: revision,
            sourceId: sourceId,
            adapterVersion: adapterVersion
        )
    }

    private func ventilation(
        id: String = "ventilation",
        segmentId: String = "segment",
        start: TimeInterval = 0,
        end: TimeInterval = 1_800,
        age: Double? = 25,
        intensity: EPAIntensityClass? = .moderate,
        basis: EPAIntensityBasis? = .explicitSelection
    ) -> ExposureVentilationBinding {
        ExposureVentilationBinding(
            id: id,
            segmentId: segmentId,
            startedAt: date(start),
            endedAt: date(end),
            ageYears: age,
            intensityClass: intensity,
            intensityBasis: basis
        )
    }

    private func date(_ offset: TimeInterval) -> Date {
        origin.addingTimeInterval(offset)
    }

    private func assertAlignmentError(
        _ request: ExposureAlignmentRequest,
        equals expected: ExposureAlignmentError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try aligner.align(request), file: file, line: line) { error in
            XCTAssertEqual(error as? ExposureAlignmentError, expected, file: file, line: line)
        }
    }
}
