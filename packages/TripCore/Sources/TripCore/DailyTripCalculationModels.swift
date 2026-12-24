import Foundation

public struct DailyTripCalculationSelection: Codable, Hashable, Sendable {
    public let tripId: String
    public let generation: String
    public let deletionEpoch: Int
    public let inputId: String
    public let header: TripCalculationHistoryHeader

    public init(
        tripId: String,
        generation: String,
        deletionEpoch: Int,
        inputId: String,
        header: TripCalculationHistoryHeader
    ) {
        self.tripId = tripId
        self.generation = generation
        self.deletionEpoch = deletionEpoch
        self.inputId = inputId
        self.header = header
    }
}

public struct DailyTripCalculationSnapshotRequest: Codable, Hashable, Sendable {
    public let date: String
    public let captureOrigin: CaptureOrigin
    public let selections: [DailyTripCalculationSelection]

    public init(
        date: String,
        captureOrigin: CaptureOrigin,
        selections: [DailyTripCalculationSelection]
    ) {
        self.date = date
        self.captureOrigin = captureOrigin
        self.selections = selections
    }
}

public enum DailyTripCalculationSelectionStatus: String, Codable, Hashable, Sendable {
    case notSelected = "not_selected"
    case missing
    case identityChanged = "identity_changed"
    case unreadable
    case available
}

public struct DailyTripCalculationEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: String { trip.id }

    public let trip: TripRecord
    public let segmentRevision: Int
    public let context: TripCalculationContext
    public let histories: [TripCalculationHistoryHeader]
    public let requestedSelection: DailyTripCalculationSelection?
    public let selectionStatus: DailyTripCalculationSelectionStatus
    public let selectedRecord: TripCalculationHistoryRecord?

    public init(
        trip: TripRecord,
        segmentRevision: Int,
        context: TripCalculationContext,
        histories: [TripCalculationHistoryHeader],
        requestedSelection: DailyTripCalculationSelection?,
        selectionStatus: DailyTripCalculationSelectionStatus,
        selectedRecord: TripCalculationHistoryRecord?
    ) {
        self.trip = trip
        self.segmentRevision = segmentRevision
        self.context = context
        self.histories = histories
        self.requestedSelection = requestedSelection
        self.selectionStatus = selectionStatus
        self.selectedRecord = selectedRecord
    }
}

public struct DailyTripCalculationSnapshot: Codable, Hashable, Sendable {
    public let date: String
    public let startedAt: Date
    public let endedAt: Date
    public let captureOrigin: CaptureOrigin
    public let entries: [DailyTripCalculationEntry]
    public let orphanedSelections: [DailyTripCalculationSelection]

    public init(
        date: String,
        startedAt: Date,
        endedAt: Date,
        captureOrigin: CaptureOrigin,
        entries: [DailyTripCalculationEntry],
        orphanedSelections: [DailyTripCalculationSelection]
    ) {
        self.date = date
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.captureOrigin = captureOrigin
        self.entries = entries
        self.orphanedSelections = orphanedSelections
    }
}
