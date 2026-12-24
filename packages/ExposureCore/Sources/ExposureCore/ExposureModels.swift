import Foundation

public enum Pollutant: String, CaseIterable, Codable, Hashable, Sendable {
    case pm25
    case pm10
}

public enum TravelEnvironment: String, Codable, Hashable, Sendable {
    case outdoor
    case subwayPlatform = "subway_platform"
    case subwayCar = "subway_car"
    case unknown
}

public enum Activity: String, Codable, Hashable, Sendable {
    case walking
    case running
    case resting
    case riding
    case unknown
}

public enum ConcentrationStatus: String, Codable, Hashable, Sendable {
    case observationBased = "observation_based"
    case modeled
}

public enum VentilationMethod: String, Codable, Hashable, Sendable {
    case activityBaseline = "activity_baseline"
    case heartRateModel = "heart_rate_model"
}

public struct ExposureInput: Codable, Hashable, Sendable {
    public let schemaVersion: String
    public let id: String
    public let isSynthetic: Bool
    public let modelVersion: String
    public let trip: TripInput
    public let slices: [ExposureSlice]

    public init(
        schemaVersion: String,
        id: String,
        isSynthetic: Bool,
        modelVersion: String,
        trip: TripInput,
        slices: [ExposureSlice]
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.isSynthetic = isSynthetic
        self.modelVersion = modelVersion
        self.trip = trip
        self.slices = slices
    }
}

public struct TripInput: Codable, Hashable, Sendable {
    public let id: String
    public let startedAt: Date
    public let endedAt: Date
    public let timeZone: String

    public init(id: String, startedAt: Date, endedAt: Date, timeZone: String) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.timeZone = timeZone
    }
}

public struct ExposureSlice: Codable, Hashable, Sendable {
    public let id: String
    public let startedAt: Date
    public let endedAt: Date
    public let environment: TravelEnvironment
    public let activity: Activity
    public let concentrations: Concentrations
    public let ventilation: Ventilation?

    public init(
        id: String,
        startedAt: Date,
        endedAt: Date,
        environment: TravelEnvironment,
        activity: Activity,
        concentrations: Concentrations,
        ventilation: Ventilation?
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.environment = environment
        self.activity = activity
        self.concentrations = concentrations
        self.ventilation = ventilation
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case startedAt
        case endedAt
        case environment
        case activity
        case concentrations
        case ventilation
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(endedAt, forKey: .endedAt)
        try container.encode(environment, forKey: .environment)
        try container.encode(activity, forKey: .activity)
        try container.encode(concentrations, forKey: .concentrations)
        if let ventilation {
            try container.encode(ventilation, forKey: .ventilation)
        } else {
            try container.encodeNil(forKey: .ventilation)
        }
    }
}

public struct Concentrations: Codable, Hashable, Sendable {
    public let pm25: Concentration?
    public let pm10: Concentration?

    public init(pm25: Concentration?, pm10: Concentration?) {
        self.pm25 = pm25
        self.pm10 = pm10
    }

    public subscript(_ pollutant: Pollutant) -> Concentration? {
        switch pollutant {
        case .pm25: pm25
        case .pm10: pm10
        }
    }

    private enum CodingKeys: String, CodingKey {
        case pm25
        case pm10
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let pm25 {
            try container.encode(pm25, forKey: .pm25)
        } else {
            try container.encodeNil(forKey: .pm25)
        }
        if let pm10 {
            try container.encode(pm10, forKey: .pm10)
        } else {
            try container.encodeNil(forKey: .pm10)
        }
    }
}

public struct Concentration: Codable, Hashable, Sendable {
    public let valueUgPerM3: Double
    public let status: ConcentrationStatus
    public let sourceId: String
    public let sourceVersion: String

    public init(
        valueUgPerM3: Double,
        status: ConcentrationStatus,
        sourceId: String,
        sourceVersion: String
    ) {
        self.valueUgPerM3 = valueUgPerM3
        self.status = status
        self.sourceId = sourceId
        self.sourceVersion = sourceVersion
    }
}

public struct Ventilation: Codable, Hashable, Sendable {
    public let litersPerMinute: Double
    public let method: VentilationMethod
    public let modelVersion: String
    public let sourceId: String

    public init(
        litersPerMinute: Double,
        method: VentilationMethod,
        modelVersion: String,
        sourceId: String
    ) {
        self.litersPerMinute = litersPerMinute
        self.method = method
        self.modelVersion = modelVersion
        self.sourceId = sourceId
    }
}

public struct CalculationRange: Codable, Hashable, Sendable {
    public let startedAt: Date
    public let endedAt: Date

    public init(startedAt: Date, endedAt: Date) {
        self.startedAt = startedAt
        self.endedAt = endedAt
    }
}

public enum ExposureCoverage: String, Codable, Hashable, Sendable {
    case full
    case partial
    case none
}

public struct ExposureResult: Codable, Hashable, Sendable {
    public let inputId: String
    public let tripId: String
    public let schemaVersion: String
    public let modelVersion: String
    public let engineVersion: String
    public let isSynthetic: Bool
    public let scopeStartedAt: Date
    public let scopeEndedAt: Date
    public let pollutants: PollutantResults
    public let sliceContributions: [SliceContribution]
    public let daily: [DailyExposureResult]

    public init(
        inputId: String,
        tripId: String,
        schemaVersion: String,
        modelVersion: String,
        engineVersion: String,
        isSynthetic: Bool,
        scopeStartedAt: Date,
        scopeEndedAt: Date,
        pollutants: PollutantResults,
        sliceContributions: [SliceContribution],
        daily: [DailyExposureResult]
    ) {
        self.inputId = inputId
        self.tripId = tripId
        self.schemaVersion = schemaVersion
        self.modelVersion = modelVersion
        self.engineVersion = engineVersion
        self.isSynthetic = isSynthetic
        self.scopeStartedAt = scopeStartedAt
        self.scopeEndedAt = scopeEndedAt
        self.pollutants = pollutants
        self.sliceContributions = sliceContributions
        self.daily = daily
    }
}

public struct PollutantResults: Codable, Hashable, Sendable {
    public let pm25: PollutantExposure
    public let pm10: PollutantExposure

    public init(pm25: PollutantExposure, pm10: PollutantExposure) {
        self.pm25 = pm25
        self.pm10 = pm10
    }

    public subscript(_ pollutant: Pollutant) -> PollutantExposure {
        switch pollutant {
        case .pm25: pm25
        case .pm10: pm10
        }
    }
}

public struct PollutantExposure: Codable, Hashable, Sendable {
    public let doseUg: Double?
    public let scopeSeconds: TimeInterval
    public let calculatedSeconds: TimeInterval
    public let modeledConcentrationSeconds: TimeInterval
    public let coverage: ExposureCoverage
    public let sourceReferences: [ConcentrationSourceReference]

    public init(
        doseUg: Double?,
        scopeSeconds: TimeInterval,
        calculatedSeconds: TimeInterval,
        modeledConcentrationSeconds: TimeInterval,
        coverage: ExposureCoverage,
        sourceReferences: [ConcentrationSourceReference]
    ) {
        self.doseUg = doseUg
        self.scopeSeconds = scopeSeconds
        self.calculatedSeconds = calculatedSeconds
        self.modeledConcentrationSeconds = modeledConcentrationSeconds
        self.coverage = coverage
        self.sourceReferences = sourceReferences
    }

    private enum CodingKeys: String, CodingKey {
        case doseUg
        case scopeSeconds
        case calculatedSeconds
        case modeledConcentrationSeconds
        case coverage
        case sourceReferences
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let doseUg {
            try container.encode(doseUg, forKey: .doseUg)
        } else {
            try container.encodeNil(forKey: .doseUg)
        }
        try container.encode(scopeSeconds, forKey: .scopeSeconds)
        try container.encode(calculatedSeconds, forKey: .calculatedSeconds)
        try container.encode(modeledConcentrationSeconds, forKey: .modeledConcentrationSeconds)
        try container.encode(coverage, forKey: .coverage)
        try container.encode(sourceReferences, forKey: .sourceReferences)
    }
}

public struct ConcentrationSourceReference: Codable, Hashable, Sendable {
    public let sourceId: String
    public let sourceVersion: String
    public let status: ConcentrationStatus

    public init(sourceId: String, sourceVersion: String, status: ConcentrationStatus) {
        self.sourceId = sourceId
        self.sourceVersion = sourceVersion
        self.status = status
    }
}

public struct SliceContribution: Codable, Hashable, Sendable {
    public let sliceId: String
    public let startedAt: Date
    public let endedAt: Date
    public let pm25DoseUg: Double?
    public let pm10DoseUg: Double?

    public init(
        sliceId: String,
        startedAt: Date,
        endedAt: Date,
        pm25DoseUg: Double?,
        pm10DoseUg: Double?
    ) {
        self.sliceId = sliceId
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.pm25DoseUg = pm25DoseUg
        self.pm10DoseUg = pm10DoseUg
    }

    private enum CodingKeys: String, CodingKey {
        case sliceId
        case startedAt
        case endedAt
        case pm25DoseUg
        case pm10DoseUg
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sliceId, forKey: .sliceId)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(endedAt, forKey: .endedAt)
        if let pm25DoseUg {
            try container.encode(pm25DoseUg, forKey: .pm25DoseUg)
        } else {
            try container.encodeNil(forKey: .pm25DoseUg)
        }
        if let pm10DoseUg {
            try container.encode(pm10DoseUg, forKey: .pm10DoseUg)
        } else {
            try container.encodeNil(forKey: .pm10DoseUg)
        }
    }
}

public struct DailyExposureResult: Codable, Hashable, Sendable {
    public let date: String
    public let pollutants: PollutantResults

    public init(date: String, pollutants: PollutantResults) {
        self.date = date
        self.pollutants = pollutants
    }
}
