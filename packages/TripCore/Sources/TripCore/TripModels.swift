import Foundation

public enum TripState: String, Codable, Hashable, Sendable {
    case recording
    case interrupted
    case completed
}

public enum RecordingMode: String, Codable, Hashable, Sendable {
    case gps
    case manual
}

public enum CaptureOrigin: String, Codable, Hashable, Sendable {
    case device
    case simulator
    case uiTest = "ui_test"
}

public enum LocationSource: String, Codable, Hashable, Sendable {
    case coreLocationDevice = "core_location_device"
    case coreLocationSimulator = "core_location_simulator"
    case uiTest = "ui_test"
    case unknown
}

public enum SessionEventKind: String, Codable, Hashable, Sendable {
    case started
    case checkpoint
    case recordingModeChanged = "recording_mode_changed"
    case locationUnavailable = "location_unavailable"
    case interruption
    case resumed
    case completed
}

public enum SessionEventReason: String, Codable, Hashable, Sendable {
    case userStarted = "user_started"
    case recorderHeartbeat = "recorder_heartbeat"
    case authorizationWaiting = "authorization_waiting"
    case authorizationGranted = "authorization_granted"
    case authorizationDenied = "authorization_denied"
    case authorizationRestricted = "authorization_restricted"
    case locationServicesDisabled = "location_services_disabled"
    case locationFailure = "location_failure"
    case storageFailure = "storage_failure"
    case deleteFailure = "delete_failure"
    case osPaused = "os_paused"
    case osResumed = "os_resumed"
    case processRelaunch = "process_relaunch"
    case awaitingUserResume = "awaiting_user_resume"
    case userResumed = "user_resumed"
    case userCompleted = "user_completed"
    case rejectedInvalidCoordinate = "rejected_invalid_coordinate"
    case rejectedInvalidAccuracy = "rejected_invalid_accuracy"
    case rejectedCachedObservation = "rejected_cached_observation"
    case rejectedFutureObservation = "rejected_future_observation"
}

public struct TripRecord: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let startedAt: Date
    public let endedAt: Date?
    public let state: TripState
    public let timeZone: String
    public let revision: Int
    public let recordingMode: RecordingMode
    public let lastCheckpointAt: Date
    public let captureOrigin: CaptureOrigin

    public init(
        id: String,
        startedAt: Date,
        endedAt: Date?,
        state: TripState,
        timeZone: String,
        revision: Int,
        recordingMode: RecordingMode,
        lastCheckpointAt: Date,
        captureOrigin: CaptureOrigin
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.state = state
        self.timeZone = timeZone
        self.revision = revision
        self.recordingMode = recordingMode
        self.lastCheckpointAt = lastCheckpointAt
        self.captureOrigin = captureOrigin
    }
}

public struct LocationSampleRecord: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let tripId: String
    public let observedAt: Date
    public let receivedAt: Date
    public let latitude: Double
    public let longitude: Double
    public let horizontalAccuracy: Double
    public let source: LocationSource

    public init(
        id: String,
        tripId: String,
        observedAt: Date,
        receivedAt: Date,
        latitude: Double,
        longitude: Double,
        horizontalAccuracy: Double,
        source: LocationSource
    ) {
        self.id = id
        self.tripId = tripId
        self.observedAt = observedAt
        self.receivedAt = receivedAt
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.source = source
    }
}

public struct SessionEventRecord: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let tripId: String
    public let occurredAt: Date
    public let kind: SessionEventKind
    public let reason: SessionEventReason
    public let gapStartedAt: Date?
    public let gapEndedAt: Date?
    public let rejectedSampleCount: Int?
    public let targetRecordingMode: RecordingMode?

    public init(
        id: String,
        tripId: String,
        occurredAt: Date,
        kind: SessionEventKind,
        reason: SessionEventReason,
        gapStartedAt: Date? = nil,
        gapEndedAt: Date? = nil,
        rejectedSampleCount: Int? = nil,
        targetRecordingMode: RecordingMode? = nil
    ) {
        self.id = id
        self.tripId = tripId
        self.occurredAt = occurredAt
        self.kind = kind
        self.reason = reason
        self.gapStartedAt = gapStartedAt
        self.gapEndedAt = gapEndedAt
        self.rejectedSampleCount = rejectedSampleCount
        self.targetRecordingMode = targetRecordingMode
    }
}

public struct TripDetails: Codable, Hashable, Sendable {
    public let trip: TripRecord
    public let locationSamples: [LocationSampleRecord]
    public let sessionEvents: [SessionEventRecord]

    public init(
        trip: TripRecord,
        locationSamples: [LocationSampleRecord],
        sessionEvents: [SessionEventRecord]
    ) {
        self.trip = trip
        self.locationSamples = locationSamples
        self.sessionEvents = sessionEvents
    }
}

public struct StartTripCommand: Hashable, Sendable {
    public let id: String
    public let startedAt: Date
    public let recordingMode: RecordingMode
    public let captureOrigin: CaptureOrigin
    public let eventId: String

    public init(
        id: String,
        startedAt: Date,
        recordingMode: RecordingMode,
        captureOrigin: CaptureOrigin,
        eventId: String
    ) {
        self.id = id
        self.startedAt = startedAt
        self.recordingMode = recordingMode
        self.captureOrigin = captureOrigin
        self.eventId = eventId
    }
}

public struct LocationSampleInput: Hashable, Sendable {
    public let id: String
    public let observedAt: Date
    public let receivedAt: Date
    public let latitude: Double
    public let longitude: Double
    public let horizontalAccuracy: Double
    public let source: LocationSource

    public init(
        id: String,
        observedAt: Date,
        receivedAt: Date,
        latitude: Double,
        longitude: Double,
        horizontalAccuracy: Double,
        source: LocationSource
    ) {
        self.id = id
        self.observedAt = observedAt
        self.receivedAt = receivedAt
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.source = source
    }
}

public struct SessionEventInput: Hashable, Sendable {
    public let id: String
    public let occurredAt: Date
    public let kind: SessionEventKind
    public let reason: SessionEventReason
    public let gapStartedAt: Date?
    public let gapEndedAt: Date?
    public let rejectedSampleCount: Int?
    public let targetRecordingMode: RecordingMode?

    public init(
        id: String,
        occurredAt: Date,
        kind: SessionEventKind,
        reason: SessionEventReason,
        gapStartedAt: Date? = nil,
        gapEndedAt: Date? = nil,
        rejectedSampleCount: Int? = nil,
        targetRecordingMode: RecordingMode? = nil
    ) {
        self.id = id
        self.occurredAt = occurredAt
        self.kind = kind
        self.reason = reason
        self.gapStartedAt = gapStartedAt
        self.gapEndedAt = gapEndedAt
        self.rejectedSampleCount = rejectedSampleCount
        self.targetRecordingMode = targetRecordingMode
    }
}

public struct LocationAppendResult: Hashable, Sendable {
    public let insertedCount: Int
    public let duplicateCount: Int
    public let rejectedCount: Int

    public init(insertedCount: Int, duplicateCount: Int, rejectedCount: Int) {
        self.insertedCount = insertedCount
        self.duplicateCount = duplicateCount
        self.rejectedCount = rejectedCount
    }
}

public struct RecoveryResult: Hashable, Sendable {
    public let trip: TripRecord
    public let recoveryGap: SessionEventRecord?

    public init(trip: TripRecord, recoveryGap: SessionEventRecord?) {
        self.trip = trip
        self.recoveryGap = recoveryGap
    }
}

public struct DeleteTripCommand: Hashable, Sendable {
    public let tripId: String
    public let expectedGeneration: String

    public init(tripId: String, expectedGeneration: String) {
        self.tripId = tripId
        self.expectedGeneration = expectedGeneration
    }
}

public struct StoreCounts: Hashable, Sendable {
    public let trips: Int
    public let locationSamples: Int
    public let sessionEvents: Int
    public let segmentRevisions: Int
    public let segmentAnnotations: Int
    public let routeTemplates: Int
    public let routeTemplateSegments: Int
    public let routeTemplateOperations: Int
    public let routeTemplateTombstones: Int
    public let calculationContexts: Int
    public let calculationHistories: Int
    public let calculationPayloadBytes: Int

    public init(
        trips: Int,
        locationSamples: Int,
        sessionEvents: Int,
        segmentRevisions: Int = 0,
        segmentAnnotations: Int = 0,
        routeTemplates: Int = 0,
        routeTemplateSegments: Int = 0,
        routeTemplateOperations: Int = 0,
        routeTemplateTombstones: Int = 0,
        calculationContexts: Int = 0,
        calculationHistories: Int = 0,
        calculationPayloadBytes: Int = 0
    ) {
        self.trips = trips
        self.locationSamples = locationSamples
        self.sessionEvents = sessionEvents
        self.segmentRevisions = segmentRevisions
        self.segmentAnnotations = segmentAnnotations
        self.routeTemplates = routeTemplates
        self.routeTemplateSegments = routeTemplateSegments
        self.routeTemplateOperations = routeTemplateOperations
        self.routeTemplateTombstones = routeTemplateTombstones
        self.calculationContexts = calculationContexts
        self.calculationHistories = calculationHistories
        self.calculationPayloadBytes = calculationPayloadBytes
    }
}
