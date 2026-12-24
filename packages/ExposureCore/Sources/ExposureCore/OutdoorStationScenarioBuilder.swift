import CryptoKit
import Foundation

public struct OutdoorStationScenarioBuilder: Sendable {
    public static let policyVersion = "outdoor_station_scenario_v1"
    public static let modelVersion = "outdoor_station_scenario_v1"
    public static let maximumSegments = 128
    public static let maximumObservations = 1_000
    public static let maximumSlices = 4_096
    public static let maximumReferenceDuration: TimeInterval = 7 * 24 * 60 * 60

    private let recordedTripBuilder: CompletedTripExposureReportBuilder
    private let ventilationModel: EPAVentilationBaseline
    private let calculator: ExposureCalculator

    public init(
        recordedTripBuilder: CompletedTripExposureReportBuilder = CompletedTripExposureReportBuilder(),
        ventilationModel: EPAVentilationBaseline = EPAVentilationBaseline(),
        calculator: ExposureCalculator = ExposureCalculator()
    ) {
        self.recordedTripBuilder = recordedTripBuilder
        self.ventilationModel = ventilationModel
        self.calculator = calculator
    }

    public func build(_ request: OutdoorStationScenarioRequest) throws -> OutdoorStationScenarioBuildResult {
        guard request.recordedTrip.segments.count <= Self.maximumSegments else {
            throw OutdoorStationScenarioError.tooManySegments
        }
        guard request.observations.count <= Self.maximumObservations else {
            throw OutdoorStationScenarioError.tooManyObservations
        }

        try validateStation(request.station)
        try validateReferenceRange(request.referenceRange, trip: request.recordedTrip.trip)
        try validateRecordedSegments(request.recordedTrip.segments)
        let selectedIds = try validateSelectedSegments(
            request.selectedSegmentIds,
            segments: request.recordedTrip.segments
        )
        let evaluatedObservations = try validateObservations(request)
        let baseline = try recordedTripBuilder.build(request.recordedTrip)

        let ventilation = try ventilationModel.estimate(
            ageYears: request.ageYears,
            intensity: request.intensity,
            basis: .explicitSelection
        )
        let unavailableReasons = readinessReasons(
            request: request,
            selectedIds: selectedIds,
            ventilation: ventilation
        )
        guard unavailableReasons.isEmpty,
              let ageYears = request.ageYears,
              let intensity = request.intensity,
              let modeledVentilation = ventilation.ventilation
        else {
            return OutdoorStationScenarioBuildResult(
                status: .unavailable,
                unavailableReasons: unavailableReasons,
                report: nil
            )
        }

        let inputId = makeInputId(request: request, selectedIds: selectedIds)
        let constructed = try makeSlices(
            inputId: inputId,
            baseline: baseline,
            selectedIds: Set(selectedIds),
            observations: evaluatedObservations,
            ventilation: modeledVentilation
        )
        let isSynthetic = request.tripOrigin != .device
            || request.observationSource == .syntheticFixture
        let exposureInput = ExposureInput(
            schemaVersion: ExposureCalculator.supportedSchemaVersion,
            id: inputId,
            isSynthetic: isSynthetic,
            modelVersion: Self.modelVersion,
            trip: request.recordedTrip.trip,
            slices: constructed.slices
        )
        let calculation = try calculator.calculate(exposureInput)
        let observationAudits = makeObservationAudits(
            observations: evaluatedObservations,
            appliedRanges: constructed.appliedRanges
        )
        let coverage = OutdoorStationScenarioCoverage(
            totalSeconds: request.recordedTrip.trip.endedAt.timeIntervalSince(
                request.recordedTrip.trip.startedAt
            ),
            selectedSegmentSeconds: request.recordedTrip.segments
                .filter { selectedIds.contains($0.id) }
                .reduce(0) { $0 + $1.endedAt.timeIntervalSince($1.startedAt) },
            ventilationSeconds: constructed.intervals
                .filter { $0.ventilationReasons.isEmpty }
                .reduce(0) { $0 + $1.endedAt.timeIntervalSince($1.startedAt) },
            pm25CalculatedSeconds: calculation.pollutants.pm25.calculatedSeconds,
            pm10CalculatedSeconds: calculation.pollutants.pm10.calculatedSeconds
        )
        let days = try makeDays(
            trip: request.recordedTrip.trip,
            calculation: calculation,
            intervals: constructed.intervals
        )
        let report = OutdoorStationScenarioReport(
            policyVersion: Self.policyVersion,
            modelVersion: Self.modelVersion,
            inputId: inputId,
            inputSnapshot: normalizedSnapshot(
                request,
                selectedIds: selectedIds,
                observations: evaluatedObservations.map(\.observation)
            ),
            inputReference: baseline.inputReference,
            station: request.station,
            referenceRange: request.referenceRange,
            selectedSegmentIds: selectedIds,
            tripOrigin: request.tripOrigin,
            observationSource: request.observationSource,
            isSynthetic: isSynthetic,
            ageYears: ageYears,
            intensity: intensity,
            assumptions: request.assumptions,
            ventilationProvenance: ventilation.provenance,
            exposureInput: exposureInput,
            calculation: calculation,
            coverage: coverage,
            observations: observationAudits,
            intervals: constructed.intervals,
            days: days
        )
        return OutdoorStationScenarioBuildResult(
            status: .calculated,
            unavailableReasons: [],
            report: report
        )
    }
}

private extension OutdoorStationScenarioBuilder {
    struct EvaluatedObservation {
        let observation: OutdoorStationScenarioObservation
        let modelRange: Range<Date>?
        let reasons: [OutdoorStationScenarioObservationReason]

        var canModel: Bool { modelRange != nil && reasons.isEmpty }
    }

    struct ConstructedSlices {
        let slices: [ExposureSlice]
        let intervals: [OutdoorStationScenarioInterval]
        let appliedRanges: [String: [OutdoorStationScenarioAppliedRange]]
    }

    struct SelectedObservation {
        let evaluated: EvaluatedObservation?
        let concentration: Concentration?
        let reasons: [OutdoorStationScenarioIntervalReason]
    }

    func validateStation(_ station: OutdoorStationScenarioStation) throws {
        guard isValidText(station.id, maximum: 200),
              isValidText(station.name, maximum: 100),
              isValidText(station.regionId, maximum: 64) else {
            throw OutdoorStationScenarioError.invalidStation
        }
    }

    func validateReferenceRange(
        _ range: OutdoorStationScenarioReferenceRange,
        trip: TripInput
    ) throws {
        let tripStart = trip.startedAt.timeIntervalSince1970
        let tripEnd = trip.endedAt.timeIntervalSince1970
        let from = floor(tripStart * 1_000) / 1_000
        let to = ceil((tripEnd + 3_600) * 1_000) / 1_000
        let duration = to - from
        guard tripStart.isFinite,
              tripEnd.isFinite,
              tripStart < tripEnd,
              from.isFinite,
              to.isFinite,
              duration > 0,
              duration <= Self.maximumReferenceDuration,
              range.startedAt == Date(timeIntervalSince1970: from),
              range.endedAt == Date(timeIntervalSince1970: to) else {
            throw OutdoorStationScenarioError.invalidReferenceRange
        }
    }

    func validateSelectedSegments(
        _ ids: [String],
        segments: [CompletedTripReportSegment]
    ) throws -> [String] {
        let byId = Dictionary(uniqueKeysWithValues: segments.map { ($0.id, $0) })
        var seen = Set<String>()
        for id in ids {
            guard seen.insert(id).inserted else {
                throw OutdoorStationScenarioError.duplicateSelectedSegment(id)
            }
            guard let segment = byId[id],
                  segment.environment == .outdoor,
                  segment.activity != .unknown else {
                throw OutdoorStationScenarioError.invalidSelectedSegment(id)
            }
        }
        return ids.sorted()
    }

    func validateRecordedSegments(_ segments: [CompletedTripReportSegment]) throws {
        var ids = Set<String>()
        for segment in segments where !ids.insert(segment.id).inserted {
            throw OutdoorStationScenarioError.duplicateRecordedSegment(segment.id)
        }
    }

    func validateObservations(
        _ request: OutdoorStationScenarioRequest
    ) throws -> [EvaluatedObservation] {
        var ids = Set<String>()
        var identities = Set<String>()
        var result: [EvaluatedObservation] = []
        for observation in request.observations {
            let record = observation.recordReference
            guard observation.source == request.observationSource else {
                throw OutdoorStationScenarioError.observationSourceMismatch(record.recordId)
            }
            guard ids.insert(record.recordId).inserted else {
                throw OutdoorStationScenarioError.duplicateObservationId(record.recordId)
            }
            let identity = "\(record.sourceId.utf8.count):\(record.sourceId):\(observation.stationId.utf8.count):\(observation.stationId):\(observation.pollutant.rawValue):\(observation.observedAt.timeIntervalSince1970.bitPattern)"
            guard identities.insert(identity).inserted else {
                throw OutdoorStationScenarioError.duplicateObservationIdentity(record.recordId)
            }
            guard record.revision > 0,
                  isValidText(record.recordId, maximum: 300),
                  validSourcePair(observation),
                  observation.stationId == request.station.id,
                  observation.stationName == request.station.name,
                  observation.regionId == request.station.regionId,
                  observation.stationNameOrigin == "request_scope"
                    || observation.stationNameOrigin == "response_match",
                  observation.unit == "ug/m3",
                  observation.timeZoneAssumption == ExposureCalculator.supportedTimeZone,
                  observation.semanticValidationStatus == .pending,
                  !observation.exposureEligible,
                  observation.intervalStartedAt == nil,
                  observation.intervalEndedAt == nil,
                  observation.observedAt.timeIntervalSince1970.isFinite,
                  observation.receivedAt.timeIntervalSince1970.isFinite,
                  observation.lastReceivedAt.timeIntervalSince1970.isFinite,
                  observation.receivedAt <= observation.lastReceivedAt,
                  observation.rawValue.map({ $0.count <= 100 }) != false,
                  observation.rawFlag.map({ $0.count <= 100 }) != false,
                  request.referenceRange.startedAt <= observation.observedAt,
                  observation.observedAt < request.referenceRange.endedAt,
                  isValidSlug(observation.qualityReason),
                  let parsedTime = parseRawTime(observation.rawTime),
                  parsedTime.date == observation.observedAt,
                  qualityFieldsAreConsistent(observation) else {
                throw OutdoorStationScenarioError.invalidObservation(record.recordId)
            }

            var reasons: [OutdoorStationScenarioObservationReason] = []
            if parsedTime.minute != 0 {
                reasons.append(.nonHourlyObservation)
            }
            if !observation.rawFlagPresent {
                reasons.append(.flagFieldMissing)
            }
            switch observation.quality {
            case .valueUnverified:
                if observation.valueUgPerM3 == nil { reasons.append(.sourceInvalidValue) }
            case .missing:
                reasons.append(.sourceMissing)
            case .invalidValue:
                reasons.append(.sourceInvalidValue)
            case .flagged:
                reasons.append(.sourceFlagged)
            }
            result.append(
                EvaluatedObservation(
                    observation: observation,
                    modelRange: parsedTime.minute == 0
                        ? observation.observedAt.addingTimeInterval(-3_600)..<observation.observedAt
                        : nil,
                    reasons: stableReasons(reasons)
                )
            )
        }
        return result.sorted(by: observationOrder)
    }

    func validSourcePair(_ observation: OutdoorStationScenarioObservation) -> Bool {
        observation.recordReference.sourceId == observation.source.sourceId
            && observation.recordReference.adapterVersion == observation.source.adapterVersion
    }

    func qualityFieldsAreConsistent(_ observation: OutdoorStationScenarioObservation) -> Bool {
        if !observation.rawValuePresent, observation.rawValue != nil { return false }
        if !observation.rawFlagPresent, observation.rawFlag != nil { return false }
        let hasFlag = observation.rawFlag.map { !$0.isEmpty } == true
        let raw = observation.rawValue
        let trimmedRaw = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        let decimalPattern = #"^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$"#
        let parsedRaw = trimmedRaw.flatMap { text -> Double? in
            guard text.range(of: decimalPattern, options: .regularExpression) != nil,
                  let value = Double(text), value.isFinite, value >= 0 else { return nil }
            return value
        }
        switch observation.quality {
        case .valueUnverified:
            guard !hasFlag,
                  let parsedRaw,
                  let value = observation.valueUgPerM3,
                  value.isFinite,
                  value >= 0,
                  value == parsedRaw else { return false }
            return observation.qualityReason == (observation.rawFlagPresent
                ? "semantic_validation_pending"
                : "flag_field_missing")
        case .missing:
            guard !hasFlag, observation.valueUgPerM3 == nil else { return false }
            if !observation.rawValuePresent {
                return raw == nil && observation.qualityReason == "value_field_missing"
            }
            return (raw == nil || trimmedRaw?.isEmpty == true || trimmedRaw == "-")
                && observation.qualityReason == "upstream_missing_value"
        case .invalidValue:
            return !hasFlag
                && observation.rawValuePresent
                && raw != nil
                && trimmedRaw?.isEmpty == false
                && trimmedRaw != "-"
                && parsedRaw == nil
                && observation.valueUgPerM3 == nil
                && observation.qualityReason == "upstream_invalid_value"
        case .flagged:
            return hasFlag
                && observation.valueUgPerM3 == nil
                && observation.qualityReason == "upstream_flag_present"
        }
    }

    func readinessReasons(
        request: OutdoorStationScenarioRequest,
        selectedIds: [String],
        ventilation: VentilationBindingResult
    ) -> [OutdoorStationScenarioUnavailableReason] {
        var reasons: [OutdoorStationScenarioUnavailableReason] = []
        if selectedIds.isEmpty { reasons.append(.segmentSelectionMissing) }
        if !request.assumptions.stationApplicationConfirmed {
            reasons.append(.stationApplicationNotConfirmed)
        }
        if !request.assumptions.asiaSeoulHourlyEndTimeConfirmed {
            reasons.append(.asiaSeoulHourlyEndTimeNotConfirmed)
        }
        if !request.assumptions.epaPopulationMeanConfirmed {
            reasons.append(.epaPopulationMeanNotConfirmed)
        }
        switch ventilation.unavailableReason {
        case .ageMissing: reasons.append(.ageMissing)
        case .ageOutOfScope: reasons.append(.ageOutOfScope)
        case .intensityMissing: break
        case .basisMissing: break
        case nil: break
        }
        if request.intensity == nil { reasons.append(.intensityMissing) }
        return stableReasons(reasons)
    }

    func makeSlices(
        inputId: String,
        baseline: CompletedTripExposureReport,
        selectedIds: Set<String>,
        observations: [EvaluatedObservation],
        ventilation: Ventilation
    ) throws -> ConstructedSlices {
        let baseIntervals = baseline.intervals
        var boundaries = Set<Date>()
        boundaries.insert(baseline.alignment.exposureInput.trip.startedAt)
        boundaries.insert(baseline.alignment.exposureInput.trip.endedAt)
        baseIntervals.forEach {
            boundaries.insert($0.startedAt)
            boundaries.insert($0.endedAt)
        }
        for observation in observations where observation.modelRange != nil {
            guard let modelRange = observation.modelRange else { continue }
            for interval in baseIntervals where interval.segmentId.map(selectedIds.contains) == true {
                let start = max(modelRange.lowerBound, interval.startedAt)
                let end = min(modelRange.upperBound, interval.endedAt)
                if start < end {
                    boundaries.insert(start)
                    boundaries.insert(end)
                }
            }
        }
        let ordered = boundaries.sorted()
        guard ordered.count > 1, ordered.count - 1 <= Self.maximumSlices else {
            throw OutdoorStationScenarioError.tooManySlices
        }

        var slices: [ExposureSlice] = []
        var audits: [OutdoorStationScenarioInterval] = []
        var appliedRanges: [String: [OutdoorStationScenarioAppliedRange]] = [:]
        for index in 0..<(ordered.count - 1) {
            let start = ordered[index]
            let end = ordered[index + 1]
            guard start < end,
                  let base = baseIntervals.first(where: {
                      $0.startedAt <= start && end <= $0.endedAt
                  }) else { continue }
            let isSelected = base.segmentId.map(selectedIds.contains) == true
            let pm25 = selectObservation(
                pollutant: .pm25,
                range: start..<end,
                base: base,
                isSelected: isSelected,
                observations: observations
            )
            let pm10 = selectObservation(
                pollutant: .pm10,
                range: start..<end,
                base: base,
                isSelected: isSelected,
                observations: observations
            )
            let ventilationReasons = baseReasons(base: base, isSelected: isSelected)
            let appliedVentilation = ventilationReasons.isEmpty ? ventilation : nil
            let sliceId = "\(inputId):slice:\(index)"
            slices.append(
                ExposureSlice(
                    id: sliceId,
                    startedAt: start,
                    endedAt: end,
                    environment: base.environment,
                    activity: base.activity,
                    concentrations: Concentrations(
                        pm25: pm25.concentration,
                        pm10: pm10.concentration
                    ),
                    ventilation: appliedVentilation
                )
            )
            audits.append(
                OutdoorStationScenarioInterval(
                    id: sliceId,
                    startedAt: start,
                    endedAt: end,
                    segmentId: base.segmentId,
                    environment: base.environment,
                    activity: base.activity,
                    pm25: OutdoorStationScenarioPollutantAudit(
                        recordReference: pm25.evaluated?.observation.recordReference,
                        reasons: pm25.reasons
                    ),
                    pm10: OutdoorStationScenarioPollutantAudit(
                        recordReference: pm10.evaluated?.observation.recordReference,
                        reasons: pm10.reasons
                    ),
                    ventilationReasons: ventilationReasons
                )
            )
            if let segmentId = base.segmentId {
                for evaluated in [pm25.evaluated, pm10.evaluated].compactMap({ $0 })
                    where evaluated.canModel {
                    appliedRanges[evaluated.observation.recordReference.recordId, default: []].append(
                        OutdoorStationScenarioAppliedRange(
                            segmentId: segmentId,
                            startedAt: start,
                            endedAt: end
                        )
                    )
                }
            }
        }
        return ConstructedSlices(
            slices: slices,
            intervals: audits,
            appliedRanges: appliedRanges
        )
    }

    func selectObservation(
        pollutant: Pollutant,
        range: Range<Date>,
        base: CompletedTripReportInterval,
        isSelected: Bool,
        observations: [EvaluatedObservation]
    ) -> SelectedObservation {
        let baseReasons = baseReasons(base: base, isSelected: isSelected)
        guard baseReasons.isEmpty else {
            return SelectedObservation(evaluated: nil, concentration: nil, reasons: baseReasons)
        }
        let covering = observations.filter {
            $0.observation.pollutant == pollutant
                && $0.modelRange.map { $0.lowerBound <= range.lowerBound && range.upperBound <= $0.upperBound }
                    == true
        }
        guard let evaluated = covering.first else {
            return SelectedObservation(
                evaluated: nil,
                concentration: nil,
                reasons: [.noObservation]
            )
        }
        guard evaluated.canModel, let value = evaluated.observation.valueUgPerM3 else {
            return SelectedObservation(
                evaluated: evaluated,
                concentration: nil,
                reasons: stableReasons(evaluated.reasons.map(intervalReason))
            )
        }
        let record = evaluated.observation.recordReference
        return SelectedObservation(
            evaluated: evaluated,
            concentration: Concentration(
                valueUgPerM3: value,
                status: .modeled,
                sourceId: record.sourceId,
                sourceVersion: record.adapterVersion
            ),
            reasons: []
        )
    }

    func baseReasons(
        base: CompletedTripReportInterval,
        isSelected: Bool
    ) -> [OutdoorStationScenarioIntervalReason] {
        if base.segmentId == nil { return [.unassigned] }
        if base.environment != .outdoor { return [.environmentNotOutdoor] }
        if base.activity == .unknown { return [.activityUnknown] }
        if !isSelected { return [.unselectedSegment] }
        return []
    }

    func intervalReason(
        _ reason: OutdoorStationScenarioObservationReason
    ) -> OutdoorStationScenarioIntervalReason {
        switch reason {
        case .nonHourlyObservation: .nonHourlyObservation
        case .flagFieldMissing: .flagFieldMissing
        case .sourceFlagged: .sourceFlagged
        case .sourceMissing: .sourceMissing
        case .sourceInvalidValue: .sourceInvalidValue
        case .applied, .noSelectedOverlap: .noObservation
        }
    }

    func makeObservationAudits(
        observations: [EvaluatedObservation],
        appliedRanges: [String: [OutdoorStationScenarioAppliedRange]]
    ) -> [OutdoorStationScenarioObservationAudit] {
        observations.map { evaluated in
            let ranges = (appliedRanges[evaluated.observation.recordReference.recordId] ?? [])
                .sorted(by: appliedRangeOrder)
            var reasons = evaluated.reasons
            if ranges.isEmpty, reasons.isEmpty { reasons.append(.noSelectedOverlap) }
            if !ranges.isEmpty { reasons.append(.applied) }
            return OutdoorStationScenarioObservationAudit(
                recordReference: evaluated.observation.recordReference,
                pollutant: evaluated.observation.pollutant,
                rawTime: evaluated.observation.rawTime,
                observedAt: evaluated.observation.observedAt,
                receivedAt: evaluated.observation.receivedAt,
                lastReceivedAt: evaluated.observation.lastReceivedAt,
                quality: evaluated.observation.quality,
                qualityReason: evaluated.observation.qualityReason,
                reasons: stableReasons(reasons),
                appliedRanges: ranges
            )
        }
    }

    func normalizedSnapshot(
        _ request: OutdoorStationScenarioRequest,
        selectedIds: [String],
        observations: [OutdoorStationScenarioObservation]
    ) -> OutdoorStationScenarioRequest {
        let sortedSegments = request.recordedTrip.segments.sorted(by: segmentOrder)
        return OutdoorStationScenarioRequest(
            recordedTrip: CompletedTripExposureReportRequest(
                trip: request.recordedTrip.trip,
                tripState: request.recordedTrip.tripState,
                tripRevision: request.recordedTrip.tripRevision,
                segmentRevision: request.recordedTrip.segmentRevision,
                segments: sortedSegments
            ),
            tripOrigin: request.tripOrigin,
            observationSource: request.observationSource,
            collectionStatus: request.collectionStatus,
            selectedSegmentIds: selectedIds,
            station: request.station,
            referenceRange: request.referenceRange,
            observations: observations.sorted(by: rawObservationOrder),
            ageYears: request.ageYears,
            intensity: request.intensity,
            assumptions: request.assumptions
        )
    }

    func makeDays(
        trip: TripInput,
        calculation: ExposureResult,
        intervals: [OutdoorStationScenarioInterval]
    ) throws -> [OutdoorStationScenarioDay] {
        guard let timeZone = TimeZone(identifier: trip.timeZone) else {
            throw ExposureValidationError.unsupportedTimeZone(trip.timeZone)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let calculations = Dictionary(uniqueKeysWithValues: calculation.daily.map { ($0.date, $0) })
        var days: [OutdoorStationScenarioDay] = []
        var dayStart = calendar.startOfDay(for: trip.startedAt)
        while dayStart < trip.endedAt {
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
                throw OutdoorStationScenarioError.calculationFailed
            }
            let start = max(dayStart, trip.startedAt)
            let end = min(nextDay, trip.endedAt)
            if start < end {
                let date = formatter.string(from: dayStart)
                guard let daily = calculations[date] else {
                    throw OutdoorStationScenarioError.calculationFailed
                }
                days.append(
                    OutdoorStationScenarioDay(
                        date: date,
                        scopeStartedAt: start,
                        scopeEndedAt: end,
                        pollutants: daily.pollutants,
                        intervals: intervals.compactMap { clipped($0, to: start..<end, date: date) }
                    )
                )
            }
            dayStart = nextDay
        }
        guard days.count == calculation.daily.count else {
            throw OutdoorStationScenarioError.calculationFailed
        }
        return days
    }

    func clipped(
        _ interval: OutdoorStationScenarioInterval,
        to range: Range<Date>,
        date: String
    ) -> OutdoorStationScenarioInterval? {
        let start = max(interval.startedAt, range.lowerBound)
        let end = min(interval.endedAt, range.upperBound)
        guard start < end else { return nil }
        return OutdoorStationScenarioInterval(
            id: "day:\(date):\(interval.id)",
            startedAt: start,
            endedAt: end,
            segmentId: interval.segmentId,
            environment: interval.environment,
            activity: interval.activity,
            pm25: interval.pm25,
            pm10: interval.pm10,
            ventilationReasons: interval.ventilationReasons
        )
    }
}

private extension OutdoorStationScenarioBuilder {
    func makeInputId(
        request: OutdoorStationScenarioRequest,
        selectedIds: [String]
    ) -> String {
        var values: [String] = [
            Self.policyVersion,
            Self.modelVersion,
            EPAVentilationBaseline.modelVersion,
            EPAVentilationBaseline.sourceId,
            EPAVentilationBaseline.sourceVersion,
            EPAVentilationBaseline.sourceTitle,
            EPAVentilationBaseline.sourceURL,
            EPAVentilationBaseline.table,
            EPAVentilationBaseline.population,
            EPAVentilationBaseline.statistic,
            EPAVentilationBaseline.originalUnit,
            EPAVentilationBaseline.outputUnit,
            String(EPAVentilationBaseline.unitConversionMultiplier.bitPattern),
            "trip",
            request.recordedTrip.trip.id,
            String(request.recordedTrip.trip.startedAt.timeIntervalSince1970.bitPattern),
            String(request.recordedTrip.trip.endedAt.timeIntervalSince1970.bitPattern),
            request.recordedTrip.trip.timeZone,
            request.recordedTrip.tripState.rawValue,
            String(request.recordedTrip.tripRevision),
            String(request.recordedTrip.segmentRevision),
            request.tripOrigin.rawValue,
            request.observationSource.rawValue,
            request.observationSource.sourceId,
            request.observationSource.adapterVersion,
            request.observationSource.semanticValidationStatus.rawValue,
            request.observationSource.exposureEligible ? "1" : "0",
            request.collectionStatus.rawValue,
            "station",
            request.station.id,
            request.station.name,
            request.station.regionId,
            String(request.referenceRange.startedAt.timeIntervalSince1970.bitPattern),
            String(request.referenceRange.endedAt.timeIntervalSince1970.bitPattern),
            request.assumptions.stationApplicationConfirmed ? "1" : "0",
            request.assumptions.asiaSeoulHourlyEndTimeConfirmed ? "1" : "0",
            request.assumptions.epaPopulationMeanConfirmed ? "1" : "0",
            "segments",
            String(request.recordedTrip.segments.count),
        ]
        appendOptional(request.ageYears.map { String($0.bitPattern) }, label: "age", to: &values)
        appendOptional(request.intensity?.rawValue, label: "intensity", to: &values)
        appendOptional(
            request.observationSource.intervalStartedAt.map {
                String($0.timeIntervalSince1970.bitPattern)
            },
            label: "source_interval_start",
            to: &values
        )
        appendOptional(
            request.observationSource.intervalEndedAt.map {
                String($0.timeIntervalSince1970.bitPattern)
            },
            label: "source_interval_end",
            to: &values
        )
        for segment in request.recordedTrip.segments.sorted(by: segmentOrder) {
            values.append(contentsOf: [
                segment.id,
                String(segment.startedAt.timeIntervalSince1970.bitPattern),
                String(segment.endedAt.timeIntervalSince1970.bitPattern),
                segment.environment.rawValue,
                segment.activity.rawValue,
            ])
        }
        values.append(contentsOf: ["selected_segments", String(selectedIds.count)])
        values.append(contentsOf: selectedIds)
        values.append(contentsOf: ["observations", String(request.observations.count)])
        for observation in request.observations.sorted(by: rawObservationOrder) {
            let record = observation.recordReference
            values.append(contentsOf: [
                observation.source.rawValue,
                record.recordId,
                String(record.revision),
                record.sourceId,
                record.adapterVersion,
                observation.stationId,
                observation.stationName,
                observation.stationNameOrigin,
                observation.regionId,
                observation.pollutant.rawValue,
                observation.unit,
                observation.rawTime,
                String(observation.observedAt.timeIntervalSince1970.bitPattern),
                String(observation.receivedAt.timeIntervalSince1970.bitPattern),
                String(observation.lastReceivedAt.timeIntervalSince1970.bitPattern),
                observation.rawValuePresent ? "1" : "0",
                observation.rawFlagPresent ? "1" : "0",
                observation.quality.rawValue,
                observation.qualityReason,
                observation.semanticValidationStatus.rawValue,
                observation.exposureEligible ? "1" : "0",
            ])
            appendOptional(observation.rawValue, label: "raw_value", to: &values)
            appendOptional(observation.rawFlag, label: "raw_flag", to: &values)
            appendOptional(
                observation.valueUgPerM3.map { String($0.bitPattern) },
                label: "normalized_value",
                to: &values
            )
            appendOptional(
                observation.intervalStartedAt.map { String($0.timeIntervalSince1970.bitPattern) },
                label: "interval_start",
                to: &values
            )
            appendOptional(
                observation.intervalEndedAt.map { String($0.timeIntervalSince1970.bitPattern) },
                label: "interval_end",
                to: &values
            )
        }
        var data = Data()
        for value in values {
            let bytes = Data(value.utf8)
            data.append(Data("\(bytes.count):".utf8))
            data.append(bytes)
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "\(Self.policyVersion):\(digest)"
    }

    func appendOptional(_ value: String?, label: String, to values: inout [String]) {
        if let value {
            values.append(contentsOf: [label, "some", value])
        } else {
            values.append(contentsOf: [label, "none"])
        }
    }

    func parseRawTime(_ text: String) -> (date: Date, minute: Int)? {
        guard text.utf8.count == 16 else { return nil }
        let chars = Array(text.utf8)
        guard chars[4] == 45, chars[7] == 45, chars[10] == 32, chars[13] == 58 else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for index in range {
                guard chars[index] >= 48, chars[index] <= 57 else { return nil }
                value = value * 10 + Int(chars[index] - 48)
            }
            return value
        }
        guard let year = number(0..<4), year >= 1,
              let month = number(5..<7),
              let day = number(8..<10),
              let hour = number(11..<13),
              let minute = number(14..<16),
              minute <= 59,
              hour <= 24,
              hour < 24 || minute == 0,
              let timeZone = TimeZone(identifier: ExposureCalculator.supportedTimeZone) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let normalizedHour = hour == 24 ? 0 : hour
        guard let base = calendar.date(from: DateComponents(
            calendar: calendar,
            timeZone: timeZone,
            year: year,
            month: month,
            day: day,
            hour: normalizedHour,
            minute: minute,
            second: 0
        )),
        calendar.component(.year, from: base) == year,
        calendar.component(.month, from: base) == month,
        calendar.component(.day, from: base) == day,
        calendar.component(.hour, from: base) == normalizedHour,
        calendar.component(.minute, from: base) == minute else { return nil }
        let date = hour == 24 ? calendar.date(byAdding: .day, value: 1, to: base) : base
        guard let date else { return nil }
        return (date, minute)
    }

    func isValidText(_ value: String, maximum: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.count <= maximum
            && value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    func isValidSlug(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 64 else { return false }
        return value.unicodeScalars.enumerated().allSatisfy { index, scalar in
            let ascii = scalar.value
            if (65...90).contains(ascii) || (97...122).contains(ascii) { return true }
            if index > 0, (48...57).contains(ascii) || ascii == 95 { return true }
            return false
        }
    }

    func stableReasons<T: RawRepresentable & CaseIterable>(_ reasons: [T]) -> [T]
    where T.RawValue == String, T: Hashable {
        Array(Set(reasons)).sorted { $0.rawValue < $1.rawValue }
    }

    func observationOrder(_ lhs: EvaluatedObservation, _ rhs: EvaluatedObservation) -> Bool {
        rawObservationOrder(lhs.observation, rhs.observation)
    }

    func segmentOrder(
        _ lhs: CompletedTripReportSegment,
        _ rhs: CompletedTripReportSegment
    ) -> Bool {
        if lhs.startedAt != rhs.startedAt { return lhs.startedAt < rhs.startedAt }
        if lhs.endedAt != rhs.endedAt { return lhs.endedAt < rhs.endedAt }
        return lhs.id < rhs.id
    }

    func rawObservationOrder(
        _ lhs: OutdoorStationScenarioObservation,
        _ rhs: OutdoorStationScenarioObservation
    ) -> Bool {
        if lhs.observedAt != rhs.observedAt { return lhs.observedAt < rhs.observedAt }
        if lhs.pollutant != rhs.pollutant { return lhs.pollutant.rawValue < rhs.pollutant.rawValue }
        if lhs.recordReference.recordId != rhs.recordReference.recordId {
            return lhs.recordReference.recordId < rhs.recordReference.recordId
        }
        return lhs.recordReference.revision < rhs.recordReference.revision
    }

    func appliedRangeOrder(
        _ lhs: OutdoorStationScenarioAppliedRange,
        _ rhs: OutdoorStationScenarioAppliedRange
    ) -> Bool {
        if lhs.startedAt != rhs.startedAt { return lhs.startedAt < rhs.startedAt }
        if lhs.endedAt != rhs.endedAt { return lhs.endedAt < rhs.endedAt }
        return lhs.segmentId < rhs.segmentId
    }
}
