import XCTest
@testable import ExposureCore

final class EPAVentilationBaselineTests: XCTestCase {
    private let model = EPAVentilationBaseline()

    func testAllTwentyEightTableMeansAndAgeBands() throws {
        let cases: [(Double, String, [Double])] = [
            (21, "21_to_under_31", [4.2, 12, 26, 50]),
            (31, "31_to_under_41", [4.3, 12, 27, 49]),
            (41, "41_to_under_51", [4.8, 13, 28, 52]),
            (51, "51_to_under_61", [5.0, 13, 29, 53]),
            (61, "61_to_under_71", [4.9, 12, 26, 47]),
            (71, "71_to_under_81", [5.0, 12, 25, 47]),
            (81, "81_and_over", [4.9, 12, 25, 48]),
        ]

        for (age, expectedBand, expectedValues) in cases {
            for (intensity, expectedValue) in zip(EPAIntensityClass.allCases, expectedValues) {
                let result = try model.estimate(
                    ageYears: age,
                    intensity: intensity,
                    basis: .explicitSelection
                )

                XCTAssertEqual(result.status, .activityBaseline)
                XCTAssertNil(result.unavailableReason)
                XCTAssertEqual(
                    try XCTUnwrap(result.ventilation).litersPerMinute,
                    expectedValue,
                    accuracy: 0.000_001
                )
                XCTAssertEqual(result.ventilation?.method, .activityBaseline)
                XCTAssertEqual(result.ventilation?.modelVersion, EPAVentilationBaseline.modelVersion)
                XCTAssertEqual(result.ventilation?.sourceId, EPAVentilationBaseline.sourceId)
                XCTAssertEqual(result.provenance.ageBand?.id, expectedBand)
                XCTAssertEqual(result.provenance.intensityClass, intensity)
                XCTAssertEqual(result.provenance.intensityBasis, .explicitSelection)
            }
        }
    }

    func testUpperAgeBoundsAreExclusiveAndFinalBandHasNoUpperBound() throws {
        let justBelow31 = try model.estimate(
            ageYears: 30.999_999,
            intensity: .sedentaryPassive,
            basis: .scenarioAssumption
        )
        let at31 = try model.estimate(
            ageYears: 31,
            intensity: .sedentaryPassive,
            basis: .scenarioAssumption
        )
        let veryOld = try model.estimate(
            ageYears: Double.greatestFiniteMagnitude,
            intensity: .high,
            basis: .scenarioAssumption
        )

        XCTAssertEqual(justBelow31.provenance.ageBand?.id, "21_to_under_31")
        XCTAssertEqual(at31.provenance.ageBand?.id, "31_to_under_41")
        XCTAssertEqual(veryOld.provenance.ageBand?.id, "81_and_over")
        XCTAssertNil(veryOld.provenance.ageBand?.upperBoundYears)
    }

    func testUnavailableReasonUsesStablePrimaryOrder() throws {
        let ageMissing = try model.estimate(ageYears: nil, intensity: nil, basis: nil)
        let ageOutOfScope = try model.estimate(ageYears: 20.999, intensity: nil, basis: nil)
        let intensityMissing = try model.estimate(
            ageYears: 21,
            intensity: nil,
            basis: nil
        )
        let basisMissing = try model.estimate(
            ageYears: 21,
            intensity: .light,
            basis: nil
        )

        assertUnavailable(ageMissing, reason: .ageMissing)
        assertUnavailable(ageOutOfScope, reason: .ageOutOfScope)
        assertUnavailable(intensityMissing, reason: .intensityMissing)
        assertUnavailable(basisMissing, reason: .basisMissing)
        XCTAssertEqual(intensityMissing.provenance.ageBand?.id, "21_to_under_31")
        XCTAssertEqual(basisMissing.provenance.intensityClass, .light)
    }

    func testFiniteZeroThroughUnderTwentyOneIsUnavailable() throws {
        for age in [0.0, 19, 20.999_999] {
            let result = try model.estimate(
                ageYears: age,
                intensity: .moderate,
                basis: .explicitSelection
            )
            assertUnavailable(result, reason: .ageOutOfScope)
        }
    }

    func testNegativeAndNonFiniteAgesAreValidationErrors() {
        for age in [-1.0, -.infinity, .infinity, .nan] {
            XCTAssertThrowsError(
                try model.estimate(ageYears: age, intensity: nil, basis: nil)
            ) { error in
                XCTAssertEqual(error as? VentilationScenarioValidationError, .invalidAge)
            }
        }
    }

    func testProvenanceUsesReviewedMeanAndUnitConversion() throws {
        let result = try model.estimate(
            ageYears: 45,
            intensity: .moderate,
            basis: .scenarioAssumption
        )
        let provenance = result.provenance

        XCTAssertEqual(provenance.modelId, "epa_efh2011_shortterm_mean_v1")
        XCTAssertEqual(provenance.modelVersion, "epa_efh2011_shortterm_mean_v1")
        XCTAssertEqual(provenance.sourceVersion, "2011")
        XCTAssertEqual(provenance.table, "Table 6-2")
        XCTAssertEqual(provenance.population, "U.S. population, male/female combined")
        XCTAssertEqual(provenance.statistic, "mean")
        XCTAssertEqual(provenance.originalUnit, "m3/min")
        XCTAssertEqual(provenance.outputUnit, "L/min")
        XCTAssertEqual(provenance.unitConversionMultiplier, 1_000)
        XCTAssertEqual(
            provenance.sourceURL,
            "https://www.epa.gov/system/files/documents/2025-01/efh-chapter06_508.pdf"
        )
    }

    func testUnavailableResultKeepsModelProvenanceWithoutInventingValue() throws {
        let result = try model.estimate(
            ageYears: nil,
            intensity: .high,
            basis: .scenarioAssumption
        )

        assertUnavailable(result, reason: .ageMissing)
        XCTAssertEqual(result.provenance.modelId, EPAVentilationBaseline.modelId)
        XCTAssertEqual(result.provenance.intensityClass, .high)
        XCTAssertEqual(result.provenance.intensityBasis, .scenarioAssumption)
        XCTAssertNil(result.provenance.ageBand)
    }

    func testAvailableAndUnavailableResultsRoundTripWithoutChangingNilMeaning() throws {
        for result in [
            try model.estimate(
                ageYears: 21,
                intensity: .sedentaryPassive,
                basis: .explicitSelection
            ),
            try model.estimate(ageYears: nil, intensity: nil, basis: nil),
        ] {
            let data = try ExposureCoding.makeJSONEncoder().encode(result)
            let decoded = try ExposureCoding.makeJSONDecoder().decode(
                VentilationBindingResult.self,
                from: data
            )
            XCTAssertEqual(decoded, result)
            XCTAssertEqual(decoded.ventilation == nil, result.ventilation == nil)
        }
    }

    private func assertUnavailable(
        _ result: VentilationBindingResult,
        reason: VentilationUnavailableReason,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(result.status, .unavailable, file: file, line: line)
        XCTAssertNil(result.ventilation, file: file, line: line)
        XCTAssertEqual(result.unavailableReason, reason, file: file, line: line)
    }
}
