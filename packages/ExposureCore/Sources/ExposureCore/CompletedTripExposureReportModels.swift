import Foundation

public enum CompletedTripReportTripState: String, Codable, Hashable, Sendable {
    case recording
    case interrupted
    case completed
}

public struct CompletedTripReportSegment: Codable, Hashable, Sendable {
    public let id: String
    public let startedAt: Date
    public let endedAt: Date
    public let environment: TravelEnvironment
    public let activity: Activity

    public init(
        id: String,
        startedAt: Date,
        endedAt: Date,
        environment: TravelEnvironment,
        activity: Activity
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.environment = environment
        self.activity = activity
    }
}

public struct CompletedTripExposureReportRequest: Codable, Hashable, Sendable {
    public let trip: TripInput
    public let tripState: CompletedTripReportTripState
    public let tripRevision: Int
    public let segmentRevision: Int
    public let segments: [CompletedTripReportSegment]

    public init(
        trip: TripInput,
        tripState: CompletedTripReportTripState,
        tripRevision: Int,
        segmentRevision: Int,
        segments: [CompletedTripReportSegment]
    ) {
        self.trip = trip
        self.tripState = tripState
        self.tripRevision = tripRevision
        self.segmentRevision = segmentRevision
        self.segments = segments
    }
}

public struct CompletedTripReportInputReference: Codable, Hashable, Sendable {
    public let inputId: String
    public let tripId: String
    public let tripRevision: Int
    public let segmentRevision: Int

    public init(inputId: String, tripId: String, tripRevision: Int, segmentRevision: Int) {
        self.inputId = inputId
        self.tripId = tripId
        self.tripRevision = tripRevision
        self.segmentRevision = segmentRevision
    }
}

public enum CompletedTripReportIntervalSource: String, Codable, Hashable, Sendable {
    case userInput = "user_input"
    case unassigned
}

public enum CompletedTripReportConcentrationState: String, Codable, Hashable, Sendable {
    case notConnected = "not_connected"
}

public enum CompletedTripReportVentilationState: String, Codable, Hashable, Sendable {
    case notProvided = "not_provided"
}

public struct CompletedTripReportCoverage: Codable, Hashable, Sendable {
    public let totalSeconds: TimeInterval
    public let inputSeconds: TimeInterval
    public let knownEnvironmentSeconds: TimeInterval
    public let knownActivitySeconds: TimeInterval
    public let unassignedSeconds: TimeInterval

    public init(
        totalSeconds: TimeInterval,
        inputSeconds: TimeInterval,
        knownEnvironmentSeconds: TimeInterval,
        knownActivitySeconds: TimeInterval,
        unassignedSeconds: TimeInterval
    ) {
        self.totalSeconds = totalSeconds
        self.inputSeconds = inputSeconds
        self.knownEnvironmentSeconds = knownEnvironmentSeconds
        self.knownActivitySeconds = knownActivitySeconds
        self.unassignedSeconds = unassignedSeconds
    }
}

public struct CompletedTripReportInterval: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let sourceSliceId: String
    public let startedAt: Date
    public let endedAt: Date
    public let segmentId: String?
    public let source: CompletedTripReportIntervalSource
    public let environment: TravelEnvironment
    public let activity: Activity
    public let pm25Calculated: Bool
    public let pm10Calculated: Bool
    public let pm25Reasons: [ExposureAlignmentReason]
    public let pm10Reasons: [ExposureAlignmentReason]
    public let ventilationReasons: [ExposureAlignmentReason]

    public init(
        id: String,
        sourceSliceId: String,
        startedAt: Date,
        endedAt: Date,
        segmentId: String?,
        source: CompletedTripReportIntervalSource,
        environment: TravelEnvironment,
        activity: Activity,
        pm25Calculated: Bool,
        pm10Calculated: Bool,
        pm25Reasons: [ExposureAlignmentReason],
        pm10Reasons: [ExposureAlignmentReason],
        ventilationReasons: [ExposureAlignmentReason]
    ) {
        self.id = id
        self.sourceSliceId = sourceSliceId
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.segmentId = segmentId
        self.source = source
        self.environment = environment
        self.activity = activity
        self.pm25Calculated = pm25Calculated
        self.pm10Calculated = pm10Calculated
        self.pm25Reasons = pm25Reasons
        self.pm10Reasons = pm10Reasons
        self.ventilationReasons = ventilationReasons
    }
}

public struct CompletedTripReportDay: Codable, Hashable, Identifiable, Sendable {
    public var id: String { date }
    public let date: String
    public let scopeStartedAt: Date
    public let scopeEndedAt: Date
    public let pollutants: PollutantResults
    public let intervals: [CompletedTripReportInterval]

    public init(
        date: String,
        scopeStartedAt: Date,
        scopeEndedAt: Date,
        pollutants: PollutantResults,
        intervals: [CompletedTripReportInterval]
    ) {
        self.date = date
        self.scopeStartedAt = scopeStartedAt
        self.scopeEndedAt = scopeEndedAt
        self.pollutants = pollutants
        self.intervals = intervals
    }
}

public struct CompletedTripExposureReport: Codable, Hashable, Sendable {
    public let policyVersion: String
    public let inputReference: CompletedTripReportInputReference
    public let concentrationState: CompletedTripReportConcentrationState
    public let ventilationState: CompletedTripReportVentilationState
    public let coverage: CompletedTripReportCoverage
    public let alignment: ExposureAlignmentResult
    public let calculation: ExposureResult
    public let intervals: [CompletedTripReportInterval]
    public let days: [CompletedTripReportDay]

    public init(
        policyVersion: String,
        inputReference: CompletedTripReportInputReference,
        concentrationState: CompletedTripReportConcentrationState,
        ventilationState: CompletedTripReportVentilationState,
        coverage: CompletedTripReportCoverage,
        alignment: ExposureAlignmentResult,
        calculation: ExposureResult,
        intervals: [CompletedTripReportInterval],
        days: [CompletedTripReportDay]
    ) {
        self.policyVersion = policyVersion
        self.inputReference = inputReference
        self.concentrationState = concentrationState
        self.ventilationState = ventilationState
        self.coverage = coverage
        self.alignment = alignment
        self.calculation = calculation
        self.intervals = intervals
        self.days = days
    }
}

public enum CompletedTripExposureReportError: Error, Equatable, Sendable {
    case tripNotCompleted
    case invalidTripRevision
    case invalidSegmentRevision
    case segmentOutsideTrip(String)
    case inconsistentAlignmentAudit
    case inconsistentDailyResult(String)
}
