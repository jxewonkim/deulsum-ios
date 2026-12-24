import Foundation

public enum DailyTripReportCaptureOrigin: String, Codable, Hashable, Sendable {
    case device
    case simulator
    case uiTest = "ui_test"
}

public enum DailyTripReportSelectionStatus: String, Codable, Hashable, Sendable {
    case notSelected = "not_selected"
    case selectionMissing = "selection_missing"
    case selectionIdentityChanged = "selection_identity_changed"
    case archiveUnreadable = "archive_unreadable"
    case archiveUnsupported = "archive_unsupported"
    case selected
}

public struct DailyTripReportSelection: Codable, Hashable, Sendable {
    public let status: DailyTripReportSelectionStatus
    public let inputId: String?
    public let savedAt: Date?
    public let report: OutdoorStationScenarioReport?

    public init(
        status: DailyTripReportSelectionStatus,
        inputId: String? = nil,
        savedAt: Date? = nil,
        report: OutdoorStationScenarioReport? = nil
    ) {
        self.status = status
        self.inputId = inputId
        self.savedAt = savedAt
        self.report = report
    }
}

public struct DailyTripReportTrip: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let startedAt: Date
    public let endedAt: Date
    public let timeZone: String
    public let captureOrigin: DailyTripReportCaptureOrigin
    public let tripRevision: Int
    public let segmentRevision: Int
    public let selection: DailyTripReportSelection

    public init(
        id: String,
        startedAt: Date,
        endedAt: Date,
        timeZone: String,
        captureOrigin: DailyTripReportCaptureOrigin,
        tripRevision: Int,
        segmentRevision: Int,
        selection: DailyTripReportSelection
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.timeZone = timeZone
        self.captureOrigin = captureOrigin
        self.tripRevision = tripRevision
        self.segmentRevision = segmentRevision
        self.selection = selection
    }
}

public struct DailyTripExposureReportRequest: Codable, Hashable, Sendable {
    public let date: String
    public let captureOrigin: DailyTripReportCaptureOrigin
    public let trips: [DailyTripReportTrip]

    public init(
        date: String,
        captureOrigin: DailyTripReportCaptureOrigin,
        trips: [DailyTripReportTrip]
    ) {
        self.date = date
        self.captureOrigin = captureOrigin
        self.trips = trips
    }
}

public enum DailyTripReportTripStatus: String, Codable, Hashable, Sendable {
    case calculated
    case notSelected = "not_selected"
    case selectionMissing = "selection_missing"
    case selectionIdentityChanged = "selection_identity_changed"
    case archiveUnreadable = "archive_unreadable"
    case archiveUnsupported = "archive_unsupported"
    case tripRevisionChanged = "trip_revision_changed"
    case segmentRevisionChanged = "segment_revision_changed"
    case tripSnapshotMismatch = "trip_snapshot_mismatch"
    case syntheticArchiveExcluded = "synthetic_archive_excluded"
}

public enum DailyTripReportIntervalStatus: String, Codable, Hashable, Sendable {
    case calculated
    case unavailable
    case overlappingTrips = "overlapping_trips"
}

public struct DailyTripReportInterval: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let startedAt: Date
    public let endedAt: Date
    public let activeTripIds: [String]
    public let status: DailyTripReportIntervalStatus
    public let tripStatus: DailyTripReportTripStatus?
    public let pollutants: PollutantResults?

    public init(
        id: String,
        startedAt: Date,
        endedAt: Date,
        activeTripIds: [String],
        status: DailyTripReportIntervalStatus,
        tripStatus: DailyTripReportTripStatus?,
        pollutants: PollutantResults?
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.activeTripIds = activeTripIds
        self.status = status
        self.tripStatus = tripStatus
        self.pollutants = pollutants
    }
}

public struct DailyTripReportTripContribution: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let startedAt: Date
    public let endedAt: Date
    public let recordedSeconds: TimeInterval
    public let nonOverlappingSeconds: TimeInterval
    public let overlappingSeconds: TimeInterval
    public let status: DailyTripReportTripStatus
    public let selectedInputId: String?
    public let selectedSavedAt: Date?
    public let station: OutdoorStationScenarioStation?
    public let ageYears: Double?
    public let intensity: EPAIntensityClass?
    public let policyVersion: String?
    public let modelVersion: String?
    public let pollutants: PollutantResults

    public init(
        id: String,
        startedAt: Date,
        endedAt: Date,
        recordedSeconds: TimeInterval,
        nonOverlappingSeconds: TimeInterval,
        overlappingSeconds: TimeInterval,
        status: DailyTripReportTripStatus,
        selectedInputId: String?,
        selectedSavedAt: Date?,
        station: OutdoorStationScenarioStation?,
        ageYears: Double?,
        intensity: EPAIntensityClass?,
        policyVersion: String?,
        modelVersion: String?,
        pollutants: PollutantResults
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.recordedSeconds = recordedSeconds
        self.nonOverlappingSeconds = nonOverlappingSeconds
        self.overlappingSeconds = overlappingSeconds
        self.status = status
        self.selectedInputId = selectedInputId
        self.selectedSavedAt = selectedSavedAt
        self.station = station
        self.ageYears = ageYears
        self.intensity = intensity
        self.policyVersion = policyVersion
        self.modelVersion = modelVersion
        self.pollutants = pollutants
    }
}

public struct DailyTripExposureReport: Codable, Hashable, Sendable {
    public let policyVersion: String
    public let exposureSchemaVersion: String
    public let exposureEngineVersion: String
    public let date: String
    public let captureOrigin: DailyTripReportCaptureOrigin
    public let scopeStartedAt: Date
    public let scopeEndedAt: Date
    public let recordedSeconds: TimeInterval
    public let overlappingSeconds: TimeInterval
    public let pollutants: PollutantResults
    public let trips: [DailyTripReportTripContribution]
    public let intervals: [DailyTripReportInterval]

    public init(
        policyVersion: String,
        exposureSchemaVersion: String,
        exposureEngineVersion: String,
        date: String,
        captureOrigin: DailyTripReportCaptureOrigin,
        scopeStartedAt: Date,
        scopeEndedAt: Date,
        recordedSeconds: TimeInterval,
        overlappingSeconds: TimeInterval,
        pollutants: PollutantResults,
        trips: [DailyTripReportTripContribution],
        intervals: [DailyTripReportInterval]
    ) {
        self.policyVersion = policyVersion
        self.exposureSchemaVersion = exposureSchemaVersion
        self.exposureEngineVersion = exposureEngineVersion
        self.date = date
        self.captureOrigin = captureOrigin
        self.scopeStartedAt = scopeStartedAt
        self.scopeEndedAt = scopeEndedAt
        self.recordedSeconds = recordedSeconds
        self.overlappingSeconds = overlappingSeconds
        self.pollutants = pollutants
        self.trips = trips
        self.intervals = intervals
    }
}

public enum DailyTripExposureReportError: Error, Equatable, Sendable {
    case invalidDate
    case tooManyTrips(maximum: Int)
    case duplicateTripIdentifier(String)
    case invalidTrip(String)
    case invalidSelection(String)
    case tooManyGeneratedSlices(maximum: Int)
    case arithmeticOverflow
}
