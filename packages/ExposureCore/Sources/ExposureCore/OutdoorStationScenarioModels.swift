import Foundation

public struct OutdoorStationScenarioStation: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let regionId: String

    public init(id: String, name: String, regionId: String) {
        self.id = id
        self.name = name
        self.regionId = regionId
    }
}

public struct OutdoorStationScenarioReferenceRange: Codable, Hashable, Sendable {
    public let startedAt: Date
    public let endedAt: Date

    public init(startedAt: Date, endedAt: Date) {
        self.startedAt = startedAt
        self.endedAt = endedAt
    }
}

public enum OutdoorStationScenarioTripOrigin: String, Codable, Hashable, Sendable {
    case device
    case simulator
    case uiTest = "ui_test"
}

public enum OutdoorStationScenarioObservationSource: String, Codable, Hashable, Sendable {
    case publicAirKorea = "public_airkorea"
    case syntheticFixture = "synthetic_fixture"

    public var sourceId: String {
        switch self {
        case .publicAirKorea: "airkorea"
        case .syntheticFixture: "synthetic_airkorea"
        }
    }

    public var adapterVersion: String {
        switch self {
        case .publicAirKorea: "airkorea-outdoor-v1"
        case .syntheticFixture: "synthetic-airkorea-outdoor-v1"
        }
    }

    public var semanticValidationStatus: ConcentrationSemanticValidationStatus { .pending }
    public var exposureEligible: Bool { false }
    public var intervalStartedAt: Date? { nil }
    public var intervalEndedAt: Date? { nil }
}

public enum OutdoorStationScenarioCollectionStatus: String, Codable, Hashable, Sendable {
    case never
    case started
    case succeeded
    case failed
}

public enum OutdoorStationObservationQuality: String, Codable, Hashable, Sendable {
    case valueUnverified = "value_unverified"
    case missing
    case invalidValue = "invalid_value"
    case flagged
}

public struct OutdoorStationScenarioObservation: Codable, Hashable, Sendable {
    public let source: OutdoorStationScenarioObservationSource
    public let recordReference: ConcentrationRecordReference
    public let stationId: String
    public let stationName: String
    public let stationNameOrigin: String
    public let regionId: String
    public let pollutant: Pollutant
    public let unit: String
    public let rawTime: String
    public let observedAt: Date
    public let timeZoneAssumption: String
    public let receivedAt: Date
    public let lastReceivedAt: Date
    public let rawValuePresent: Bool
    public let rawValue: String?
    public let rawFlagPresent: Bool
    public let rawFlag: String?
    public let valueUgPerM3: Double?
    public let quality: OutdoorStationObservationQuality
    public let qualityReason: String
    public let semanticValidationStatus: ConcentrationSemanticValidationStatus
    public let exposureEligible: Bool
    public let intervalStartedAt: Date?
    public let intervalEndedAt: Date?

    public init(
        source: OutdoorStationScenarioObservationSource,
        recordReference: ConcentrationRecordReference,
        stationId: String,
        stationName: String,
        stationNameOrigin: String,
        regionId: String,
        pollutant: Pollutant,
        unit: String,
        rawTime: String,
        observedAt: Date,
        timeZoneAssumption: String,
        receivedAt: Date,
        lastReceivedAt: Date,
        rawValuePresent: Bool,
        rawValue: String?,
        rawFlagPresent: Bool,
        rawFlag: String?,
        valueUgPerM3: Double?,
        quality: OutdoorStationObservationQuality,
        qualityReason: String,
        semanticValidationStatus: ConcentrationSemanticValidationStatus,
        exposureEligible: Bool,
        intervalStartedAt: Date?,
        intervalEndedAt: Date?
    ) {
        self.source = source
        self.recordReference = recordReference
        self.stationId = stationId
        self.stationName = stationName
        self.stationNameOrigin = stationNameOrigin
        self.regionId = regionId
        self.pollutant = pollutant
        self.unit = unit
        self.rawTime = rawTime
        self.observedAt = observedAt
        self.timeZoneAssumption = timeZoneAssumption
        self.receivedAt = receivedAt
        self.lastReceivedAt = lastReceivedAt
        self.rawValuePresent = rawValuePresent
        self.rawValue = rawValue
        self.rawFlagPresent = rawFlagPresent
        self.rawFlag = rawFlag
        self.valueUgPerM3 = valueUgPerM3
        self.quality = quality
        self.qualityReason = qualityReason
        self.semanticValidationStatus = semanticValidationStatus
        self.exposureEligible = exposureEligible
        self.intervalStartedAt = intervalStartedAt
        self.intervalEndedAt = intervalEndedAt
    }
}

public struct OutdoorStationScenarioAssumptions: Codable, Hashable, Sendable {
    public let stationApplicationConfirmed: Bool
    public let asiaSeoulHourlyEndTimeConfirmed: Bool
    public let epaPopulationMeanConfirmed: Bool

    public init(
        stationApplicationConfirmed: Bool,
        asiaSeoulHourlyEndTimeConfirmed: Bool,
        epaPopulationMeanConfirmed: Bool
    ) {
        self.stationApplicationConfirmed = stationApplicationConfirmed
        self.asiaSeoulHourlyEndTimeConfirmed = asiaSeoulHourlyEndTimeConfirmed
        self.epaPopulationMeanConfirmed = epaPopulationMeanConfirmed
    }
}

public struct OutdoorStationScenarioRequest: Codable, Hashable, Sendable {
    public let recordedTrip: CompletedTripExposureReportRequest
    public let tripOrigin: OutdoorStationScenarioTripOrigin
    public let observationSource: OutdoorStationScenarioObservationSource
    public let collectionStatus: OutdoorStationScenarioCollectionStatus
    public let selectedSegmentIds: [String]
    public let station: OutdoorStationScenarioStation
    public let referenceRange: OutdoorStationScenarioReferenceRange
    public let observations: [OutdoorStationScenarioObservation]
    public let ageYears: Double?
    public let intensity: EPAIntensityClass?
    public let assumptions: OutdoorStationScenarioAssumptions

    public init(
        recordedTrip: CompletedTripExposureReportRequest,
        tripOrigin: OutdoorStationScenarioTripOrigin,
        observationSource: OutdoorStationScenarioObservationSource,
        collectionStatus: OutdoorStationScenarioCollectionStatus,
        selectedSegmentIds: [String],
        station: OutdoorStationScenarioStation,
        referenceRange: OutdoorStationScenarioReferenceRange,
        observations: [OutdoorStationScenarioObservation],
        ageYears: Double?,
        intensity: EPAIntensityClass?,
        assumptions: OutdoorStationScenarioAssumptions
    ) {
        self.recordedTrip = recordedTrip
        self.tripOrigin = tripOrigin
        self.observationSource = observationSource
        self.collectionStatus = collectionStatus
        self.selectedSegmentIds = selectedSegmentIds
        self.station = station
        self.referenceRange = referenceRange
        self.observations = observations
        self.ageYears = ageYears
        self.intensity = intensity
        self.assumptions = assumptions
    }
}

public enum OutdoorStationScenarioUnavailableReason: String, CaseIterable, Codable, Hashable, Sendable {
    case segmentSelectionMissing = "segment_selection_missing"
    case stationApplicationNotConfirmed = "station_application_not_confirmed"
    case asiaSeoulHourlyEndTimeNotConfirmed = "asia_seoul_hourly_endtime_not_confirmed"
    case epaPopulationMeanNotConfirmed = "epa_population_mean_not_confirmed"
    case ageMissing = "age_missing"
    case ageOutOfScope = "age_out_of_scope"
    case intensityMissing = "intensity_missing"
}

public enum OutdoorStationScenarioIntervalReason: String, CaseIterable, Codable, Hashable, Sendable {
    case unassigned
    case unselectedSegment = "unselected_segment"
    case environmentNotOutdoor = "environment_not_outdoor"
    case activityUnknown = "activity_unknown"
    case noObservation = "no_observation"
    case sourceMissing = "source_missing"
    case sourceInvalidValue = "source_invalid_value"
    case sourceFlagged = "source_flagged"
    case nonHourlyObservation = "non_hourly_observation"
    case flagFieldMissing = "flag_field_missing"
    case ventilationUnavailable = "ventilation_unavailable"
}

public enum OutdoorStationScenarioObservationReason: String, CaseIterable, Codable, Hashable, Sendable {
    case applied
    case nonHourlyObservation = "non_hourly_observation"
    case flagFieldMissing = "flag_field_missing"
    case sourceFlagged = "source_flagged"
    case sourceMissing = "source_missing"
    case sourceInvalidValue = "source_invalid_value"
    case noSelectedOverlap = "no_selected_overlap"
}

public struct OutdoorStationScenarioAppliedRange: Codable, Hashable, Sendable {
    public let segmentId: String
    public let startedAt: Date
    public let endedAt: Date

    public init(segmentId: String, startedAt: Date, endedAt: Date) {
        self.segmentId = segmentId
        self.startedAt = startedAt
        self.endedAt = endedAt
    }
}

public struct OutdoorStationScenarioObservationAudit: Codable, Hashable, Identifiable, Sendable {
    public var id: String { recordReference.recordId }
    public let recordReference: ConcentrationRecordReference
    public let pollutant: Pollutant
    public let rawTime: String
    public let observedAt: Date
    public let receivedAt: Date
    public let lastReceivedAt: Date
    public let quality: OutdoorStationObservationQuality
    public let qualityReason: String
    public let reasons: [OutdoorStationScenarioObservationReason]
    public let appliedRanges: [OutdoorStationScenarioAppliedRange]

    public init(
        recordReference: ConcentrationRecordReference,
        pollutant: Pollutant,
        rawTime: String,
        observedAt: Date,
        receivedAt: Date,
        lastReceivedAt: Date,
        quality: OutdoorStationObservationQuality,
        qualityReason: String,
        reasons: [OutdoorStationScenarioObservationReason],
        appliedRanges: [OutdoorStationScenarioAppliedRange]
    ) {
        self.recordReference = recordReference
        self.pollutant = pollutant
        self.rawTime = rawTime
        self.observedAt = observedAt
        self.receivedAt = receivedAt
        self.lastReceivedAt = lastReceivedAt
        self.quality = quality
        self.qualityReason = qualityReason
        self.reasons = reasons
        self.appliedRanges = appliedRanges
    }
}

public struct OutdoorStationScenarioPollutantAudit: Codable, Hashable, Sendable {
    public let recordReference: ConcentrationRecordReference?
    public let reasons: [OutdoorStationScenarioIntervalReason]

    public init(
        recordReference: ConcentrationRecordReference?,
        reasons: [OutdoorStationScenarioIntervalReason]
    ) {
        self.recordReference = recordReference
        self.reasons = reasons
    }
}

public struct OutdoorStationScenarioInterval: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let startedAt: Date
    public let endedAt: Date
    public let segmentId: String?
    public let environment: TravelEnvironment
    public let activity: Activity
    public let pm25: OutdoorStationScenarioPollutantAudit
    public let pm10: OutdoorStationScenarioPollutantAudit
    public let ventilationReasons: [OutdoorStationScenarioIntervalReason]

    public init(
        id: String,
        startedAt: Date,
        endedAt: Date,
        segmentId: String?,
        environment: TravelEnvironment,
        activity: Activity,
        pm25: OutdoorStationScenarioPollutantAudit,
        pm10: OutdoorStationScenarioPollutantAudit,
        ventilationReasons: [OutdoorStationScenarioIntervalReason]
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.segmentId = segmentId
        self.environment = environment
        self.activity = activity
        self.pm25 = pm25
        self.pm10 = pm10
        self.ventilationReasons = ventilationReasons
    }
}

public struct OutdoorStationScenarioCoverage: Codable, Hashable, Sendable {
    public let totalSeconds: TimeInterval
    public let selectedSegmentSeconds: TimeInterval
    public let ventilationSeconds: TimeInterval
    public let pm25CalculatedSeconds: TimeInterval
    public let pm10CalculatedSeconds: TimeInterval

    public init(
        totalSeconds: TimeInterval,
        selectedSegmentSeconds: TimeInterval,
        ventilationSeconds: TimeInterval,
        pm25CalculatedSeconds: TimeInterval,
        pm10CalculatedSeconds: TimeInterval
    ) {
        self.totalSeconds = totalSeconds
        self.selectedSegmentSeconds = selectedSegmentSeconds
        self.ventilationSeconds = ventilationSeconds
        self.pm25CalculatedSeconds = pm25CalculatedSeconds
        self.pm10CalculatedSeconds = pm10CalculatedSeconds
    }
}

public struct OutdoorStationScenarioDay: Codable, Hashable, Identifiable, Sendable {
    public var id: String { date }
    public let date: String
    public let scopeStartedAt: Date
    public let scopeEndedAt: Date
    public let pollutants: PollutantResults
    public let intervals: [OutdoorStationScenarioInterval]

    public init(
        date: String,
        scopeStartedAt: Date,
        scopeEndedAt: Date,
        pollutants: PollutantResults,
        intervals: [OutdoorStationScenarioInterval]
    ) {
        self.date = date
        self.scopeStartedAt = scopeStartedAt
        self.scopeEndedAt = scopeEndedAt
        self.pollutants = pollutants
        self.intervals = intervals
    }
}

public struct OutdoorStationScenarioReport: Codable, Hashable, Sendable {
    public let policyVersion: String
    public let modelVersion: String
    public let inputId: String
    public let inputSnapshot: OutdoorStationScenarioRequest
    public let inputReference: CompletedTripReportInputReference
    public let station: OutdoorStationScenarioStation
    public let referenceRange: OutdoorStationScenarioReferenceRange
    public let selectedSegmentIds: [String]
    public let tripOrigin: OutdoorStationScenarioTripOrigin
    public let observationSource: OutdoorStationScenarioObservationSource
    public let isSynthetic: Bool
    public let ageYears: Double
    public let intensity: EPAIntensityClass
    public let assumptions: OutdoorStationScenarioAssumptions
    public let ventilationProvenance: VentilationProvenance
    public let exposureInput: ExposureInput
    public let calculation: ExposureResult
    public let coverage: OutdoorStationScenarioCoverage
    public let observations: [OutdoorStationScenarioObservationAudit]
    public let intervals: [OutdoorStationScenarioInterval]
    public let days: [OutdoorStationScenarioDay]

    public init(
        policyVersion: String,
        modelVersion: String,
        inputId: String,
        inputSnapshot: OutdoorStationScenarioRequest,
        inputReference: CompletedTripReportInputReference,
        station: OutdoorStationScenarioStation,
        referenceRange: OutdoorStationScenarioReferenceRange,
        selectedSegmentIds: [String],
        tripOrigin: OutdoorStationScenarioTripOrigin,
        observationSource: OutdoorStationScenarioObservationSource,
        isSynthetic: Bool,
        ageYears: Double,
        intensity: EPAIntensityClass,
        assumptions: OutdoorStationScenarioAssumptions,
        ventilationProvenance: VentilationProvenance,
        exposureInput: ExposureInput,
        calculation: ExposureResult,
        coverage: OutdoorStationScenarioCoverage,
        observations: [OutdoorStationScenarioObservationAudit],
        intervals: [OutdoorStationScenarioInterval],
        days: [OutdoorStationScenarioDay]
    ) {
        self.policyVersion = policyVersion
        self.modelVersion = modelVersion
        self.inputId = inputId
        self.inputSnapshot = inputSnapshot
        self.inputReference = inputReference
        self.station = station
        self.referenceRange = referenceRange
        self.selectedSegmentIds = selectedSegmentIds
        self.tripOrigin = tripOrigin
        self.observationSource = observationSource
        self.isSynthetic = isSynthetic
        self.ageYears = ageYears
        self.intensity = intensity
        self.assumptions = assumptions
        self.ventilationProvenance = ventilationProvenance
        self.exposureInput = exposureInput
        self.calculation = calculation
        self.coverage = coverage
        self.observations = observations
        self.intervals = intervals
        self.days = days
    }
}

public enum OutdoorStationScenarioBuildStatus: String, Codable, Hashable, Sendable {
    case calculated
    case unavailable
}

public struct OutdoorStationScenarioBuildResult: Codable, Hashable, Sendable {
    public let status: OutdoorStationScenarioBuildStatus
    public let unavailableReasons: [OutdoorStationScenarioUnavailableReason]
    public let report: OutdoorStationScenarioReport?

    public init(
        status: OutdoorStationScenarioBuildStatus,
        unavailableReasons: [OutdoorStationScenarioUnavailableReason],
        report: OutdoorStationScenarioReport?
    ) {
        self.status = status
        self.unavailableReasons = unavailableReasons
        self.report = report
    }
}

public enum OutdoorStationScenarioError: Error, Equatable, Sendable {
    case tooManySegments
    case tooManyObservations
    case tooManySlices
    case invalidStation
    case invalidReferenceRange
    case duplicateRecordedSegment(String)
    case invalidSelectedSegment(String)
    case duplicateSelectedSegment(String)
    case invalidObservation(String)
    case duplicateObservationId(String)
    case duplicateObservationIdentity(String)
    case observationSourceMismatch(String)
    case calculationFailed
}
