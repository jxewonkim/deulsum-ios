import Foundation

public enum EPAIntensityClass: String, CaseIterable, Codable, Hashable, Sendable {
    case sedentaryPassive = "sedentary_passive"
    case light
    case moderate
    case high
}

public enum EPAIntensityBasis: String, CaseIterable, Codable, Hashable, Sendable {
    case explicitSelection = "explicit_selection"
    case scenarioAssumption = "scenario_assumption"
}

public enum VentilationBindingStatus: String, Codable, Hashable, Sendable {
    case activityBaseline = "activity_baseline"
    case unavailable
}

public enum VentilationUnavailableReason: String, Codable, Hashable, Sendable {
    case ageMissing = "age_missing"
    case ageOutOfScope = "age_out_of_scope"
    case intensityMissing = "intensity_missing"
    case basisMissing = "basis_missing"
}

public enum VentilationScenarioValidationError: Error, Equatable, Sendable {
    case invalidAge
}

extension VentilationScenarioValidationError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidAge:
            "시나리오 연령은 유한한 0 이상의 값이어야 합니다."
        }
    }
}

public struct EPAAgeBand: Codable, Hashable, Sendable {
    public let id: String
    public let lowerBoundYears: Double
    public let upperBoundYears: Double?

    public init(id: String, lowerBoundYears: Double, upperBoundYears: Double?) {
        self.id = id
        self.lowerBoundYears = lowerBoundYears
        self.upperBoundYears = upperBoundYears
    }
}

public struct VentilationProvenance: Codable, Hashable, Sendable {
    public let modelId: String
    public let modelVersion: String
    public let sourceId: String
    public let sourceVersion: String
    public let sourceTitle: String
    public let sourceURL: String
    public let table: String
    public let population: String
    public let statistic: String
    public let originalUnit: String
    public let outputUnit: String
    public let unitConversionMultiplier: Double
    public let ageBand: EPAAgeBand?
    public let intensityClass: EPAIntensityClass?
    public let intensityBasis: EPAIntensityBasis?

    public init(
        modelId: String,
        modelVersion: String,
        sourceId: String,
        sourceVersion: String,
        sourceTitle: String,
        sourceURL: String,
        table: String,
        population: String,
        statistic: String,
        originalUnit: String,
        outputUnit: String,
        unitConversionMultiplier: Double,
        ageBand: EPAAgeBand?,
        intensityClass: EPAIntensityClass?,
        intensityBasis: EPAIntensityBasis?
    ) {
        self.modelId = modelId
        self.modelVersion = modelVersion
        self.sourceId = sourceId
        self.sourceVersion = sourceVersion
        self.sourceTitle = sourceTitle
        self.sourceURL = sourceURL
        self.table = table
        self.population = population
        self.statistic = statistic
        self.originalUnit = originalUnit
        self.outputUnit = outputUnit
        self.unitConversionMultiplier = unitConversionMultiplier
        self.ageBand = ageBand
        self.intensityClass = intensityClass
        self.intensityBasis = intensityBasis
    }
}

public struct VentilationBindingResult: Codable, Hashable, Sendable {
    public let status: VentilationBindingStatus
    public let ventilation: Ventilation?
    public let unavailableReason: VentilationUnavailableReason?
    public let provenance: VentilationProvenance

    public init(
        status: VentilationBindingStatus,
        ventilation: Ventilation?,
        unavailableReason: VentilationUnavailableReason?,
        provenance: VentilationProvenance
    ) {
        self.status = status
        self.ventilation = ventilation
        self.unavailableReason = unavailableReason
        self.provenance = provenance
    }
}
