import Foundation
import Testing
@testable import ExposureCore

@Suite("Completed trip exposure report")
struct CompletedTripExposureReportBuilderTests {
    private let builder = CompletedTripExposureReportBuilder()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("a user interval and its complement preserve the full denominator without inventing dose")
    func coverageAndNullDose() throws {
        let report = try builder.build(
            request(
                segments: [
                    segment(
                        id: "confirmed",
                        start: 300,
                        end: 900,
                        environment: .subwayPlatform,
                        activity: .unknown
                    )
                ]
            )
        )

        #expect(report.policyVersion == "recorded_trip_report_v1")
        #expect(report.inputReference.tripRevision == 7)
        #expect(report.inputReference.segmentRevision == 2)
        #expect(report.alignment.exposureInput.isSynthetic == false)
        #expect(report.alignment.concentrationBindings.isEmpty)
        #expect(report.alignment.ventilationBindings.isEmpty)
        #expect(report.concentrationState == .notConnected)
        #expect(report.ventilationState == .notProvided)
        #expect(report.coverage.totalSeconds == 1_800)
        #expect(report.coverage.inputSeconds == 600)
        #expect(report.coverage.knownEnvironmentSeconds == 600)
        #expect(report.coverage.knownActivitySeconds == 0)
        #expect(report.coverage.unassignedSeconds == 1_200)
        #expect(report.intervals.count == 3)
        #expect(report.intervals.map(\.source) == [.unassigned, .userInput, .unassigned])

        for pollutant in Pollutant.allCases {
            let result = report.calculation.pollutants[pollutant]
            #expect(result.doseUg == nil)
            #expect(result.scopeSeconds == 1_800)
            #expect(result.calculatedSeconds == 0)
            #expect(result.modeledConcentrationSeconds == 0)
            #expect(result.coverage == .none)
            #expect(result.sourceReferences.isEmpty)
        }
        #expect(report.alignment.exposureInput.slices.allSatisfy {
            $0.concentrations.pm25 == nil
                && $0.concentrations.pm10 == nil
                && $0.ventilation == nil
        })
        #expect(report.days.allSatisfy { day in
            Pollutant.allCases.allSatisfy { pollutant in
                let result = day.pollutants[pollutant]
                return result.doseUg == nil
                    && result.calculatedSeconds == 0
                    && result.modeledConcentrationSeconds == 0
                    && result.coverage == .none
                    && result.sourceReferences.isEmpty
            }
        })
        let confirmed = try #require(report.intervals.first { $0.segmentId == "confirmed" })
        #expect(confirmed.environment == .subwayPlatform)
        #expect(confirmed.activity == .unknown)
        #expect(confirmed.pm25Reasons.contains(.concentrationDataMissing))
        #expect(confirmed.pm25Reasons.contains(.activityUnknown))
        #expect(confirmed.ventilationReasons == [.activityUnknown, .ventilationIntervalMissing])
        let unassigned = try #require(report.intervals.first { $0.source == .unassigned })
        #expect(unassigned.segmentId == nil)
        #expect(unassigned.environment == .unknown)
        #expect(unassigned.activity == .unknown)
        #expect(unassigned.pm25Reasons.contains(.segmentUnconfirmed))
    }

    @Test("Asia Seoul midnight splits only this trip into 600 and 1200 second daily scopes")
    func dailyMidnightSplit() throws {
        let seoulStart = try #require(
            ISO8601DateFormatter().date(from: "2026-09-10T14:50:00Z")
        )
        let report = try builder.build(
            request(
                start: seoulStart,
                duration: 1_800,
                segments: [
                    CompletedTripReportSegment(
                        id: "across-midnight",
                        startedAt: seoulStart.addingTimeInterval(300),
                        endedAt: seoulStart.addingTimeInterval(900),
                        environment: .outdoor,
                        activity: .walking
                    )
                ]
            )
        )

        #expect(report.days.map(\.date) == ["2026-09-10", "2026-09-11"])
        #expect(report.days.map { $0.scopeEndedAt.timeIntervalSince($0.scopeStartedAt) } == [600, 1_200])
        #expect(report.days.map { $0.pollutants.pm25.scopeSeconds } == [600, 1_200])
        #expect(report.days.map { $0.pollutants.pm10.scopeSeconds } == [600, 1_200])
        #expect(report.days.flatMap(\.intervals).reduce(0) {
            $0 + $1.endedAt.timeIntervalSince($1.startedAt)
        } == 1_800)
        #expect(report.days[0].intervals.last?.endedAt == report.days[1].scopeStartedAt)
        #expect(report.days[1].intervals.first?.startedAt == report.days[1].scopeStartedAt)
    }

    @Test("input order and exact retries produce one deterministic report")
    func deterministicOrdering() throws {
        let early = segment(id: "early", start: 0, end: 300, environment: .outdoor, activity: .walking)
        let late = segment(id: "late", start: 900, end: 1_800, environment: .subwayCar, activity: .riding)
        let forward = try builder.build(request(segments: [early, late]))
        let reversedRetry = try builder.build(request(segments: [late, early, late]))

        #expect(forward == reversedRetry)
        #expect(forward.inputReference.inputId == "recorded_trip_report_v1:4:trip:7:2")
        #expect(forward.intervals.map(\.segmentId) == ["early", nil, "late"])
        let data = try ExposureCoding.makeJSONEncoder().encode(forward)
        let decoded = try ExposureCoding.makeJSONDecoder().decode(
            CompletedTripExposureReport.self,
            from: data
        )
        #expect(decoded == forward)

        let revised = try builder.build(request(tripRevision: 8, segments: [early, late]))
        #expect(revised.inputReference.inputId != forward.inputReference.inputId)
        let unicodeColon = try builder.build(request(tripId: "이동:아", segments: []))
        #expect(unicodeColon.inputReference.inputId == "recorded_trip_report_v1:10:이동:아:7:2")
    }

    @Test("unfinished, invalid references, outside segments, overlaps, and zero duration fail closed")
    func invalidInputs() throws {
        #expect(throws: CompletedTripExposureReportError.tripNotCompleted) {
            try builder.build(request(state: .interrupted))
        }
        #expect(throws: CompletedTripExposureReportError.invalidTripRevision) {
            try builder.build(request(tripRevision: 0))
        }
        #expect(throws: CompletedTripExposureReportError.invalidSegmentRevision) {
            try builder.build(request(segmentRevision: -1))
        }
        #expect(throws: CompletedTripExposureReportError.segmentOutsideTrip("outside")) {
            try builder.build(request(segments: [segment(id: "outside", start: -1, end: 10)]))
        }
        #expect(throws: ExposureAlignmentError.overlappingSegments(firstId: "a", secondId: "b")) {
            try builder.build(
                request(segments: [
                    segment(id: "b", start: 200, end: 500),
                    segment(id: "a", start: 0, end: 300),
                ])
            )
        }
        #expect(throws: ExposureAlignmentError.invalidTripRange) {
            try builder.build(request(duration: 0))
        }
    }

    @Test("an empty stored segment snapshot is one full unassigned interval")
    func emptySnapshot() throws {
        let report = try builder.build(request(segments: []))
        let interval = try #require(report.intervals.first)
        #expect(report.intervals.count == 1)
        #expect(interval.source == .unassigned)
        #expect(interval.startedAt == start)
        #expect(interval.endedAt == start.addingTimeInterval(1_800))
        #expect(report.coverage.inputSeconds == 0)
        #expect(report.coverage.unassignedSeconds == 1_800)
    }
}

private extension CompletedTripExposureReportBuilderTests {
    func request(
        tripId: String = "trip",
        start: Date? = nil,
        duration: TimeInterval = 1_800,
        state: CompletedTripReportTripState = .completed,
        tripRevision: Int = 7,
        segmentRevision: Int = 2,
        segments: [CompletedTripReportSegment] = []
    ) -> CompletedTripExposureReportRequest {
        let start = start ?? self.start
        return CompletedTripExposureReportRequest(
            trip: TripInput(
                id: tripId,
                startedAt: start,
                endedAt: start.addingTimeInterval(duration),
                timeZone: "Asia/Seoul"
            ),
            tripState: state,
            tripRevision: tripRevision,
            segmentRevision: segmentRevision,
            segments: segments
        )
    }

    func segment(
        id: String,
        start: TimeInterval,
        end: TimeInterval,
        environment: TravelEnvironment = .unknown,
        activity: Activity = .unknown
    ) -> CompletedTripReportSegment {
        CompletedTripReportSegment(
            id: id,
            startedAt: self.start.addingTimeInterval(start),
            endedAt: self.start.addingTimeInterval(end),
            environment: environment,
            activity: activity
        )
    }
}
