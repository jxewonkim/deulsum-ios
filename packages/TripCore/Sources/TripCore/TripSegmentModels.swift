import Foundation

public enum TripSegmentEnvironment: String, Codable, CaseIterable, Hashable, Sendable {
    case outdoor
    case subwayPlatform = "subway_platform"
    case subwayCar = "subway_car"
    case unknown
}

public enum TripSegmentActivity: String, Codable, CaseIterable, Hashable, Sendable {
    case walking
    case running
    case resting
    case riding
    case unknown
}

public enum TripSegmentSource: String, Codable, Hashable, Sendable {
    case userConfirmed = "user_confirmed"
    case unknownComplement = "unknown_complement"
}

public struct TripSegmentInput: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let startedAt: Date
    public let endedAt: Date
    public let environment: TripSegmentEnvironment
    public let activity: TripSegmentActivity
    public let lineLabel: String?
    public let originStationLabel: String?
    public let destinationStationLabel: String?
    public let isTransfer: Bool

    public init(
        id: String,
        startedAt: Date,
        endedAt: Date,
        environment: TripSegmentEnvironment,
        activity: TripSegmentActivity,
        lineLabel: String? = nil,
        originStationLabel: String? = nil,
        destinationStationLabel: String? = nil,
        isTransfer: Bool = false
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.environment = environment
        self.activity = activity
        self.lineLabel = lineLabel
        self.originStationLabel = originStationLabel
        self.destinationStationLabel = destinationStationLabel
        self.isTransfer = isTransfer
    }
}

public struct TripSegmentRecord: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let startedAt: Date
    public let endedAt: Date
    public let environment: TripSegmentEnvironment
    public let activity: TripSegmentActivity
    public let lineLabel: String?
    public let originStationLabel: String?
    public let destinationStationLabel: String?
    public let isTransfer: Bool

    public init(
        id: String,
        startedAt: Date,
        endedAt: Date,
        environment: TripSegmentEnvironment,
        activity: TripSegmentActivity,
        lineLabel: String? = nil,
        originStationLabel: String? = nil,
        destinationStationLabel: String? = nil,
        isTransfer: Bool = false
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.environment = environment
        self.activity = activity
        self.lineLabel = lineLabel
        self.originStationLabel = originStationLabel
        self.destinationStationLabel = destinationStationLabel
        self.isTransfer = isTransfer
    }
}

public struct TripSegmentTimelineEntry: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let confirmedSegmentId: String?
    public let startedAt: Date
    public let endedAt: Date
    public let environment: TripSegmentEnvironment
    public let activity: TripSegmentActivity
    public let lineLabel: String?
    public let originStationLabel: String?
    public let destinationStationLabel: String?
    public let isTransfer: Bool
    public let source: TripSegmentSource

    public init(
        id: String,
        confirmedSegmentId: String?,
        startedAt: Date,
        endedAt: Date,
        environment: TripSegmentEnvironment,
        activity: TripSegmentActivity,
        lineLabel: String? = nil,
        originStationLabel: String? = nil,
        destinationStationLabel: String? = nil,
        isTransfer: Bool = false,
        source: TripSegmentSource
    ) {
        self.id = id
        self.confirmedSegmentId = confirmedSegmentId
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.environment = environment
        self.activity = activity
        self.lineLabel = lineLabel
        self.originStationLabel = originStationLabel
        self.destinationStationLabel = destinationStationLabel
        self.isTransfer = isTransfer
        self.source = source
    }
}

public struct TripSegmentSnapshot: Codable, Hashable, Sendable {
    public let tripId: String
    public let revision: Int
    public let tripRevision: Int
    public let tripStartedAt: Date
    public let tripEndedAt: Date
    public let editedAt: Date?
    public let segments: [TripSegmentRecord]
    public let timeline: [TripSegmentTimelineEntry]

    public init(
        tripId: String,
        revision: Int,
        tripRevision: Int,
        tripStartedAt: Date,
        tripEndedAt: Date,
        editedAt: Date?,
        segments: [TripSegmentRecord],
        timeline: [TripSegmentTimelineEntry]
    ) {
        self.tripId = tripId
        self.revision = revision
        self.tripRevision = tripRevision
        self.tripStartedAt = tripStartedAt
        self.tripEndedAt = tripEndedAt
        self.editedAt = editedAt
        self.segments = segments
        self.timeline = timeline
    }

    public var totalDuration: TimeInterval {
        tripEndedAt.timeIntervalSince(tripStartedAt)
    }

    public var userConfirmedDuration: TimeInterval {
        timeline.lazy
            .filter { $0.source == .userConfirmed }
            .reduce(0) { $0 + $1.endedAt.timeIntervalSince($1.startedAt) }
    }

    public var unassignedDuration: TimeInterval {
        timeline.lazy
            .filter { $0.source == .unknownComplement }
            .reduce(0) { $0 + $1.endedAt.timeIntervalSince($1.startedAt) }
    }

    public var knownEnvironmentDuration: TimeInterval {
        timeline.lazy
            .filter { $0.source == .userConfirmed && $0.environment != .unknown }
            .reduce(0) { $0 + $1.endedAt.timeIntervalSince($1.startedAt) }
    }

    public var knownActivityDuration: TimeInterval {
        timeline.lazy
            .filter { $0.source == .userConfirmed && $0.activity != .unknown }
            .reduce(0) { $0 + $1.endedAt.timeIntervalSince($1.startedAt) }
    }
}

public struct ReplaceTripSegmentsCommand: Hashable, Sendable {
    public let tripId: String
    public let operationId: String
    public let expectedSegmentRevision: Int
    public let editedAt: Date
    public let segments: [TripSegmentInput]

    public init(
        tripId: String,
        operationId: String,
        expectedSegmentRevision: Int,
        editedAt: Date,
        segments: [TripSegmentInput]
    ) {
        self.tripId = tripId
        self.operationId = operationId
        self.expectedSegmentRevision = expectedSegmentRevision
        self.editedAt = editedAt
        self.segments = segments
    }
}
