import Foundation

public struct ExposureAlignmentRequest: Codable, Hashable, Sendable {
    public let inputId: String
    public let trip: TripInput
    public let isSynthetic: Bool
    public let segments: [ExposureAlignmentSegment]
    public let concentrationBindings: [ExposureConcentrationBinding]
    public let ventilationBindings: [ExposureVentilationBinding]

    public init(
        inputId: String,
        trip: TripInput,
        isSynthetic: Bool,
        segments: [ExposureAlignmentSegment],
        concentrationBindings: [ExposureConcentrationBinding],
        ventilationBindings: [ExposureVentilationBinding]
    ) {
        self.inputId = inputId
        self.trip = trip
        self.isSynthetic = isSynthetic
        self.segments = segments
        self.concentrationBindings = concentrationBindings
        self.ventilationBindings = ventilationBindings
    }
}

public struct ExposureAlignmentSegment: Codable, Hashable, Sendable {
    public let id: String
    public let startedAt: Date
    public let endedAt: Date
    public let environment: TravelEnvironment
    public let activity: Activity
    public let stationId: String?

    public init(
        id: String,
        startedAt: Date,
        endedAt: Date,
        environment: TravelEnvironment,
        activity: Activity,
        stationId: String?
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.environment = environment
        self.activity = activity
        self.stationId = stationId
    }
}

public enum ConcentrationBindingOrigin: String, Codable, Hashable, Sendable {
    case synthetic
    case publicObservation = "public_observation"
}

public enum ConcentrationSemanticValidationStatus: String, Codable, Hashable, Sendable {
    case validated
    case pending
}

public enum ConcentrationSourceQualityStatus: String, Codable, Hashable, Sendable {
    case valid
    case missing
    case invalid
    case flagged
}

public struct ConcentrationRecordReference: Codable, Hashable, Sendable {
    public let recordId: String
    public let revision: Int
    public let sourceId: String
    public let adapterVersion: String

    public init(recordId: String, revision: Int, sourceId: String, adapterVersion: String) {
        self.recordId = recordId
        self.revision = revision
        self.sourceId = sourceId
        self.adapterVersion = adapterVersion
    }
}

public struct ExposureConcentrationBinding: Codable, Hashable, Sendable {
    public let id: String
    public let segmentId: String
    public let pollutant: Pollutant
    public let recordReference: ConcentrationRecordReference
    public let sourceEnvironment: TravelEnvironment
    public let sourceStationId: String?
    public let origin: ConcentrationBindingOrigin
    public let valueUgPerM3: Double?
    public let appliedStartedAt: Date?
    public let appliedEndedAt: Date?
    public let semanticValidationStatus: ConcentrationSemanticValidationStatus
    public let exposureEligible: Bool
    public let sourceQualityStatus: ConcentrationSourceQualityStatus
    public let sourceQualityReason: String?

    public init(
        id: String,
        segmentId: String,
        pollutant: Pollutant,
        recordReference: ConcentrationRecordReference,
        sourceEnvironment: TravelEnvironment,
        sourceStationId: String?,
        origin: ConcentrationBindingOrigin,
        valueUgPerM3: Double?,
        appliedStartedAt: Date?,
        appliedEndedAt: Date?,
        semanticValidationStatus: ConcentrationSemanticValidationStatus,
        exposureEligible: Bool,
        sourceQualityStatus: ConcentrationSourceQualityStatus,
        sourceQualityReason: String?
    ) {
        self.id = id
        self.segmentId = segmentId
        self.pollutant = pollutant
        self.recordReference = recordReference
        self.sourceEnvironment = sourceEnvironment
        self.sourceStationId = sourceStationId
        self.origin = origin
        self.valueUgPerM3 = valueUgPerM3
        self.appliedStartedAt = appliedStartedAt
        self.appliedEndedAt = appliedEndedAt
        self.semanticValidationStatus = semanticValidationStatus
        self.exposureEligible = exposureEligible
        self.sourceQualityStatus = sourceQualityStatus
        self.sourceQualityReason = sourceQualityReason
    }
}

public struct ExposureVentilationBinding: Codable, Hashable, Sendable {
    public let id: String
    public let segmentId: String
    public let startedAt: Date
    public let endedAt: Date
    public let ageYears: Double?
    public let intensityClass: EPAIntensityClass?
    public let intensityBasis: EPAIntensityBasis?

    public init(
        id: String,
        segmentId: String,
        startedAt: Date,
        endedAt: Date,
        ageYears: Double?,
        intensityClass: EPAIntensityClass?,
        intensityBasis: EPAIntensityBasis?
    ) {
        self.id = id
        self.segmentId = segmentId
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.ageYears = ageYears
        self.intensityClass = intensityClass
        self.intensityBasis = intensityBasis
    }
}

public enum ExposureAlignmentReason: String, CaseIterable, Codable, Hashable, Sendable {
    case segmentUnconfirmed = "segment_unconfirmed"
    case environmentUnknown = "environment_unknown"
    case activityUnknown = "activity_unknown"
    case stationMissing = "station_missing"
    case stationMismatch = "station_mismatch"
    case sourceEnvironmentMismatch = "source_environment_mismatch"
    case publicObservationValidationPending = "public_observation_validation_pending"
    case semanticValidationPending = "semantic_validation_pending"
    case exposureEligibilityPending = "exposure_eligibility_pending"
    case sourceQualityMissing = "source_quality_missing"
    case sourceQualityInvalid = "source_quality_invalid"
    case sourceQualityFlagged = "source_quality_flagged"
    case concentrationIntervalMissing = "concentration_interval_missing"
    case concentrationValueMissing = "concentration_value_missing"
    case outsideApplicableScope = "outside_applicable_scope"
    case concentrationDataMissing = "concentration_data_missing"
    case ventilationIntervalMissing = "ventilation_interval_missing"
    case ventilationScenarioInputMissing = "ventilation_scenario_input_missing"
    case ventilationAgeOutOfScope = "ventilation_age_out_of_scope"
}

public struct AlignedPollutantBindingAudit: Codable, Hashable, Sendable {
    public let pollutant: Pollutant
    public let bindingId: String?
    public let recordReference: ConcentrationRecordReference?
    public let concentration: Concentration?
    public let reasons: [ExposureAlignmentReason]

    public init(
        pollutant: Pollutant,
        bindingId: String?,
        recordReference: ConcentrationRecordReference?,
        concentration: Concentration?,
        reasons: [ExposureAlignmentReason]
    ) {
        self.pollutant = pollutant
        self.bindingId = bindingId
        self.recordReference = recordReference
        self.concentration = concentration
        self.reasons = reasons
    }
}

public struct AlignedVentilationBindingAudit: Codable, Hashable, Sendable {
    public let bindingId: String?
    public let bindingResult: VentilationBindingResult?
    public let reasons: [ExposureAlignmentReason]

    public init(
        bindingId: String?,
        bindingResult: VentilationBindingResult?,
        reasons: [ExposureAlignmentReason]
    ) {
        self.bindingId = bindingId
        self.bindingResult = bindingResult
        self.reasons = reasons
    }
}

public struct ExposureSliceBindingAudit: Codable, Hashable, Sendable {
    public let sliceId: String
    public let segmentId: String?
    public let pm25: AlignedPollutantBindingAudit
    public let pm10: AlignedPollutantBindingAudit
    public let ventilation: AlignedVentilationBindingAudit

    public init(
        sliceId: String,
        segmentId: String?,
        pm25: AlignedPollutantBindingAudit,
        pm10: AlignedPollutantBindingAudit,
        ventilation: AlignedVentilationBindingAudit
    ) {
        self.sliceId = sliceId
        self.segmentId = segmentId
        self.pm25 = pm25
        self.pm10 = pm10
        self.ventilation = ventilation
    }
}

public struct ConcentrationBindingAudit: Codable, Hashable, Sendable {
    public let bindingId: String
    public let segmentId: String
    public let pollutant: Pollutant
    public let origin: ConcentrationBindingOrigin
    public let recordReference: ConcentrationRecordReference
    public let valueUgPerM3: Double?
    public let sourceQualityStatus: ConcentrationSourceQualityStatus
    public let sourceQualityReason: String?
    public let appliedStartedAt: Date?
    public let appliedEndedAt: Date?
    public let selectedSliceIds: [String]
    public let reasons: [ExposureAlignmentReason]

    public init(
        bindingId: String,
        segmentId: String,
        pollutant: Pollutant,
        origin: ConcentrationBindingOrigin,
        recordReference: ConcentrationRecordReference,
        valueUgPerM3: Double?,
        sourceQualityStatus: ConcentrationSourceQualityStatus,
        sourceQualityReason: String?,
        appliedStartedAt: Date?,
        appliedEndedAt: Date?,
        selectedSliceIds: [String],
        reasons: [ExposureAlignmentReason]
    ) {
        self.bindingId = bindingId
        self.segmentId = segmentId
        self.pollutant = pollutant
        self.origin = origin
        self.recordReference = recordReference
        self.valueUgPerM3 = valueUgPerM3
        self.sourceQualityStatus = sourceQualityStatus
        self.sourceQualityReason = sourceQualityReason
        self.appliedStartedAt = appliedStartedAt
        self.appliedEndedAt = appliedEndedAt
        self.selectedSliceIds = selectedSliceIds
        self.reasons = reasons
    }
}

public struct VentilationBindingAudit: Codable, Hashable, Sendable {
    public let bindingId: String
    public let segmentId: String
    public let startedAt: Date
    public let endedAt: Date
    public let bindingResult: VentilationBindingResult
    public let selectedSliceIds: [String]
    public let reasons: [ExposureAlignmentReason]

    public init(
        bindingId: String,
        segmentId: String,
        startedAt: Date,
        endedAt: Date,
        bindingResult: VentilationBindingResult,
        selectedSliceIds: [String],
        reasons: [ExposureAlignmentReason]
    ) {
        self.bindingId = bindingId
        self.segmentId = segmentId
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.bindingResult = bindingResult
        self.selectedSliceIds = selectedSliceIds
        self.reasons = reasons
    }
}

public struct ExposureAlignmentResult: Codable, Hashable, Sendable {
    public let alignmentMethodId: String
    public let alignmentVersion: String
    public let concentrationPolicy: String
    public let exposureInput: ExposureInput
    public let sliceBindings: [ExposureSliceBindingAudit]
    public let concentrationBindings: [ConcentrationBindingAudit]
    public let ventilationBindings: [VentilationBindingAudit]

    public init(
        alignmentMethodId: String,
        alignmentVersion: String,
        concentrationPolicy: String,
        exposureInput: ExposureInput,
        sliceBindings: [ExposureSliceBindingAudit],
        concentrationBindings: [ConcentrationBindingAudit],
        ventilationBindings: [VentilationBindingAudit]
    ) {
        self.alignmentMethodId = alignmentMethodId
        self.alignmentVersion = alignmentVersion
        self.concentrationPolicy = concentrationPolicy
        self.exposureInput = exposureInput
        self.sliceBindings = sliceBindings
        self.concentrationBindings = concentrationBindings
        self.ventilationBindings = ventilationBindings
    }
}

public enum ExposureAlignmentError: Error, Equatable, Sendable {
    case emptyInputId
    case emptyTripId
    case emptyTimeZone
    case unsupportedTimeZone(String)
    case invalidTripRange
    case tooManySegments
    case tooManyConcentrationBindings
    case tooManyVentilationBindings
    case emptySegmentId
    case invalidSegmentRange(String)
    case invalidStationId(String)
    case conflictingSegmentId(String)
    case overlappingSegments(firstId: String, secondId: String)
    case emptyConcentrationBindingId
    case conflictingConcentrationBindingId(String)
    case unknownSegmentReference(bindingId: String, segmentId: String)
    case invalidConcentrationReference(String)
    case invalidConcentrationRevision(String)
    case invalidConcentrationInterval(String)
    case invalidConcentrationValue(String)
    case invalidSourceQualityReason(String)
    case syntheticConcentrationRequiresSyntheticInput(String)
    case overlappingConcentrationBindings(firstId: String, secondId: String)
    case emptyVentilationBindingId
    case conflictingVentilationBindingId(String)
    case invalidVentilationInterval(String)
    case invalidVentilationScenario(String)
    case overlappingVentilationBindings(firstId: String, secondId: String)
}
