import XCTest
@testable import ExposureCore

final class DailyTripExposureReportBuilderTests: XCTestCase {
    func testOverlappingTripsUseUnionDenominatorAndRecalculateOnlySingletonWindows() throws {
        let aStart = utc("2026-09-14T00:00:00Z")
        let aEnd = utc("2026-09-14T01:00:00Z")
        let bStart = utc("2026-09-14T00:30:00Z")
        let bEnd = utc("2026-09-14T01:30:00Z")
        let a = trip(id: "a", start: aStart, end: aEnd, concentration: 10)
        let b = trip(id: "b", start: bStart, end: bEnd, concentration: 20)

        let report = try DailyTripExposureReportBuilder().build(
            DailyTripExposureReportRequest(
                date: "2026-09-14",
                captureOrigin: .device,
                trips: [b, a]
            )
        )

        XCTAssertEqual(report.recordedSeconds, 5_400)
        XCTAssertEqual(report.overlappingSeconds, 1_800)
        XCTAssertEqual(report.intervals.map(\.status), [.calculated, .overlappingTrips, .calculated])
        XCTAssertEqual(report.intervals[1].activeTripIds, ["a", "b"])
        XCTAssertEqual(try XCTUnwrap(report.pollutants.pm25.doseUg), 54, accuracy: 1e-12)
        XCTAssertEqual(report.pollutants.pm25.calculatedSeconds, 3_600)
        XCTAssertEqual(report.pollutants.pm25.coverage, .partial)
        XCTAssertNil(report.pollutants.pm10.doseUg)
        XCTAssertEqual(report.pollutants.pm10.coverage, .none)
        XCTAssertEqual(report.trips.map(\.id), ["a", "b"])
        for item in report.trips {
            XCTAssertEqual(item.recordedSeconds, 3_600)
            XCTAssertEqual(item.nonOverlappingSeconds, 1_800)
            XCTAssertEqual(item.overlappingSeconds, 1_800)
            XCTAssertEqual(item.pollutants.pm25.scopeSeconds, 3_600)
            XCTAssertEqual(item.pollutants.pm25.coverage, .partial)
        }
        XCTAssertEqual(report.policyVersion, "daily_trip_report_v1")
        XCTAssertEqual(report.exposureSchemaVersion, ExposureCalculator.supportedSchemaVersion)
        XCTAssertEqual(report.exposureEngineVersion, ExposureCalculator.engineVersion)
    }

    func testUnselectedTripStaysInDenominatorAndValidZeroRemainsCalculated() throws {
        let start = utc("2026-09-14T02:00:00Z")
        let middle = start.addingTimeInterval(3_600)
        let end = middle.addingTimeInterval(3_600)
        let zero = trip(id: "zero", start: start, end: middle, concentration: 0)
        let unselected = DailyTripReportTrip(
            id: "none",
            startedAt: middle,
            endedAt: end,
            timeZone: ExposureCalculator.supportedTimeZone,
            captureOrigin: .device,
            tripRevision: 2,
            segmentRevision: 1,
            selection: DailyTripReportSelection(status: .notSelected)
        )
        let report = try DailyTripExposureReportBuilder().build(
            DailyTripExposureReportRequest(
                date: "2026-09-14",
                captureOrigin: .device,
                trips: [unselected, zero]
            )
        )

        XCTAssertEqual(report.recordedSeconds, 7_200)
        XCTAssertEqual(report.pollutants.pm25.doseUg, 0)
        XCTAssertEqual(report.pollutants.pm25.calculatedSeconds, 3_600)
        XCTAssertEqual(report.pollutants.pm25.coverage, .partial)
        XCTAssertEqual(report.trips.first(where: { $0.id == "none" })?.status, .notSelected)
    }

    func testStrictDateOriginSnapshotRevisionAndSyntheticDeviceRules() throws {
        let builder = DailyTripExposureReportBuilder()
        XCTAssertThrowsError(try builder.dayRange(for: "2026-02-30"))
        XCTAssertThrowsError(try builder.dayRange(for: "2026-9-14"))
        let historicalDay = try builder.dayRange(for: "1948-06-01")
        XCTAssertEqual(
            historicalDay.upperBound.timeIntervalSince(historicalDay.lowerBound),
            82_800
        )
        XCTAssertEqual(
            historicalDay.upperBound,
            try builder.dayRange(for: "1948-06-02").lowerBound
        )
        let start = utc("2026-09-14T04:00:00Z")
        let end = start.addingTimeInterval(600)

        let stale = copy(trip(id: "stale", start: start, end: end, concentration: 1), tripRevision: 3)
        let staleSegment = copy(
            trip(
                id: "stale-segment",
                start: end,
                end: end.addingTimeInterval(600),
                concentration: 1
            ),
            tripRevision: 3,
            segmentRevision: 2
        )
        let synthetic = trip(
            id: "synthetic",
            start: end.addingTimeInterval(600),
            end: end.addingTimeInterval(1_200),
            concentration: 1,
            origin: .device,
            synthetic: true
        )
        let result = try builder.build(
            DailyTripExposureReportRequest(
                date: "2026-09-14",
                captureOrigin: .device,
                trips: [stale, staleSegment, synthetic]
            )
        )
        XCTAssertEqual(result.trips.first(where: { $0.id == "stale" })?.status, .tripRevisionChanged)
        XCTAssertEqual(
            result.trips.first(where: { $0.id == "stale-segment" })?.status,
            .segmentRevisionChanged
        )
        XCTAssertEqual(
            result.trips.first(where: { $0.id == "synthetic" })?.status,
            .syntheticArchiveExcluded
        )
        XCTAssertNil(result.pollutants.pm25.doseUg)
        let wrongTimeZone = DailyTripReportTrip(
            id: "wrong-time-zone",
            startedAt: start,
            endedAt: end,
            timeZone: "UTC",
            captureOrigin: .device,
            tripRevision: 2,
            segmentRevision: 1,
            selection: .init(status: .notSelected)
        )
        XCTAssertThrowsError(
            try builder.build(
                .init(date: "2026-09-14", captureOrigin: .device, trips: [wrongTimeZone])
            )
        ) { error in
            XCTAssertEqual(
                error as? DailyTripExposureReportError,
                .invalidTrip("wrong-time-zone")
            )
        }
    }

    func testOrderDoesNotChangeResultAndDuplicateTripIsRejected() throws {
        let start = utc("2026-09-14T06:00:00Z")
        let a = trip(id: "한:trip", start: start, end: start.addingTimeInterval(300), concentration: 1)
        let b = trip(
            id: "b",
            start: start.addingTimeInterval(300),
            end: start.addingTimeInterval(600),
            concentration: 2
        )
        let builder = DailyTripExposureReportBuilder()
        let lhs = try builder.build(.init(date: "2026-09-14", captureOrigin: .device, trips: [a, b]))
        let rhs = try builder.build(.init(date: "2026-09-14", captureOrigin: .device, trips: [b, a]))
        XCTAssertEqual(lhs, rhs)
        XCTAssertThrowsError(
            try builder.build(.init(date: "2026-09-14", captureOrigin: .device, trips: [a, a]))
        ) { error in
            XCTAssertEqual(error as? DailyTripExposureReportError, .duplicateTripIdentifier("한:trip"))
        }

        let nfd = trip(
            id: "cafe\u{301}",
            start: start.addingTimeInterval(900),
            end: start.addingTimeInterval(1_200),
            concentration: 1
        )
        XCTAssertEqual(
            try builder.build(.init(date: "2026-09-14", captureOrigin: .device, trips: [nfd]))
                .trips[0].id.utf8.count,
            nfd.id.utf8.count
        )
        let nfc = trip(
            id: "caf\u{E9}",
            start: nfd.startedAt,
            end: nfd.endedAt,
            concentration: 1
        )
        XCTAssertThrowsError(
            try builder.build(.init(date: "2026-09-14", captureOrigin: .device, trips: [nfd, nfc]))
        ) { error in
            XCTAssertEqual(
                error as? DailyTripExposureReportError,
                .duplicateTripIdentifier(nfc.id)
            )
        }
    }

    func testGeneratedSliceCapAccepts8192AndRejects8193WithoutTruncation() throws {
        let start = utc("2026-09-14T08:00:00Z")
        let first = trip(
            id: "many-a",
            start: start,
            end: start.addingTimeInterval(3_600),
            concentration: 1,
            sliceCount: 4_096
        )
        let second = trip(
            id: "many-b",
            start: start.addingTimeInterval(3_600),
            end: start.addingTimeInterval(7_200),
            concentration: 1,
            sliceCount: 4_096
        )
        let builder = DailyTripExposureReportBuilder()
        let boundary = try builder.build(
            .init(date: "2026-09-14", captureOrigin: .device, trips: [first, second])
        )
        XCTAssertEqual(boundary.intervals.count, 2)

        let extra = trip(
            id: "many-c",
            start: start.addingTimeInterval(7_200),
            end: start.addingTimeInterval(7_201),
            concentration: 1
        )
        XCTAssertThrowsError(
            try builder.build(
                .init(date: "2026-09-14", captureOrigin: .device, trips: [first, second, extra])
            )
        ) { error in
            XCTAssertEqual(
                error as? DailyTripExposureReportError,
                .tooManyGeneratedSlices(maximum: 8_192)
            )
        }
    }
}

private extension DailyTripExposureReportBuilderTests {
    func trip(
        id: String,
        start: Date,
        end: Date,
        concentration: Double,
        origin: DailyTripReportCaptureOrigin = .device,
        synthetic: Bool = false,
        sliceCount: Int = 1
    ) -> DailyTripReportTrip {
        let scenarioOrigin: OutdoorStationScenarioTripOrigin = switch origin {
        case .device: .device
        case .simulator: .simulator
        case .uiTest: .uiTest
        }
        let source: OutdoorStationScenarioObservationSource = synthetic
            ? .syntheticFixture
            : .publicAirKorea
        let tripInput = TripInput(
            id: id,
            startedAt: start,
            endedAt: end,
            timeZone: ExposureCalculator.supportedTimeZone
        )
        let sliceDuration = end.timeIntervalSince(start) / Double(sliceCount)
        let slices = (0..<sliceCount).map { index in
            let sliceStart = start.addingTimeInterval(Double(index) * sliceDuration)
            let sliceEnd = index == sliceCount - 1
                ? end
                : start.addingTimeInterval(Double(index + 1) * sliceDuration)
            return ExposureSlice(
                id: "slice:\(id):\(index)",
                startedAt: sliceStart,
                endedAt: sliceEnd,
                environment: .outdoor,
                activity: .walking,
                concentrations: Concentrations(
                    pm25: Concentration(
                        valueUgPerM3: concentration,
                        status: .modeled,
                        sourceId: source.sourceId,
                        sourceVersion: source.adapterVersion
                    ),
                    pm10: nil
                ),
                ventilation: Ventilation(
                    litersPerMinute: 60,
                    method: .activityBaseline,
                    modelVersion: "ventilation",
                    sourceId: "epa"
                )
            )
        }
        let exposure = ExposureInput(
            schemaVersion: ExposureCalculator.supportedSchemaVersion,
            id: "exposure:\(id)",
            isSynthetic: synthetic,
            modelVersion: OutdoorStationScenarioBuilder.modelVersion,
            trip: tripInput,
            slices: slices
        )
        let recorded = CompletedTripExposureReportRequest(
            trip: tripInput,
            tripState: .completed,
            tripRevision: 2,
            segmentRevision: 1,
            segments: []
        )
        let station = OutdoorStationScenarioStation(id: "station", name: "종로", regionId: "seoul")
        let inputID = "input:\(id)"
        let report = OutdoorStationScenarioReport(
            policyVersion: OutdoorStationScenarioBuilder.policyVersion,
            modelVersion: OutdoorStationScenarioBuilder.modelVersion,
            inputId: inputID,
            inputSnapshot: OutdoorStationScenarioRequest(
                recordedTrip: recorded,
                tripOrigin: scenarioOrigin,
                observationSource: source,
                collectionStatus: .succeeded,
                selectedSegmentIds: [],
                station: station,
                referenceRange: .init(startedAt: start, endedAt: end),
                observations: [],
                ageYears: 45,
                intensity: .moderate,
                assumptions: .init(
                    stationApplicationConfirmed: true,
                    asiaSeoulHourlyEndTimeConfirmed: true,
                    epaPopulationMeanConfirmed: true
                )
            ),
            inputReference: .init(
                inputId: "recorded:\(id)",
                tripId: id,
                tripRevision: 2,
                segmentRevision: 1
            ),
            station: station,
            referenceRange: .init(startedAt: start, endedAt: end),
            selectedSegmentIds: [],
            tripOrigin: scenarioOrigin,
            observationSource: source,
            isSynthetic: synthetic,
            ageYears: 45,
            intensity: .moderate,
            assumptions: .init(
                stationApplicationConfirmed: true,
                asiaSeoulHourlyEndTimeConfirmed: true,
                epaPopulationMeanConfirmed: true
            ),
            ventilationProvenance: .init(
                modelId: "epa",
                modelVersion: "v1",
                sourceId: "epa",
                sourceVersion: "2011",
                sourceTitle: "EPA",
                sourceURL: "https://example.invalid",
                table: "6-2",
                population: "adults",
                statistic: "mean",
                originalUnit: "m3/min",
                outputUnit: "L/min",
                unitConversionMultiplier: 1_000,
                ageBand: nil,
                intensityClass: .moderate,
                intensityBasis: .scenarioAssumption
            ),
            exposureInput: exposure,
            calculation: try! ExposureCalculator().calculate(exposure),
            coverage: .init(
                totalSeconds: end.timeIntervalSince(start),
                selectedSegmentSeconds: end.timeIntervalSince(start),
                ventilationSeconds: end.timeIntervalSince(start),
                pm25CalculatedSeconds: end.timeIntervalSince(start),
                pm10CalculatedSeconds: 0
            ),
            observations: [],
            intervals: [],
            days: []
        )
        return DailyTripReportTrip(
            id: id,
            startedAt: start,
            endedAt: end,
            timeZone: ExposureCalculator.supportedTimeZone,
            captureOrigin: origin,
            tripRevision: 2,
            segmentRevision: 1,
            selection: DailyTripReportSelection(
                status: .selected,
                inputId: inputID,
                savedAt: end,
                report: report
            )
        )
    }

    func copy(
        _ trip: DailyTripReportTrip,
        tripRevision: Int,
        segmentRevision: Int? = nil
    ) -> DailyTripReportTrip {
        DailyTripReportTrip(
            id: trip.id,
            startedAt: trip.startedAt,
            endedAt: trip.endedAt,
            timeZone: trip.timeZone,
            captureOrigin: trip.captureOrigin,
            tripRevision: tripRevision,
            segmentRevision: segmentRevision ?? trip.segmentRevision,
            selection: trip.selection
        )
    }

    func utc(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
}
