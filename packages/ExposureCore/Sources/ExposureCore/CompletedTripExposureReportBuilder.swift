import Foundation

public struct CompletedTripExposureReportBuilder: Sendable {
    public static let policyVersion = "recorded_trip_report_v1"

    private let aligner: ExposureAligner
    private let calculator: ExposureCalculator

    public init(
        aligner: ExposureAligner = ExposureAligner(),
        calculator: ExposureCalculator = ExposureCalculator()
    ) {
        self.aligner = aligner
        self.calculator = calculator
    }

    public func build(_ request: CompletedTripExposureReportRequest) throws -> CompletedTripExposureReport {
        guard request.tripState == .completed else {
            throw CompletedTripExposureReportError.tripNotCompleted
        }
        guard request.tripRevision > 0 else {
            throw CompletedTripExposureReportError.invalidTripRevision
        }
        guard request.segmentRevision >= 0 else {
            throw CompletedTripExposureReportError.invalidSegmentRevision
        }
        for segment in request.segments where
            segment.startedAt < request.trip.startedAt || segment.endedAt > request.trip.endedAt {
            throw CompletedTripExposureReportError.segmentOutsideTrip(segment.id)
        }

        let inputId = Self.canonicalInputId(for: request)
        let alignment = try aligner.align(
            ExposureAlignmentRequest(
                inputId: inputId,
                trip: request.trip,
                isSynthetic: false,
                segments: request.segments.map {
                    ExposureAlignmentSegment(
                        id: $0.id,
                        startedAt: $0.startedAt,
                        endedAt: $0.endedAt,
                        environment: $0.environment,
                        activity: $0.activity,
                        stationId: nil
                    )
                },
                concentrationBindings: [],
                ventilationBindings: []
            )
        )
        let calculation = try calculator.calculate(alignment.exposureInput)
        let intervals = try makeIntervals(alignment: alignment)
        let coverage = makeCoverage(trip: request.trip, intervals: intervals)
        let days = try makeDays(
            trip: request.trip,
            calculation: calculation,
            intervals: intervals
        )

        return CompletedTripExposureReport(
            policyVersion: Self.policyVersion,
            inputReference: CompletedTripReportInputReference(
                inputId: inputId,
                tripId: request.trip.id,
                tripRevision: request.tripRevision,
                segmentRevision: request.segmentRevision
            ),
            concentrationState: .notConnected,
            ventilationState: .notProvided,
            coverage: coverage,
            alignment: alignment,
            calculation: calculation,
            intervals: intervals,
            days: days
        )
    }

    public static func canonicalInputId(for request: CompletedTripExposureReportRequest) -> String {
        "\(policyVersion):\(request.trip.id.utf8.count):\(request.trip.id):\(request.tripRevision):\(request.segmentRevision)"
    }
}

private extension CompletedTripExposureReportBuilder {
    func makeIntervals(alignment: ExposureAlignmentResult) throws -> [CompletedTripReportInterval] {
        let slicesById = Dictionary(uniqueKeysWithValues: alignment.exposureInput.slices.map { ($0.id, $0) })
        guard slicesById.count == alignment.exposureInput.slices.count,
              alignment.sliceBindings.count == alignment.exposureInput.slices.count else {
            throw CompletedTripExposureReportError.inconsistentAlignmentAudit
        }
        return try alignment.sliceBindings.map { audit in
            guard let slice = slicesById[audit.sliceId] else {
                throw CompletedTripExposureReportError.inconsistentAlignmentAudit
            }
            return CompletedTripReportInterval(
                id: slice.id,
                sourceSliceId: slice.id,
                startedAt: slice.startedAt,
                endedAt: slice.endedAt,
                segmentId: audit.segmentId,
                source: audit.segmentId == nil ? .unassigned : .userInput,
                environment: slice.environment,
                activity: slice.activity,
                pm25Calculated: audit.pm25.concentration != nil && audit.pm25.reasons.isEmpty,
                pm10Calculated: audit.pm10.concentration != nil && audit.pm10.reasons.isEmpty,
                pm25Reasons: audit.pm25.reasons,
                pm10Reasons: audit.pm10.reasons,
                ventilationReasons: audit.ventilation.reasons
            )
        }
    }

    func makeCoverage(
        trip: TripInput,
        intervals: [CompletedTripReportInterval]
    ) -> CompletedTripReportCoverage {
        let total = trip.endedAt.timeIntervalSince(trip.startedAt)
        let input = intervals.filter { $0.source == .userInput }.reduce(0) { $0 + duration($1) }
        let knownEnvironment = intervals.filter {
            $0.source == .userInput && $0.environment != .unknown
        }.reduce(0) { $0 + duration($1) }
        let knownActivity = intervals.filter {
            $0.source == .userInput && $0.activity != .unknown
        }.reduce(0) { $0 + duration($1) }
        let unassigned = intervals.filter { $0.source == .unassigned }.reduce(0) { $0 + duration($1) }
        return CompletedTripReportCoverage(
            totalSeconds: total,
            inputSeconds: input,
            knownEnvironmentSeconds: knownEnvironment,
            knownActivitySeconds: knownActivity,
            unassignedSeconds: unassigned
        )
    }

    func makeDays(
        trip: TripInput,
        calculation: ExposureResult,
        intervals: [CompletedTripReportInterval]
    ) throws -> [CompletedTripReportDay] {
        guard let timeZone = TimeZone(identifier: trip.timeZone) else {
            throw ExposureAlignmentError.unsupportedTimeZone(trip.timeZone)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let resultsByDate = Dictionary(uniqueKeysWithValues: calculation.daily.map { ($0.date, $0) })

        var result: [CompletedTripReportDay] = []
        var dayStart = calendar.startOfDay(for: trip.startedAt)
        while dayStart < trip.endedAt {
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
                throw CompletedTripExposureReportError.inconsistentAlignmentAudit
            }
            let scopeStart = max(trip.startedAt, dayStart)
            let scopeEnd = min(trip.endedAt, nextDay)
            if scopeStart < scopeEnd {
                let date = formatter.string(from: dayStart)
                guard let daily = resultsByDate[date] else {
                    throw CompletedTripExposureReportError.inconsistentDailyResult(date)
                }
                let clipped = intervals.compactMap {
                    clippedInterval($0, to: scopeStart..<scopeEnd, date: date)
                }
                result.append(
                    CompletedTripReportDay(
                        date: date,
                        scopeStartedAt: scopeStart,
                        scopeEndedAt: scopeEnd,
                        pollutants: daily.pollutants,
                        intervals: clipped
                    )
                )
            }
            dayStart = nextDay
        }
        guard result.count == calculation.daily.count else {
            throw CompletedTripExposureReportError.inconsistentAlignmentAudit
        }
        return result
    }

    func clippedInterval(
        _ interval: CompletedTripReportInterval,
        to scope: Range<Date>,
        date: String
    ) -> CompletedTripReportInterval? {
        let start = max(interval.startedAt, scope.lowerBound)
        let end = min(interval.endedAt, scope.upperBound)
        guard start < end else { return nil }
        return CompletedTripReportInterval(
            id: "day:\(date):\(interval.sourceSliceId)",
            sourceSliceId: interval.sourceSliceId,
            startedAt: start,
            endedAt: end,
            segmentId: interval.segmentId,
            source: interval.source,
            environment: interval.environment,
            activity: interval.activity,
            pm25Calculated: interval.pm25Calculated,
            pm10Calculated: interval.pm10Calculated,
            pm25Reasons: interval.pm25Reasons,
            pm10Reasons: interval.pm10Reasons,
            ventilationReasons: interval.ventilationReasons
        )
    }

    func duration(_ interval: CompletedTripReportInterval) -> TimeInterval {
        interval.endedAt.timeIntervalSince(interval.startedAt)
    }
}
