import Foundation
import XCTest
@testable import ExposureCore

final class ExposureCalculatorTests: XCTestCase {
    private let calculator = ExposureCalculator()

    func testAllContractFixturesMatchIndependentExpectedResults() throws {
        for name in [
            "constant-30m",
            "partial-coverage",
            "no-data",
            "zero-concentration",
            "across-midnight",
        ] {
            let fixture = try loadFixture(named: name)
            let result = try calculator.calculate(fixture.input)

            assert(result.pollutants.pm25, equals: fixture.expected.pm25, file: name)
            assert(result.pollutants.pm10, equals: fixture.expected.pm10, file: name)
            XCTAssertEqual(result.inputId, fixture.input.id, name)
            XCTAssertEqual(result.tripId, fixture.input.trip.id, name)
            XCTAssertEqual(result.schemaVersion, fixture.input.schemaVersion, name)
            XCTAssertEqual(result.modelVersion, fixture.input.modelVersion, name)
            XCTAssertEqual(result.engineVersion, ExposureCalculator.engineVersion, name)
            XCTAssertEqual(result.isSynthetic, fixture.input.isSynthetic, name)

            if let expectedDaily = fixture.expected.daily {
                XCTAssertEqual(result.daily.count, expectedDaily.count, name)
                for (actual, expected) in zip(result.daily, expectedDaily) {
                    XCTAssertEqual(actual.date, expected.date, name)
                    assert(actual.pollutants.pm25, equals: expected.pm25, file: name)
                    assert(actual.pollutants.pm10, equals: expected.pm10, file: name)
                }
            }
        }
    }

    func testIdenticalSliceRetryIsCountedOnce() throws {
        let fixture = try loadFixture(named: "constant-30m")
        let duplicated = replacingSlices(
            in: fixture.input,
            with: fixture.input.slices + fixture.input.slices
        )

        let result = try calculator.calculate(duplicated)

        XCTAssertEqual(try XCTUnwrap(result.pollutants.pm25.doseUg), 24, accuracy: 0.000_001)
        XCTAssertEqual(result.pollutants.pm25.calculatedSeconds, 1_800)
        XCTAssertEqual(result.sliceContributions.count, 1)
    }

    func testSameSliceIdWithDifferentContentsIsRejected() throws {
        let fixture = try loadFixture(named: "constant-30m")
        let original = try XCTUnwrap(fixture.input.slices.first)
        let conflict = ExposureSlice(
            id: original.id,
            startedAt: original.startedAt,
            endedAt: original.endedAt.addingTimeInterval(-60),
            environment: original.environment,
            activity: original.activity,
            concentrations: original.concentrations,
            ventilation: original.ventilation
        )
        let input = replacingSlices(in: fixture.input, with: [original, conflict])

        XCTAssertThrowsError(try calculator.calculate(input)) { error in
            XCTAssertEqual(error as? ExposureValidationError, .conflictingSliceId(original.id))
        }
    }

    func testDifferentSliceIdsWithOverlappingEffectiveTimeAreRejected() throws {
        let fixture = try loadFixture(named: "constant-30m")
        let original = try XCTUnwrap(fixture.input.slices.first)
        let overlap = ExposureSlice(
            id: "overlap",
            startedAt: original.startedAt.addingTimeInterval(60),
            endedAt: original.endedAt,
            environment: original.environment,
            activity: original.activity,
            concentrations: original.concentrations,
            ventilation: original.ventilation
        )
        let input = replacingSlices(in: fixture.input, with: [original, overlap])

        XCTAssertThrowsError(try calculator.calculate(input)) { error in
            XCTAssertEqual(
                error as? ExposureValidationError,
                .overlappingSlices(firstId: original.id, secondId: overlap.id)
            )
        }
    }

    func testAdjacentSlicesDoNotDoubleCountTheirBoundary() throws {
        let fixture = try loadFixture(named: "constant-30m")
        let original = try XCTUnwrap(fixture.input.slices.first)
        let boundary = original.startedAt.addingTimeInterval(600)
        let first = ExposureSlice(
            id: "first",
            startedAt: original.startedAt,
            endedAt: boundary,
            environment: original.environment,
            activity: original.activity,
            concentrations: original.concentrations,
            ventilation: original.ventilation
        )
        let second = ExposureSlice(
            id: "second",
            startedAt: boundary,
            endedAt: original.endedAt,
            environment: original.environment,
            activity: original.activity,
            concentrations: original.concentrations,
            ventilation: original.ventilation
        )

        let result = try calculator.calculate(
            replacingSlices(in: fixture.input, with: [second, first])
        )

        XCTAssertEqual(try XCTUnwrap(result.pollutants.pm25.doseUg), 24, accuracy: 0.000_001)
        XCTAssertEqual(result.pollutants.pm25.calculatedSeconds, 1_800)
    }

    func testTripAndUserRangesClipSlices() throws {
        let fixture = try loadFixture(named: "constant-30m")
        let original = try XCTUnwrap(fixture.input.slices.first)
        let outside = ExposureSlice(
            id: original.id,
            startedAt: original.startedAt.addingTimeInterval(-300),
            endedAt: original.endedAt.addingTimeInterval(300),
            environment: original.environment,
            activity: original.activity,
            concentrations: original.concentrations,
            ventilation: original.ventilation
        )
        let input = replacingSlices(in: fixture.input, with: [outside])
        let selection = CalculationRange(
            startedAt: original.startedAt.addingTimeInterval(600),
            endedAt: original.startedAt.addingTimeInterval(1_200)
        )

        let result = try calculator.calculate(input, within: selection)

        XCTAssertEqual(try XCTUnwrap(result.pollutants.pm25.doseUg), 8, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(result.pollutants.pm10.doseUg), 12, accuracy: 0.000_001)
        XCTAssertEqual(result.pollutants.pm25.scopeSeconds, 600)
        XCTAssertEqual(result.pollutants.pm25.coverage, .full)
    }

    func testUnknownEnvironmentExcludesProvidedNumbersButKeepsScope() throws {
        let fixture = try loadFixture(named: "constant-30m")
        let original = try XCTUnwrap(fixture.input.slices.first)
        let unknown = ExposureSlice(
            id: original.id,
            startedAt: original.startedAt,
            endedAt: original.endedAt,
            environment: .unknown,
            activity: original.activity,
            concentrations: original.concentrations,
            ventilation: original.ventilation
        )

        let result = try calculator.calculate(
            replacingSlices(in: fixture.input, with: [unknown])
        )

        XCTAssertNil(result.pollutants.pm25.doseUg)
        XCTAssertEqual(result.pollutants.pm25.scopeSeconds, 1_800)
        XCTAssertEqual(result.pollutants.pm25.calculatedSeconds, 0)
        XCTAssertEqual(result.pollutants.pm25.coverage, .none)
    }

    func testUnknownActivityCannotCarryVentilation() throws {
        let fixture = try loadFixture(named: "constant-30m")
        let original = try XCTUnwrap(fixture.input.slices.first)
        let unknown = ExposureSlice(
            id: original.id,
            startedAt: original.startedAt,
            endedAt: original.endedAt,
            environment: original.environment,
            activity: .unknown,
            concentrations: original.concentrations,
            ventilation: original.ventilation
        )

        XCTAssertThrowsError(
            try calculator.calculate(replacingSlices(in: fixture.input, with: [unknown]))
        ) { error in
            XCTAssertEqual(
                error as? ExposureValidationError,
                .ventilationForUnknownActivity(sliceId: original.id)
            )
        }
    }

    func testZeroLengthAndNonOverlappingRequestedRangesAreRejected() throws {
        let fixture = try loadFixture(named: "constant-30m")
        let zeroLength = CalculationRange(
            startedAt: fixture.input.trip.startedAt,
            endedAt: fixture.input.trip.startedAt
        )
        XCTAssertThrowsError(try calculator.calculate(fixture.input, within: zeroLength)) { error in
            XCTAssertEqual(error as? ExposureValidationError, .invalidRequestedRange)
        }

        let outside = CalculationRange(
            startedAt: fixture.input.trip.endedAt,
            endedAt: fixture.input.trip.endedAt.addingTimeInterval(60)
        )
        XCTAssertThrowsError(try calculator.calculate(fixture.input, within: outside)) { error in
            XCTAssertEqual(error as? ExposureValidationError, .requestedRangeOutsideTrip)
        }
    }

    func testModeledConcentrationTimeIsTrackedPerPollutant() throws {
        let fixture = try loadFixture(named: "constant-30m")
        let original = try XCTUnwrap(fixture.input.slices.first)
        let modeledPM25 = Concentration(
            valueUgPerM3: 40,
            status: .modeled,
            sourceId: "synthetic:model",
            sourceVersion: "1"
        )
        let modeled = ExposureSlice(
            id: original.id,
            startedAt: original.startedAt,
            endedAt: original.endedAt,
            environment: original.environment,
            activity: original.activity,
            concentrations: Concentrations(pm25: modeledPM25, pm10: original.concentrations.pm10),
            ventilation: original.ventilation
        )

        let result = try calculator.calculate(
            replacingSlices(in: fixture.input, with: [modeled])
        )

        XCTAssertEqual(result.pollutants.pm25.modeledConcentrationSeconds, 1_800)
        XCTAssertEqual(result.pollutants.pm10.modeledConcentrationSeconds, 0)
    }

    func testDecoderAcceptsUTCISO8601FractionalSeconds() throws {
        let json = """
        {
          "schemaVersion":"1.0.0",
          "id":"fractional",
          "isSynthetic":true,
          "modelVersion":"synthetic-only-v1",
          "trip":{
            "id":"trip",
            "startedAt":"2026-09-10T00:00:00.250Z",
            "endedAt":"2026-09-10T00:00:01.750Z",
            "timeZone":"Asia/Seoul"
          },
          "slices":[]
        }
        """

        let input = try ExposureCoding.makeJSONDecoder().decode(
            ExposureInput.self,
            from: Data(json.utf8)
        )
        let result = try calculator.calculate(input)

        XCTAssertEqual(result.pollutants.pm25.scopeSeconds, 1.5, accuracy: 0.000_001)
        XCTAssertNil(result.pollutants.pm25.doseUg)
    }

    func testRepresentableDoseAvoidsIntermediateMultiplicationOverflow() throws {
        let input = arithmeticInput(
            concentrations: [1e308],
            ventilationLitersPerMinute: 2,
            sliceDuration: 1_800
        )

        let result = try calculator.calculate(input)

        let dose = try XCTUnwrap(result.pollutants.pm25.doseUg)
        XCTAssertTrue(dose.isFinite)
        XCTAssertEqual(dose, 6e306, accuracy: 6e291)
    }

    func testUnrepresentableSingleSliceDoseIsExplicitlyRejected() throws {
        let input = arithmeticInput(
            concentrations: [1e308],
            ventilationLitersPerMinute: 1e308,
            sliceDuration: 1_800
        )

        XCTAssertThrowsError(try calculator.calculate(input)) { error in
            XCTAssertEqual(
                error as? ExposureValidationError,
                .doseArithmeticOverflow(sliceId: "arithmetic-0", pollutant: .pm25)
            )
        }
    }

    func testUnrepresentableAccumulatedDoseIsExplicitlyRejected() throws {
        let input = arithmeticInput(
            concentrations: [1e308, 1e308],
            ventilationLitersPerMinute: 60_000,
            sliceDuration: 1
        )

        XCTAssertThrowsError(try calculator.calculate(input)) { error in
            XCTAssertEqual(
                error as? ExposureValidationError,
                .accumulatedDoseArithmeticOverflow(pollutant: .pm25)
            )
        }
    }

    func testNullableInputKeysSurviveFixtureRoundTrips() throws {
        for name in ["partial-coverage", "no-data", "zero-concentration"] {
            let fixture = try loadFixture(named: name)
            let encoded = try ExposureCoding.makeJSONEncoder().encode(fixture.input)
            let decoded = try ExposureCoding.makeJSONDecoder().decode(
                ExposureInput.self,
                from: encoded
            )
            XCTAssertEqual(decoded, fixture.input, name)

            let object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: encoded) as? [String: Any]
            )
            let slices = try XCTUnwrap(object["slices"] as? [[String: Any]])
            for slice in slices {
                XCTAssertTrue(slice.keys.contains("ventilation"), name)
                let concentrations = try XCTUnwrap(slice["concentrations"] as? [String: Any])
                XCTAssertTrue(concentrations.keys.contains("pm25"), name)
                XCTAssertTrue(concentrations.keys.contains("pm10"), name)
            }
        }
    }

    func testNilVentilationEncodesAsRequiredNullKey() throws {
        let fixture = try loadFixture(named: "constant-30m")
        let original = try XCTUnwrap(fixture.input.slices.first)
        let noVentilation = ExposureSlice(
            id: original.id,
            startedAt: original.startedAt,
            endedAt: original.endedAt,
            environment: original.environment,
            activity: original.activity,
            concentrations: original.concentrations,
            ventilation: nil
        )
        let input = replacingSlices(in: fixture.input, with: [noVentilation])

        let encoded = try ExposureCoding.makeJSONEncoder().encode(input)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        let slices = try XCTUnwrap(object["slices"] as? [[String: Any]])
        let slice = try XCTUnwrap(slices.first)

        XCTAssertTrue(slice.keys.contains("ventilation"))
        XCTAssertTrue(slice["ventilation"] is NSNull)
    }

    func testOutputEncodingKeepsMissingDoseNullAndValidZeroNumeric() throws {
        let noData = try calculator.calculate(loadFixture(named: "no-data").input)
        let noDataPollutants = try encodedPollutants(noData)
        let missingPM25 = try XCTUnwrap(noDataPollutants["pm25"] as? [String: Any])
        let missingPM10 = try XCTUnwrap(noDataPollutants["pm10"] as? [String: Any])
        XCTAssertTrue(missingPM25.keys.contains("doseUg"))
        XCTAssertTrue(missingPM25["doseUg"] is NSNull)
        XCTAssertTrue(missingPM10.keys.contains("doseUg"))
        XCTAssertTrue(missingPM10["doseUg"] is NSNull)

        let zero = try calculator.calculate(loadFixture(named: "zero-concentration").input)
        let zeroPollutants = try encodedPollutants(zero)
        let zeroPM25 = try XCTUnwrap(zeroPollutants["pm25"] as? [String: Any])
        let zeroPM10 = try XCTUnwrap(zeroPollutants["pm10"] as? [String: Any])
        XCTAssertEqual((zeroPM25["doseUg"] as? NSNumber)?.doubleValue, 0)
        XCTAssertTrue(zeroPM10["doseUg"] is NSNull)
    }
}

private extension ExposureCalculatorTests {
    struct FixtureEnvelope: Decodable {
        let input: ExposureInput
        let expected: ExpectedResult
    }

    struct ExpectedResult: Decodable {
        let pm25: ExpectedPollutant
        let pm10: ExpectedPollutant
        let daily: [ExpectedDaily]?
    }

    struct ExpectedDaily: Decodable {
        let date: String
        let pm25: ExpectedPollutant
        let pm10: ExpectedPollutant
    }

    struct ExpectedPollutant: Decodable {
        let doseUg: Double?
        let scopeSeconds: TimeInterval
        let calculatedSeconds: TimeInterval
        let modeledConcentrationSeconds: TimeInterval
        let coverage: ExposureCoverage
    }

    func loadFixture(named name: String) throws -> FixtureEnvelope {
        var repositoryRoot = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 {
            repositoryRoot.deleteLastPathComponent()
        }
        let url = repositoryRoot
            .appendingPathComponent("fixtures/synthetic", isDirectory: true)
            .appendingPathComponent("\(name).json")
        let data = try Data(contentsOf: url)
        return try ExposureCoding.makeJSONDecoder().decode(FixtureEnvelope.self, from: data)
    }

    func replacingSlices(in input: ExposureInput, with slices: [ExposureSlice]) -> ExposureInput {
        ExposureInput(
            schemaVersion: input.schemaVersion,
            id: input.id,
            isSynthetic: input.isSynthetic,
            modelVersion: input.modelVersion,
            trip: input.trip,
            slices: slices
        )
    }

    func arithmeticInput(
        concentrations: [Double],
        ventilationLitersPerMinute: Double,
        sliceDuration: TimeInterval
    ) -> ExposureInput {
        let start = Date(timeIntervalSince1970: 0)
        let slices = concentrations.enumerated().map { index, concentration in
            let sliceStart = start.addingTimeInterval(Double(index) * sliceDuration)
            return ExposureSlice(
                id: "arithmetic-\(index)",
                startedAt: sliceStart,
                endedAt: sliceStart.addingTimeInterval(sliceDuration),
                environment: .outdoor,
                activity: .walking,
                concentrations: Concentrations(
                    pm25: Concentration(
                        valueUgPerM3: concentration,
                        status: .modeled,
                        sourceId: "synthetic:arithmetic",
                        sourceVersion: "1"
                    ),
                    pm10: nil
                ),
                ventilation: Ventilation(
                    litersPerMinute: ventilationLitersPerMinute,
                    method: .activityBaseline,
                    modelVersion: "synthetic-only-v1",
                    sourceId: "synthetic:arithmetic"
                )
            )
        }
        return ExposureInput(
            schemaVersion: ExposureCalculator.supportedSchemaVersion,
            id: "arithmetic-input",
            isSynthetic: true,
            modelVersion: "synthetic-only-v1",
            trip: TripInput(
                id: "arithmetic-trip",
                startedAt: start,
                endedAt: start.addingTimeInterval(Double(concentrations.count) * sliceDuration),
                timeZone: ExposureCalculator.supportedTimeZone
            ),
            slices: slices
        )
    }

    func encodedPollutants(_ result: ExposureResult) throws -> [String: Any] {
        let encoded = try ExposureCoding.makeJSONEncoder().encode(result)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        return try XCTUnwrap(object["pollutants"] as? [String: Any])
    }

    func assert(
        _ actual: PollutantExposure,
        equals expected: ExpectedPollutant,
        file fixtureName: String,
        line: UInt = #line
    ) {
        if let expectedDose = expected.doseUg {
            guard let actualDose = actual.doseUg else {
                XCTFail("Expected a dose for \(fixtureName)", line: line)
                return
            }
            XCTAssertEqual(actualDose, expectedDose, accuracy: 0.000_001, fixtureName, line: line)
        } else {
            XCTAssertNil(actual.doseUg, fixtureName, line: line)
        }
        XCTAssertEqual(actual.scopeSeconds, expected.scopeSeconds, accuracy: 0.000_001, fixtureName, line: line)
        XCTAssertEqual(actual.calculatedSeconds, expected.calculatedSeconds, accuracy: 0.000_001, fixtureName, line: line)
        XCTAssertEqual(
            actual.modeledConcentrationSeconds,
            expected.modeledConcentrationSeconds,
            accuracy: 0.000_001,
            fixtureName,
            line: line
        )
        XCTAssertEqual(actual.coverage, expected.coverage, fixtureName, line: line)
    }
}
