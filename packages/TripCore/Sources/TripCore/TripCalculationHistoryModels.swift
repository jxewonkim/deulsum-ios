import Foundation

public enum TripCalculationKind: String, Codable, Hashable, Sendable {
    case outdoorStationScenario = "outdoor_station_scenario"
}

public enum TripCalculationArchiveFormat: String, Codable, Hashable, Sendable {
    case outdoorStationArchiveV1 = "outdoor_station_archive_v1"
}

public struct TripCalculationContext: Codable, Hashable, Sendable {
    public let tripId: String
    public let generation: String
    public let deletionEpoch: Int

    public init(tripId: String, generation: String, deletionEpoch: Int) {
        self.tripId = tripId
        self.generation = generation
        self.deletionEpoch = deletionEpoch
    }
}

public struct TripCalculationHistoryHeader: Codable, Hashable, Identifiable, Sendable {
    public var id: String { inputId }

    public let inputId: String
    public let tripId: String
    public let kind: String
    public let policyVersion: String
    public let modelVersion: String
    public let archiveFormat: String
    public let tripRevision: Int
    public let segmentRevision: Int
    public let tripStartedAt: Date
    public let tripEndedAt: Date
    public let timeZone: String
    public let captureOrigin: CaptureOrigin
    public let isSynthetic: Bool
    public let createdAt: Date
    public let payloadByteCount: Int
    public let payloadDigest: String

    public init(
        inputId: String,
        tripId: String,
        kind: String,
        policyVersion: String,
        modelVersion: String,
        archiveFormat: String,
        tripRevision: Int,
        segmentRevision: Int,
        tripStartedAt: Date,
        tripEndedAt: Date,
        timeZone: String,
        captureOrigin: CaptureOrigin,
        isSynthetic: Bool,
        createdAt: Date,
        payloadByteCount: Int,
        payloadDigest: String
    ) {
        self.inputId = inputId
        self.tripId = tripId
        self.kind = kind
        self.policyVersion = policyVersion
        self.modelVersion = modelVersion
        self.archiveFormat = archiveFormat
        self.tripRevision = tripRevision
        self.segmentRevision = segmentRevision
        self.tripStartedAt = tripStartedAt
        self.tripEndedAt = tripEndedAt
        self.timeZone = timeZone
        self.captureOrigin = captureOrigin
        self.isSynthetic = isSynthetic
        self.createdAt = createdAt
        self.payloadByteCount = payloadByteCount
        self.payloadDigest = payloadDigest
    }
}

public struct TripCalculationHistoryRecord: Codable, Hashable, Sendable {
    public let header: TripCalculationHistoryHeader
    public let archive: Data

    public init(header: TripCalculationHistoryHeader, archive: Data) {
        self.header = header
        self.archive = archive
    }
}

public struct TripCalculationHistorySnapshot: Codable, Hashable, Sendable {
    public let trip: TripRecord
    public let segmentRevision: Int
    public let context: TripCalculationContext
    public let histories: [TripCalculationHistoryHeader]

    public init(
        trip: TripRecord,
        segmentRevision: Int,
        context: TripCalculationContext,
        histories: [TripCalculationHistoryHeader]
    ) {
        self.trip = trip
        self.segmentRevision = segmentRevision
        self.context = context
        self.histories = histories
    }
}

public struct SaveTripCalculationCommand: Hashable, Sendable {
    public let tripId: String
    public let inputId: String
    public let kind: TripCalculationKind
    public let policyVersion: String
    public let modelVersion: String
    public let archiveFormat: TripCalculationArchiveFormat
    public let expectedGeneration: String
    public let expectedDeletionEpoch: Int
    public let expectedTripRevision: Int
    public let expectedSegmentRevision: Int
    public let expectedTripStartedAt: Date
    public let expectedTripEndedAt: Date
    public let expectedTimeZone: String
    public let expectedCaptureOrigin: CaptureOrigin
    public let isSynthetic: Bool
    public let createdAt: Date
    public let archive: Data

    public init(
        tripId: String,
        inputId: String,
        kind: TripCalculationKind,
        policyVersion: String,
        modelVersion: String,
        archiveFormat: TripCalculationArchiveFormat,
        expectedGeneration: String,
        expectedDeletionEpoch: Int,
        expectedTripRevision: Int,
        expectedSegmentRevision: Int,
        expectedTripStartedAt: Date,
        expectedTripEndedAt: Date,
        expectedTimeZone: String,
        expectedCaptureOrigin: CaptureOrigin,
        isSynthetic: Bool,
        createdAt: Date,
        archive: Data
    ) {
        self.tripId = tripId
        self.inputId = inputId
        self.kind = kind
        self.policyVersion = policyVersion
        self.modelVersion = modelVersion
        self.archiveFormat = archiveFormat
        self.expectedGeneration = expectedGeneration
        self.expectedDeletionEpoch = expectedDeletionEpoch
        self.expectedTripRevision = expectedTripRevision
        self.expectedSegmentRevision = expectedSegmentRevision
        self.expectedTripStartedAt = expectedTripStartedAt
        self.expectedTripEndedAt = expectedTripEndedAt
        self.expectedTimeZone = expectedTimeZone
        self.expectedCaptureOrigin = expectedCaptureOrigin
        self.isSynthetic = isSynthetic
        self.createdAt = createdAt
        self.archive = archive
    }
}

public struct DeleteTripCalculationCommand: Hashable, Sendable {
    public let tripId: String
    public let inputId: String
    public let expectedGeneration: String
    public let expectedDeletionEpoch: Int

    public init(
        tripId: String,
        inputId: String,
        expectedGeneration: String,
        expectedDeletionEpoch: Int
    ) {
        self.tripId = tripId
        self.inputId = inputId
        self.expectedGeneration = expectedGeneration
        self.expectedDeletionEpoch = expectedDeletionEpoch
    }
}

public struct DeleteTripCalculationResult: Codable, Hashable, Sendable {
    public let deletionEpoch: Int
    public let didDelete: Bool

    public init(deletionEpoch: Int, didDelete: Bool) {
        self.deletionEpoch = deletionEpoch
        self.didDelete = didDelete
    }
}
