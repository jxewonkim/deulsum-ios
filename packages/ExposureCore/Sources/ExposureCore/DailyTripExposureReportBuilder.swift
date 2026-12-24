import Foundation

public struct DailyTripExposureReportBuilder: Sendable {
    public static let policyVersion = "daily_trip_report_v1"
    public static let supportedTimeZone = "Asia/Seoul"
    public static let maximumTrips = 128
    public static let maximumGeneratedSlices = 8_192

    private let calculator: ExposureCalculator

    public init(calculator: ExposureCalculator = ExposureCalculator()) {
        self.calculator = calculator
    }

    public func dayRange(for date: String) throws -> Range<Date> {
        let dateBytes = Array(date.utf8)
        guard dateBytes.count == 10,
              dateBytes.enumerated().allSatisfy({ index, byte in
                  index == 4 || index == 7
                      ? byte == 45
                      : (48...57).contains(byte)
              }),
              let timeZone = TimeZone(identifier: Self.supportedTimeZone) else {
            throw DailyTripExposureReportError.invalidDate
        }
        let parts = date.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            throw DailyTripExposureReportError.invalidDate
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(
            calendar: calendar,
            timeZone: timeZone,
            year: year,
            month: month,
            day: day,
            hour: 0,
            minute: 0,
            second: 0
        )
        guard let candidate = calendar.date(from: components),
              calendar.dateComponents([.year, .month, .day], from: candidate).year == year,
              calendar.dateComponents([.year, .month, .day], from: candidate).month == month,
              calendar.dateComponents([.year, .month, .day], from: candidate).day == day,
              let interval = calendar.dateInterval(of: .day, for: candidate),
              interval.start < interval.end else {
            throw DailyTripExposureReportError.invalidDate
        }
        return interval.start..<interval.end
    }

    public func build(_ request: DailyTripExposureReportRequest) throws -> DailyTripExposureReport {
        let day = try dayRange(for: request.date)
        guard request.trips.count <= Self.maximumTrips else {
            throw DailyTripExposureReportError.tooManyTrips(maximum: Self.maximumTrips)
        }
        var tripsByID: [Data: ValidTrip] = [:]
        var canonicalTripIDs: [String: Data] = [:]
        for trip in request.trips {
            guard !trip.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  trip.startedAt.timeIntervalSinceReferenceDate.isFinite,
                  trip.endedAt.timeIntervalSinceReferenceDate.isFinite,
                  trip.startedAt < trip.endedAt,
                  trip.timeZone == Self.supportedTimeZone,
                  trip.tripRevision > 0,
                  trip.segmentRevision >= 0,
                  trip.captureOrigin == request.captureOrigin else {
                throw DailyTripExposureReportError.invalidTrip(trip.id)
            }
            let tripIDBytes = Data(trip.id.utf8)
            if canonicalTripIDs[trip.id] != nil {
                throw DailyTripExposureReportError.duplicateTripIdentifier(trip.id)
            }
            canonicalTripIDs[trip.id] = tripIDBytes
            guard let clipped = intersection(trip.startedAt..<trip.endedAt, day) else {
                throw DailyTripExposureReportError.invalidTrip(trip.id)
            }
            tripsByID[tripIDBytes] = ValidTrip(input: trip, clipped: clipped)
        }
        let trips = tripsByID.values.sorted(by: stableTripOrder)
        let windows = maximalWindows(trips: trips)
        let recordedSeconds = try finiteSum(
            windows.filter { !$0.tripKeys.isEmpty }.map(\.duration)
        )
        let overlappingSeconds = try finiteSum(
            windows.filter { $0.tripKeys.count > 1 }.map(\.duration)
        )

        let statuses = try Dictionary(uniqueKeysWithValues: trips.map { trip in
            (Data(trip.input.id.utf8), try selectionStatus(for: trip.input))
        })
        var generatedCount = 0
        for window in windows where window.tripKeys.count == 1 {
            guard let trip = tripsByID[window.tripKeys[0]],
                  statuses[window.tripKeys[0]] == .calculated,
                  let report = trip.input.selection.report else { continue }
            for slice in report.exposureInput.slices {
                guard slice.startedAt.timeIntervalSinceReferenceDate.isFinite,
                      slice.endedAt.timeIntervalSinceReferenceDate.isFinite,
                      slice.startedAt < slice.endedAt else {
                    throw DailyTripExposureReportError.invalidSelection(trip.input.id)
                }
                if intersection(
                    slice.startedAt..<slice.endedAt,
                    window.startedAt..<window.endedAt
                ) != nil {
                    generatedCount += 1
                }
            }
            guard generatedCount <= Self.maximumGeneratedSlices else {
                throw DailyTripExposureReportError.tooManyGeneratedSlices(
                    maximum: Self.maximumGeneratedSlices
                )
            }
        }

        var aggregate = Aggregate()
        var tripAggregates = Dictionary(uniqueKeysWithValues: trips.map {
            (Data($0.input.id.utf8), Aggregate())
        })
        var nonOverlappingSeconds: [Data: TimeInterval] = [:]
        var intervals: [DailyTripReportInterval] = []
        for (index, window) in windows.enumerated() where !window.tripKeys.isEmpty {
            let activeTripIDs = window.tripKeys.compactMap { tripsByID[$0]?.input.id }
            if window.tripKeys.count > 1 {
                intervals.append(
                    DailyTripReportInterval(
                        id: "overlap:\(index)",
                        startedAt: window.startedAt,
                        endedAt: window.endedAt,
                        activeTripIds: activeTripIDs,
                        status: .overlappingTrips,
                        tripStatus: nil,
                        pollutants: nil
                    )
                )
                continue
            }
            let tripKey = window.tripKeys[0]
            guard let trip = tripsByID[tripKey], let status = statuses[tripKey] else {
                throw DailyTripExposureReportError.invalidTrip(activeTripIDs.first ?? "")
            }
            let tripID = trip.input.id
            nonOverlappingSeconds[tripKey, default: 0] += window.duration
            guard status == .calculated, let report = trip.input.selection.report else {
                intervals.append(
                    DailyTripReportInterval(
                        id: "window:\(index)",
                        startedAt: window.startedAt,
                        endedAt: window.endedAt,
                        activeTripIds: [tripID],
                        status: .unavailable,
                        tripStatus: status,
                        pollutants: nil
                    )
                )
                continue
            }
            let calculated = try calculator.calculate(
                report.exposureInput,
                within: CalculationRange(startedAt: window.startedAt, endedAt: window.endedAt)
            )
            try aggregate.add(calculated.pollutants)
            try tripAggregates[tripKey, default: Aggregate()].add(calculated.pollutants)
            intervals.append(
                DailyTripReportInterval(
                    id: "window:\(index)",
                    startedAt: window.startedAt,
                    endedAt: window.endedAt,
                    activeTripIds: [tripID],
                    status: .calculated,
                    tripStatus: status,
                    pollutants: calculated.pollutants
                )
            )
        }

        let contributions = try trips.map { trip -> DailyTripReportTripContribution in
            let tripKey = Data(trip.input.id.utf8)
            let status = statuses[tripKey] ?? .archiveUnreadable
            let nonOverlap = nonOverlappingSeconds[tripKey, default: 0]
            let recorded = trip.clipped.upperBound.timeIntervalSince(trip.clipped.lowerBound)
            let overlap = recorded - nonOverlap
            guard overlap.isFinite, overlap >= 0 else {
                throw DailyTripExposureReportError.arithmeticOverflow
            }
            let report = trip.input.selection.report
            return DailyTripReportTripContribution(
                id: trip.input.id,
                startedAt: trip.clipped.lowerBound,
                endedAt: trip.clipped.upperBound,
                recordedSeconds: recorded,
                nonOverlappingSeconds: nonOverlap,
                overlappingSeconds: overlap,
                status: status,
                selectedInputId: trip.input.selection.inputId,
                selectedSavedAt: trip.input.selection.savedAt,
                station: report?.station,
                ageYears: report?.ageYears,
                intensity: report?.intensity,
                policyVersion: report?.policyVersion,
                modelVersion: report?.modelVersion,
                pollutants: try tripAggregates[tripKey, default: Aggregate()].results(
                    scopeSeconds: recorded
                )
            )
        }
        return DailyTripExposureReport(
            policyVersion: Self.policyVersion,
            exposureSchemaVersion: ExposureCalculator.supportedSchemaVersion,
            exposureEngineVersion: ExposureCalculator.engineVersion,
            date: request.date,
            captureOrigin: request.captureOrigin,
            scopeStartedAt: day.lowerBound,
            scopeEndedAt: day.upperBound,
            recordedSeconds: recordedSeconds,
            overlappingSeconds: overlappingSeconds,
            pollutants: try aggregate.results(scopeSeconds: recordedSeconds),
            trips: contributions,
            intervals: intervals
        )
    }
}

private extension DailyTripExposureReportBuilder {
    struct ValidTrip {
        let input: DailyTripReportTrip
        let clipped: Range<Date>
    }

    struct Window {
        let startedAt: Date
        let endedAt: Date
        let tripKeys: [Data]
        var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }
    }

    struct PollutantAccumulator {
        var dose = 0.0
        var calculatedSeconds = 0.0
        var modeledSeconds = 0.0
        var sources = Set<ConcentrationSourceReference>()

        mutating func add(_ value: PollutantExposure) throws {
            if let valueDose = value.doseUg {
                let next = dose + valueDose
                guard next.isFinite else { throw DailyTripExposureReportError.arithmeticOverflow }
                dose = next
            }
            let nextCalculated = calculatedSeconds + value.calculatedSeconds
            let nextModeled = modeledSeconds + value.modeledConcentrationSeconds
            guard nextCalculated.isFinite, nextModeled.isFinite else {
                throw DailyTripExposureReportError.arithmeticOverflow
            }
            calculatedSeconds = nextCalculated
            modeledSeconds = nextModeled
            sources.formUnion(value.sourceReferences)
        }

        func result(scopeSeconds: TimeInterval) -> PollutantExposure {
            let coverage: ExposureCoverage = calculatedSeconds == 0
                ? .none
                : (abs(calculatedSeconds - scopeSeconds) <= 0.000_001 ? .full : .partial)
            return PollutantExposure(
                doseUg: calculatedSeconds == 0 ? nil : dose,
                scopeSeconds: scopeSeconds,
                calculatedSeconds: calculatedSeconds,
                modeledConcentrationSeconds: modeledSeconds,
                coverage: coverage,
                sourceReferences: sources.sorted {
                    ($0.sourceId, $0.sourceVersion, $0.status.rawValue)
                        < ($1.sourceId, $1.sourceVersion, $1.status.rawValue)
                }
            )
        }
    }

    struct Aggregate {
        var pm25 = PollutantAccumulator()
        var pm10 = PollutantAccumulator()

        mutating func add(_ value: PollutantResults) throws {
            try pm25.add(value.pm25)
            try pm10.add(value.pm10)
        }

        func results(scopeSeconds: TimeInterval) throws -> PollutantResults {
            guard scopeSeconds.isFinite, scopeSeconds >= 0,
                  pm25.calculatedSeconds <= scopeSeconds + 0.000_001,
                  pm10.calculatedSeconds <= scopeSeconds + 0.000_001 else {
                throw DailyTripExposureReportError.arithmeticOverflow
            }
            return PollutantResults(
                pm25: pm25.result(scopeSeconds: scopeSeconds),
                pm10: pm10.result(scopeSeconds: scopeSeconds)
            )
        }
    }

    func selectionStatus(for trip: DailyTripReportTrip) throws -> DailyTripReportTripStatus {
        let selection = trip.selection
        switch selection.status {
        case .notSelected:
            guard selection.inputId == nil, selection.savedAt == nil, selection.report == nil else {
                throw DailyTripExposureReportError.invalidSelection(trip.id)
            }
            return .notSelected
        case .selectionMissing, .selectionIdentityChanged, .archiveUnreadable, .archiveUnsupported:
            guard let inputId = selection.inputId,
                  !inputId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let savedAt = selection.savedAt,
                  savedAt.timeIntervalSinceReferenceDate.isFinite,
                  selection.report == nil else {
                throw DailyTripExposureReportError.invalidSelection(trip.id)
            }
            return switch selection.status {
            case .selectionMissing: .selectionMissing
            case .selectionIdentityChanged: .selectionIdentityChanged
            case .archiveUnreadable: .archiveUnreadable
            case .archiveUnsupported: .archiveUnsupported
            case .notSelected, .selected: throw DailyTripExposureReportError.invalidSelection(trip.id)
            }
        case .selected:
            guard let report = selection.report,
                  exactString(selection.inputId, report.inputId),
                  let savedAt = selection.savedAt,
                  savedAt.timeIntervalSinceReferenceDate.isFinite else {
                throw DailyTripExposureReportError.invalidSelection(trip.id)
            }
            if report.inputReference.segmentRevision != trip.segmentRevision {
                return .segmentRevisionChanged
            }
            if report.inputReference.tripRevision != trip.tripRevision {
                return .tripRevisionChanged
            }
            let snapshot = report.inputSnapshot.recordedTrip.trip
            guard exactString(report.inputReference.tripId, trip.id),
                  exactString(snapshot.id, trip.id),
                  snapshot.startedAt == trip.startedAt,
                  snapshot.endedAt == trip.endedAt,
                  snapshot.timeZone == trip.timeZone,
                  exactString(report.exposureInput.trip.id, trip.id),
                  report.exposureInput.trip.startedAt == trip.startedAt,
                  report.exposureInput.trip.endedAt == trip.endedAt,
                  report.exposureInput.trip.timeZone == trip.timeZone,
                  scenarioOrigin(report.tripOrigin) == trip.captureOrigin else {
                return .tripSnapshotMismatch
            }
            if trip.captureOrigin == .device, report.isSynthetic {
                return .syntheticArchiveExcluded
            }
            guard exactString(report.policyVersion, OutdoorStationScenarioBuilder.policyVersion),
                  exactString(report.modelVersion, OutdoorStationScenarioBuilder.modelVersion) else {
                return .archiveUnsupported
            }
            return .calculated
        }
    }

    func scenarioOrigin(_ origin: OutdoorStationScenarioTripOrigin) -> DailyTripReportCaptureOrigin {
        switch origin {
        case .device: .device
        case .simulator: .simulator
        case .uiTest: .uiTest
        }
    }

    func maximalWindows(trips: [ValidTrip]) -> [Window] {
        let boundaries = Set(trips.flatMap { [$0.clipped.lowerBound, $0.clipped.upperBound] }).sorted()
        guard boundaries.count > 1 else { return [] }
        var windows: [Window] = []
        for pair in zip(boundaries, boundaries.dropFirst()) where pair.0 < pair.1 {
            let keys = trips.filter {
                $0.clipped.lowerBound < pair.1 && $0.clipped.upperBound > pair.0
            }.map { Data($0.input.id.utf8) }.sorted { $0.lexicographicallyPrecedes($1) }
            if let last = windows.last, last.tripKeys == keys, last.endedAt == pair.0 {
                windows[windows.count - 1] = Window(
                    startedAt: last.startedAt,
                    endedAt: pair.1,
                    tripKeys: keys
                )
            } else {
                windows.append(Window(startedAt: pair.0, endedAt: pair.1, tripKeys: keys))
            }
        }
        return windows
    }

    func stableTripOrder(_ lhs: ValidTrip, _ rhs: ValidTrip) -> Bool {
        if lhs.clipped.lowerBound == rhs.clipped.lowerBound {
            return Data(lhs.input.id.utf8).lexicographicallyPrecedes(Data(rhs.input.id.utf8))
        }
        return lhs.clipped.lowerBound < rhs.clipped.lowerBound
    }

    func intersection(_ lhs: Range<Date>, _ rhs: Range<Date>) -> Range<Date>? {
        let start = max(lhs.lowerBound, rhs.lowerBound)
        let end = min(lhs.upperBound, rhs.upperBound)
        return start < end ? start..<end : nil
    }

    func finiteSum(_ values: [TimeInterval]) throws -> TimeInterval {
        try values.reduce(0) { result, value in
            let next = result + value
            guard value.isFinite, value >= 0, next.isFinite else {
                throw DailyTripExposureReportError.arithmeticOverflow
            }
            return next
        }
    }

    func exactString(_ lhs: String?, _ rhs: String) -> Bool {
        guard let lhs else { return false }
        return lhs.utf8.elementsEqual(rhs.utf8)
    }
}
