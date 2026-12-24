import Foundation
import SQLite3

public actor SQLiteTripStore: TripStore {
    public static let schemaVersion: Int32 = 4
    public static let supportedTimeZone = "Asia/Seoul"
    public static let maximumTripSegmentCount = 128
    public static let maximumTripSegmentLabelLength = 80
    public static let maximumRouteTemplateCount = 100
    public static let maximumRouteTemplateNameLength = 60
    public static let maximumCalculationArchiveBytes = 4 * 1_024 * 1_024
    public static let maximumCalculationsPerTrip = 50
    public static let maximumCalculationCount = 500
    public static let maximumCalculationPayloadBytes = 64 * 1_024 * 1_024
    public static let maximumDailyTripReportTrips = 128
    public static let maximumDailyTripReportHeaders = 500
    public static let maximumDailyTripReportSelections = 32
    public static let maximumDailyTripReportArchiveBytes = 16 * 1_024 * 1_024

    private let connection: SQLiteConnection
    private var database: OpaquePointer { connection.pointer }

    public init(databaseURL: URL) throws {
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let openResult = sqlite3_open_v2(databaseURL.path, &connection, flags, nil)
        guard openResult == SQLITE_OK, let connection else {
            let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            if let connection { sqlite3_close(connection) }
            throw TripStoreError.databaseOpenFailed(message)
        }

        self.connection = SQLiteConnection(pointer: connection)
        do {
            try Self.configure(connection)
        } catch {
            throw error
        }
    }

    public func startTrip(_ command: StartTripCommand) throws -> TripRecord {
        let command = StartTripCommand(
            id: command.id,
            startedAt: canonicalDate(command.startedAt),
            recordingMode: command.recordingMode,
            captureOrigin: command.captureOrigin,
            eventId: command.eventId
        )
        try validateIdentifier(command.id)
        try validateIdentifier(command.eventId)
        try validateFinite(command.startedAt)

        return try transaction {
            if let existing = try trip(id: command.id) {
                guard existing.startedAt == command.startedAt,
                      existing.timeZone == Self.supportedTimeZone,
                      existing.captureOrigin == command.captureOrigin,
                      try initialRecordingMode(tripId: command.id) == command.recordingMode,
                      let startEvent = try sessionEvent(id: command.eventId),
                      startEvent.tripId == command.id,
                      startEvent.kind == .started,
                      startEvent.reason == .userStarted,
                      startEvent.occurredAt == command.startedAt else {
                    throw TripStoreError.conflictingIdentifier(command.id)
                }
                return existing
            }
            if let active = try activeTrip() {
                throw TripStoreError.activeTripExists(active.id)
            }

            try execute(
                """
                INSERT INTO trips
                  (id, started_at, ended_at, state, time_zone, revision, recording_mode,
                   initial_recording_mode, last_checkpoint_at, capture_origin)
                VALUES (?, ?, NULL, ?, ?, 1, ?, ?, ?, ?)
                """,
                bindings: [
                    .text(command.id),
                    .double(command.startedAt.timeIntervalSince1970),
                    .text(TripState.recording.rawValue),
                    .text(Self.supportedTimeZone),
                    .text(command.recordingMode.rawValue),
                    .text(command.recordingMode.rawValue),
                    .double(command.startedAt.timeIntervalSince1970),
                    .text(command.captureOrigin.rawValue),
                ]
            )
            try execute(
                """
                INSERT INTO trip_calculation_contexts (trip_id, generation, deletion_epoch)
                VALUES (?, ?, 0)
                """,
                bindings: [
                    .text(command.id),
                    .text(UUID().uuidString.lowercased()),
                ]
            )
            _ = try insertEvent(
                tripId: command.id,
                input: SessionEventInput(
                    id: command.eventId,
                    occurredAt: command.startedAt,
                    kind: .started,
                    reason: .userStarted
                )
            )
            return try requiredTrip(id: command.id)
        }
    }

    public func appendLocationSamples(
        tripId: String,
        samples: [LocationSampleInput],
        committedAt: Date,
        operationId: String
    ) throws -> LocationAppendResult {
        let samples = samples.map(canonicalLocationSample)
        let committedAt = canonicalDate(committedAt)
        try validateIdentifier(tripId)
        try validateIdentifier(operationId)
        try validateFinite(committedAt)

        return try transaction {
            let current = try requiredTrip(id: tripId)
            let payloadDigest = canonicalAppendPayloadDigest(
                tripId: tripId,
                samples: samples,
                committedAt: committedAt
            )
            if let previous = try appendOperation(id: operationId) {
                guard previous.tripId == tripId,
                      previous.committedAt == committedAt,
                      previous.payloadDigest == payloadDigest else {
                    throw TripStoreError.conflictingIdentifier(operationId)
                }
                return previous.result
            }
            guard current.state == .recording else {
                throw TripStoreError.invalidState(expected: TripState.recording.rawValue, actual: current.state)
            }
            guard committedAt >= current.startedAt else { throw TripStoreError.timeMovedBackward }
            let observationFloor = try captureEpoch(for: tripId, fallback: current.startedAt)

            var inserted = 0
            var duplicates = 0
            var rejectedByReason: [SessionEventReason: Int] = [:]

            for sample in samples {
                try validateIdentifier(sample.id)
                if let rejection = locationRejection(
                    sample,
                    trip: current,
                    observationFloor: observationFloor,
                    committedAt: committedAt
                ) {
                    rejectedByReason[rejection, default: 0] += 1
                    continue
                }

                if let existing = try locationSample(id: sample.id) {
                    guard existing.matchesOriginalObservation(sample, tripId: tripId) else {
                        throw TripStoreError.conflictingLocationSample(sample.id)
                    }
                    duplicates += 1
                    continue
                }
                if try hasOriginalObservation(sample, tripId: tripId) {
                    duplicates += 1
                    continue
                }

                try execute(
                    """
                    INSERT INTO location_samples
                      (id, trip_id, observed_at, received_at, latitude, longitude,
                       horizontal_accuracy, source)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    bindings: [
                        .text(sample.id),
                        .text(tripId),
                        .double(sample.observedAt.timeIntervalSince1970),
                        .double(sample.receivedAt.timeIntervalSince1970),
                        .double(sample.latitude),
                        .double(sample.longitude),
                        .double(sample.horizontalAccuracy),
                        .text(sample.source.rawValue),
                    ]
                )
                inserted += 1
            }

            var insertedRejectionEvents = 0
            for reason in rejectedByReason.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                let count = rejectedByReason[reason, default: 0]
                let didInsert = try insertEvent(
                    tripId: tripId,
                    input: SessionEventInput(
                        id: "\(operationId):\(reason.rawValue)",
                        occurredAt: committedAt,
                        kind: .locationUnavailable,
                        reason: reason,
                        rejectedSampleCount: count
                    )
                )
                if didInsert { insertedRejectionEvents += 1 }
            }

            let checkpointChanged = committedAt > current.lastCheckpointAt
            if inserted > 0 || insertedRejectionEvents > 0 || checkpointChanged {
                try updateCheckpoint(
                    tripId: tripId,
                    at: max(committedAt, current.lastCheckpointAt),
                    incrementRevision: true
                )
            }
            let result = LocationAppendResult(
                insertedCount: inserted,
                duplicateCount: duplicates,
                rejectedCount: rejectedByReason.values.reduce(0, +)
            )
            try insertAppendOperation(
                id: operationId,
                tripId: tripId,
                committedAt: committedAt,
                payloadDigest: payloadDigest,
                result: result
            )
            return result
        }
    }

    public func checkpoint(tripId: String, at: Date) throws -> TripRecord {
        let at = canonicalDate(at)
        try validateIdentifier(tripId)
        try validateFinite(at)
        return try transaction {
            let current = try requiredTrip(id: tripId)
            guard current.state == .recording else {
                throw TripStoreError.invalidState(expected: TripState.recording.rawValue, actual: current.state)
            }
            try validateForwardTime(at, after: current.lastCheckpointAt)
            if at > current.lastCheckpointAt {
                try updateCheckpoint(tripId: tripId, at: at, incrementRevision: true)
            }
            return try requiredTrip(id: tripId)
        }
    }

    public func recordSessionEvent(
        tripId: String,
        event: SessionEventInput,
        committedAt: Date
    ) throws {
        let event = canonicalSessionEvent(event)
        let committedAt = canonicalDate(committedAt)
        try validateIdentifier(tripId)
        try validateFinite(committedAt)
        try transaction {
            let current = try requiredTrip(id: tripId)
            try validate(event: event, trip: current, committedAt: committedAt)
            if let existing = try sessionEvent(id: event.id) {
                guard existing.matches(event, tripId: tripId) else {
                    throw TripStoreError.conflictingSessionEvent(event.id)
                }
                return
            }
            guard current.state == .recording else {
                throw TripStoreError.invalidState(expected: TripState.recording.rawValue, actual: current.state)
            }
            let inserted = try insertEvent(tripId: tripId, input: event)
            if inserted || committedAt > current.lastCheckpointAt {
                try updateCheckpoint(
                    tripId: tripId,
                    at: max(committedAt, current.lastCheckpointAt),
                    incrementRevision: true
                )
            }
        }
    }

    public func changeRecordingMode(
        tripId: String,
        to mode: RecordingMode,
        at: Date,
        eventId: String,
        reason: SessionEventReason
    ) throws -> TripRecord {
        let at = canonicalDate(at)
        try validateIdentifier(eventId)
        try validateFinite(at)
        return try transaction {
            let current = try requiredTrip(id: tripId)
            guard current.state == .recording else {
                throw TripStoreError.invalidState(expected: TripState.recording.rawValue, actual: current.state)
            }
            let event = SessionEventInput(
                id: eventId,
                occurredAt: at,
                kind: .recordingModeChanged,
                reason: reason,
                targetRecordingMode: mode
            )
            if let existing = try sessionEvent(id: eventId) {
                guard existing.matches(event, tripId: tripId) else {
                    throw TripStoreError.conflictingSessionEvent(eventId)
                }
                return current
            }
            try validateForwardTime(at, after: current.lastCheckpointAt)

            _ = try insertEvent(tripId: tripId, input: event)
            try execute(
                """
                UPDATE trips
                SET recording_mode = ?, last_checkpoint_at = ?, revision = revision + 1
                WHERE id = ?
                """,
                bindings: [.text(mode.rawValue), .double(at.timeIntervalSince1970), .text(tripId)]
            )
            return try requiredTrip(id: tripId)
        }
    }

    public func interruptTrip(
        tripId: String,
        at: Date,
        eventId: String,
        reason: SessionEventReason
    ) throws -> TripRecord {
        let at = canonicalDate(at)
        try validateIdentifier(tripId)
        try validateIdentifier(eventId)
        try validateFinite(at)
        return try transaction {
            let current = try requiredTrip(id: tripId)
            if let existing = try sessionEvent(id: eventId) {
                guard existing.tripId == tripId,
                      existing.occurredAt == at,
                      existing.kind == .interruption,
                      existing.reason == reason,
                      existing.gapEndedAt == at else {
                    throw TripStoreError.conflictingSessionEvent(eventId)
                }
                guard current.state == .interrupted else {
                    throw TripStoreError.invalidState(
                        expected: TripState.interrupted.rawValue,
                        actual: current.state
                    )
                }
                return current
            }
            guard current.state == .recording else {
                throw TripStoreError.invalidState(
                    expected: TripState.recording.rawValue,
                    actual: current.state
                )
            }
            try validateForwardTime(at, after: current.lastCheckpointAt)
            _ = try insertEvent(
                tripId: tripId,
                input: SessionEventInput(
                    id: eventId,
                    occurredAt: at,
                    kind: .interruption,
                    reason: reason,
                    gapStartedAt: current.lastCheckpointAt,
                    gapEndedAt: at
                )
            )
            try execute(
                """
                UPDATE trips
                SET state = ?, last_checkpoint_at = ?, revision = revision + 1
                WHERE id = ?
                """,
                bindings: [
                    .text(TripState.interrupted.rawValue),
                    .double(at.timeIntervalSince1970),
                    .text(tripId),
                ]
            )
            return try requiredTrip(id: tripId)
        }
    }

    public func recoverRecordingTrip(at: Date, eventId: String) throws -> RecoveryResult? {
        let at = canonicalDate(at)
        try validateIdentifier(eventId)
        try validateFinite(at)
        return try transaction {
            guard let current = try activeTrip() else { return nil }
            if current.state == .interrupted {
                let existing = try sessionEvent(id: eventId)
                if let existing {
                    guard existing.tripId == current.id,
                          existing.kind == .interruption,
                          existing.reason == .processRelaunch,
                          existing.occurredAt == at,
                          existing.gapEndedAt == at else {
                        throw TripStoreError.conflictingSessionEvent(eventId)
                    }
                }
                return RecoveryResult(trip: current, recoveryGap: existing)
            }
            guard current.state == .recording else { return nil }
            try validateForwardTime(at, after: current.lastCheckpointAt)
            let input = SessionEventInput(
                id: eventId,
                occurredAt: at,
                kind: .interruption,
                reason: .processRelaunch,
                gapStartedAt: current.lastCheckpointAt,
                gapEndedAt: at
            )
            _ = try insertEvent(tripId: current.id, input: input)
            try execute(
                """
                UPDATE trips
                SET state = ?, last_checkpoint_at = ?, revision = revision + 1
                WHERE id = ?
                """,
                bindings: [
                    .text(TripState.interrupted.rawValue),
                    .double(at.timeIntervalSince1970),
                    .text(current.id),
                ]
            )
            return RecoveryResult(
                trip: try requiredTrip(id: current.id),
                recoveryGap: try sessionEvent(id: eventId)
            )
        }
    }

    public func resumeInterruptedTrip(tripId: String, at: Date, eventId: String) throws -> TripRecord {
        let at = canonicalDate(at)
        try validateIdentifier(eventId)
        try validateFinite(at)
        return try transaction {
            let current = try requiredTrip(id: tripId)
            if current.state == .recording, let existing = try sessionEvent(id: eventId) {
                guard existing.tripId == tripId,
                      existing.occurredAt == at,
                      existing.kind == .resumed,
                      existing.reason == .userResumed,
                      existing.gapEndedAt == at else {
                    throw TripStoreError.conflictingSessionEvent(eventId)
                }
                return current
            }
            let input = SessionEventInput(
                id: eventId,
                occurredAt: at,
                kind: .resumed,
                reason: .userResumed,
                gapStartedAt: current.lastCheckpointAt,
                gapEndedAt: at
            )
            guard current.state == .interrupted else {
                throw TripStoreError.invalidState(expected: TripState.interrupted.rawValue, actual: current.state)
            }
            try validateForwardTime(at, after: current.lastCheckpointAt)
            _ = try insertEvent(tripId: tripId, input: input)
            try execute(
                """
                UPDATE trips
                SET state = ?, last_checkpoint_at = ?, revision = revision + 1
                WHERE id = ?
                """,
                bindings: [
                    .text(TripState.recording.rawValue),
                    .double(at.timeIntervalSince1970),
                    .text(tripId),
                ]
            )
            return try requiredTrip(id: tripId)
        }
    }

    public func completeTrip(tripId: String, at: Date, eventId: String) throws -> TripRecord {
        let at = canonicalDate(at)
        try validateIdentifier(eventId)
        try validateFinite(at)
        return try transaction {
            let current = try requiredTrip(id: tripId)
            if current.state == .completed {
                guard current.endedAt == at else { throw TripStoreError.timeMovedBackward }
                return current
            }
            try validateForwardTime(at, after: current.lastCheckpointAt)
            _ = try insertEvent(
                tripId: tripId,
                input: SessionEventInput(
                    id: eventId,
                    occurredAt: at,
                    kind: .completed,
                    reason: .userCompleted
                )
            )
            try execute(
                """
                UPDATE trips
                SET state = ?, ended_at = ?, last_checkpoint_at = ?,
                    revision = revision + 1
                WHERE id = ?
                """,
                bindings: [
                    .text(TripState.completed.rawValue),
                    .double(at.timeIntervalSince1970),
                    .double(at.timeIntervalSince1970),
                    .text(tripId),
                ]
            )
            return try requiredTrip(id: tripId)
        }
    }

    public func fetchActiveTrip() throws -> TripRecord? {
        try activeTrip()
    }

    public func fetchTrips() throws -> [TripRecord] {
        try queryTrips(
            """
            SELECT id, started_at, ended_at, state, time_zone, revision, recording_mode,
                   last_checkpoint_at, capture_origin
            FROM trips ORDER BY started_at DESC, id ASC
            """
        )
    }

    public func fetchTripDetails(id: String) throws -> TripDetails? {
        guard let trip = try trip(id: id) else { return nil }
        return TripDetails(
            trip: trip,
            locationSamples: try locationSamples(tripId: id),
            sessionEvents: try sessionEvents(tripId: id)
        )
    }

    public func replaceTripSegments(
        _ input: ReplaceTripSegmentsCommand
    ) throws -> TripSegmentSnapshot {
        let command = try canonicalSegmentCommand(input)
        try validateIdentifier(command.tripId)
        try validateIdentifier(command.operationId)
        try validateFinite(command.editedAt)
        guard command.expectedSegmentRevision >= 0 else {
            throw TripStoreError.staleSegmentRevision(
                expected: command.expectedSegmentRevision,
                actual: 0
            )
        }
        guard command.segments.count <= Self.maximumTripSegmentCount else {
            throw TripStoreError.tooManyTripSegments(maximum: Self.maximumTripSegmentCount)
        }
        let payloadDigest = canonicalSegmentPayloadDigest(command)

        return try transaction {
            if let previous = try segmentRevision(operationId: command.operationId) {
                guard previous.tripId == command.tripId,
                      previous.payloadDigest == payloadDigest else {
                    throw TripStoreError.conflictingSegmentOperation(command.operationId)
                }
                return try requiredSegmentSnapshot(
                    tripId: previous.tripId,
                    revision: previous.revision
                )
            }

            let trip = try requiredTrip(id: command.tripId)
            let endedAt = try validateSegmentEditableTrip(trip)
            let latest = try latestSegmentRevision(tripId: command.tripId)
            let currentSegmentRevision = latest?.revision ?? 0
            guard command.expectedSegmentRevision == currentSegmentRevision else {
                throw TripStoreError.staleSegmentRevision(
                    expected: command.expectedSegmentRevision,
                    actual: currentSegmentRevision
                )
            }
            guard command.editedAt >= endedAt,
                  latest.map({ command.editedAt >= $0.editedAt }) ?? true else {
                throw TripStoreError.timeMovedBackward
            }
            try validateSegments(command.segments, within: trip.startedAt..<endedAt)

            let nextSegmentRevision = currentSegmentRevision + 1
            let nextTripRevision = trip.revision + 1
            try insertSegmentRevision(
                tripId: command.tripId,
                revision: nextSegmentRevision,
                operationId: command.operationId,
                editedAt: command.editedAt,
                payloadDigest: payloadDigest,
                tripRevision: nextTripRevision
            )
            try insertSegments(
                command.segments,
                tripId: command.tripId,
                revision: nextSegmentRevision
            )
            try execute(
                "UPDATE trips SET revision = revision + 1 WHERE id = ? AND revision = ?",
                bindings: [.text(command.tripId), .int(trip.revision)]
            )
            guard sqlite3_changes(database) == 1 else { throw databaseError() }
            return try requiredSegmentSnapshot(
                tripId: command.tripId,
                revision: nextSegmentRevision
            )
        }
    }

    public func fetchTripSegmentSnapshot(tripId: String) throws -> TripSegmentSnapshot? {
        try validateIdentifier(tripId)
        return try readTransaction {
            guard let trip = try trip(id: tripId) else { return nil }
            _ = try validateSegmentEditableTrip(trip)
            if let latest = try latestSegmentRevision(tripId: tripId) {
                return try requiredSegmentSnapshot(tripId: tripId, revision: latest.revision)
            }
            return try baselineSegmentSnapshot(trip: trip)
        }
    }

    public func fetchTripSegmentHistory(tripId: String) throws -> [TripSegmentSnapshot] {
        try validateIdentifier(tripId)
        return try readTransaction {
            let trip = try requiredTrip(id: tripId)
            _ = try validateSegmentEditableTrip(trip)
            let revisions = try segmentRevisions(tripId: tripId)
            let baselineTripRevision = revisions.first.map { $0.tripRevision - 1 } ?? trip.revision
            var snapshots = [try baselineSegmentSnapshot(
                trip: trip,
                tripRevision: baselineTripRevision
            )]
            for revision in revisions {
                snapshots.append(
                    try requiredSegmentSnapshot(tripId: tripId, revision: revision.revision)
                )
            }
            return snapshots
        }
    }

    public func createTripRouteTemplate(
        _ input: CreateTripRouteTemplateCommand
    ) throws -> TripRouteTemplate {
        let command = try canonicalRouteTemplateCreateCommand(input)
        try validateIdentifier(command.templateId)
        try validateIdentifier(command.operationId)
        try validateIdentifier(command.sourceTripId)
        try validateFinite(command.createdAt)
        guard command.expectedSourceSegmentRevision >= 0 else {
            throw TripStoreError.staleSourceSegmentRevision(
                expected: command.expectedSourceSegmentRevision,
                actual: 0
            )
        }
        let payloadDigest = canonicalRouteTemplateCreateDigest(command)

        return try transaction {
            if let previous = try routeTemplateOperation(id: command.operationId) {
                guard previous.kind == .create,
                      previous.templateId == command.templateId,
                      previous.payloadDigest == payloadDigest else {
                    throw TripStoreError.conflictingRouteTemplateOperation(command.operationId)
                }
                if let existing = try routeTemplate(id: command.templateId) { return existing }
                if try routeTemplateTombstoneExists(id: command.templateId) {
                    throw TripStoreError.routeTemplateDeleted(command.templateId)
                }
                throw TripStoreError.corruptStoredValue("routeTemplate.createReceipt")
            }
            if try routeTemplateTombstoneExists(id: command.templateId) {
                throw TripStoreError.routeTemplateDeleted(command.templateId)
            }
            if try routeTemplate(id: command.templateId) != nil {
                throw TripStoreError.conflictingIdentifier(command.templateId)
            }
            if try routeTemplateNameExists(command.name) {
                throw TripStoreError.duplicateRouteTemplateName(command.name)
            }
            guard try scalarInt("SELECT COUNT(*) FROM trip_route_templates")
                    < Self.maximumRouteTemplateCount else {
                throw TripStoreError.tooManyRouteTemplates(maximum: Self.maximumRouteTemplateCount)
            }

            let sourceTrip = try requiredTrip(id: command.sourceTripId)
            let sourceEndedAt = try validateSegmentEditableTrip(sourceTrip)
            let latestRevision = try latestSegmentRevision(tripId: sourceTrip.id)?.revision ?? 0
            guard command.expectedSourceSegmentRevision == latestRevision else {
                throw TripStoreError.staleSourceSegmentRevision(
                    expected: command.expectedSourceSegmentRevision,
                    actual: latestRevision
                )
            }
            guard latestRevision > 0 else { throw TripStoreError.routeTemplateRequiresSegments }
            let sourceSnapshot = try requiredSegmentSnapshot(
                tripId: sourceTrip.id,
                revision: latestRevision
            )
            guard !sourceSnapshot.segments.isEmpty else {
                throw TripStoreError.routeTemplateRequiresSegments
            }
            let sourceDuration = sourceEndedAt.timeIntervalSince(sourceTrip.startedAt)
            guard sourceDuration.isFinite, sourceDuration > 0 else {
                throw TripStoreError.invalidTime
            }
            let templateSegments = sourceSnapshot.segments.enumerated().map { ordinal, segment in
                TripRouteTemplateSegment(
                    ordinal: ordinal,
                    startOffset: segment.startedAt.timeIntervalSince(sourceTrip.startedAt),
                    endOffset: segment.endedAt.timeIntervalSince(sourceTrip.startedAt),
                    environment: segment.environment,
                    activity: segment.activity,
                    lineLabel: segment.lineLabel,
                    originStationLabel: segment.originStationLabel,
                    destinationStationLabel: segment.destinationStationLabel,
                    isTransfer: segment.isTransfer
                )
            }
            try validateRouteTemplateSegments(templateSegments, sourceDuration: sourceDuration)
            try insertRouteTemplate(
                command: command,
                sourceDuration: sourceDuration,
                segments: templateSegments
            )
            try insertRouteTemplateOperation(
                id: command.operationId,
                kind: .create,
                templateId: command.templateId,
                payloadDigest: payloadDigest
            )
            return try requiredRouteTemplate(id: command.templateId)
        }
    }

    public func fetchTripRouteTemplates() throws -> [TripRouteTemplateSummary] {
        try readTransaction { try routeTemplateSummaries() }
    }

    public func fetchTripRouteTemplate(id: String) throws -> TripRouteTemplate? {
        try validateIdentifier(id)
        return try readTransaction { try routeTemplate(id: id) }
    }

    public func deleteTripRouteTemplate(_ input: DeleteTripRouteTemplateCommand) throws {
        let command = DeleteTripRouteTemplateCommand(
            templateId: input.templateId,
            operationId: input.operationId,
            deletedAt: canonicalDate(input.deletedAt)
        )
        try validateIdentifier(command.templateId)
        try validateIdentifier(command.operationId)
        try validateFinite(command.deletedAt)
        let payloadDigest = canonicalRouteTemplateDeleteDigest(command)

        try transaction {
            if let previous = try routeTemplateOperation(id: command.operationId) {
                guard previous.kind == .delete,
                      previous.templateId == command.templateId,
                      previous.payloadDigest == payloadDigest else {
                    throw TripStoreError.conflictingRouteTemplateOperation(command.operationId)
                }
                guard try routeTemplateTombstoneExists(id: command.templateId) else {
                    throw TripStoreError.corruptStoredValue("routeTemplate.deleteReceipt")
                }
                return
            }
            if try routeTemplateTombstoneExists(id: command.templateId) {
                throw TripStoreError.routeTemplateDeleted(command.templateId)
            }
            guard try routeTemplate(id: command.templateId) != nil else {
                throw TripStoreError.routeTemplateNotFound(command.templateId)
            }
            try insertRouteTemplateOperation(
                id: command.operationId,
                kind: .delete,
                templateId: command.templateId,
                payloadDigest: payloadDigest
            )
            try execute(
                """
                INSERT INTO trip_route_template_tombstones
                  (template_id, delete_operation_id, payload_digest)
                VALUES (?, ?, ?)
                """,
                bindings: [
                    .text(command.templateId),
                    .text(command.operationId),
                    .text(payloadDigest),
                ]
            )
            try execute(
                "DELETE FROM trip_route_templates WHERE id = ?",
                bindings: [.text(command.templateId)]
            )
            guard sqlite3_changes(database) == 1 else { throw databaseError() }
        }
    }

    public func materializeTripRouteTemplate(
        _ command: MaterializeTripRouteTemplateCommand
    ) throws -> MaterializedTripRouteTemplate {
        try validateIdentifier(command.templateId)
        try validateIdentifier(command.targetTripId)
        guard command.expectedTargetSegmentRevision >= 0 else {
            throw TripStoreError.staleTargetSegmentRevision(
                expected: command.expectedTargetSegmentRevision,
                actual: 0
            )
        }

        return try readTransaction {
            let template = try requiredRouteTemplate(id: command.templateId)
            guard command.segmentIds.count == template.segments.count,
                  Set(command.segmentIds).count == command.segmentIds.count else {
                throw TripStoreError.invalidRouteTemplateSegmentIdentifiers
            }
            for id in command.segmentIds { try validateIdentifier(id) }

            let targetTrip = try requiredTrip(id: command.targetTripId)
            let targetEndedAt = try validateSegmentEditableTrip(targetTrip)
            let targetRevision = try latestSegmentRevision(tripId: targetTrip.id)?.revision ?? 0
            guard command.expectedTargetSegmentRevision == targetRevision else {
                throw TripStoreError.staleTargetSegmentRevision(
                    expected: command.expectedTargetSegmentRevision,
                    actual: targetRevision
                )
            }

            let segments = try zip(template.segments, command.segmentIds).map { source, newId in
                let startedEpoch = targetTrip.startedAt.timeIntervalSince1970 + source.startOffset
                let endedEpoch = targetTrip.startedAt.timeIntervalSince1970 + source.endOffset
                guard startedEpoch.isFinite, endedEpoch.isFinite else {
                    throw TripStoreError.routeTemplateDoesNotFit(template.id)
                }
                let startedAt = canonicalDate(Date(timeIntervalSince1970: startedEpoch))
                let endedAt = canonicalDate(Date(timeIntervalSince1970: endedEpoch))
                guard endedAt > startedAt,
                      startedAt >= targetTrip.startedAt,
                      endedAt <= targetEndedAt else {
                    throw TripStoreError.routeTemplateDoesNotFit(template.id)
                }
                return TripSegmentInput(
                    id: newId,
                    startedAt: startedAt,
                    endedAt: endedAt,
                    environment: source.environment,
                    activity: source.activity,
                    lineLabel: source.lineLabel,
                    originStationLabel: source.originStationLabel,
                    destinationStationLabel: source.destinationStationLabel,
                    isTransfer: source.isTransfer
                )
            }
            do {
                try validateSegments(segments, within: targetTrip.startedAt..<targetEndedAt)
            } catch {
                throw TripStoreError.routeTemplateDoesNotFit(template.id)
            }
            return MaterializedTripRouteTemplate(
                templateId: template.id,
                templateName: template.name,
                targetTripId: targetTrip.id,
                targetSegmentRevision: targetRevision,
                segments: segments
            )
        }
    }

    public func saveTripCalculation(
        _ input: SaveTripCalculationCommand
    ) throws -> TripCalculationHistoryRecord {
        let command = SaveTripCalculationCommand(
            tripId: input.tripId,
            inputId: input.inputId,
            kind: input.kind,
            policyVersion: input.policyVersion,
            modelVersion: input.modelVersion,
            archiveFormat: input.archiveFormat,
            expectedGeneration: input.expectedGeneration,
            expectedDeletionEpoch: input.expectedDeletionEpoch,
            expectedTripRevision: input.expectedTripRevision,
            expectedSegmentRevision: input.expectedSegmentRevision,
            expectedTripStartedAt: canonicalDate(input.expectedTripStartedAt),
            expectedTripEndedAt: canonicalDate(input.expectedTripEndedAt),
            expectedTimeZone: input.expectedTimeZone,
            expectedCaptureOrigin: input.expectedCaptureOrigin,
            isSynthetic: input.isSynthetic,
            createdAt: canonicalDate(input.createdAt),
            archive: input.archive
        )
        try validateCalculationCommand(command)
        let payloadDigest = StableSHA256.hexDigest(command.archive)

        return try transaction {
            let trip = try requiredTrip(id: command.tripId)
            let context = try requiredCalculationContext(tripId: command.tripId)
            guard context.generation == command.expectedGeneration else {
                throw TripStoreError.staleCalculationGeneration
            }
            guard context.deletionEpoch == command.expectedDeletionEpoch else {
                throw TripStoreError.staleCalculationDeletionEpoch(
                    expected: command.expectedDeletionEpoch,
                    actual: context.deletionEpoch
                )
            }

            if let existing = try calculationRecord(
                tripId: command.tripId,
                inputId: command.inputId
            ) {
                guard calculationRecord(existing, matches: command, digest: payloadDigest) else {
                    throw TripStoreError.conflictingCalculationHistory(command.inputId)
                }
                return existing
            }

            guard trip.state == .completed else {
                throw TripStoreError.calculationHistoryRequiresCompletedTrip(actual: trip.state)
            }
            guard let endedAt = trip.endedAt, endedAt > trip.startedAt else {
                throw TripStoreError.calculationHistoryRequiresPositiveDuration
            }
            guard trip.revision == command.expectedTripRevision else {
                throw TripStoreError.staleCalculationTripRevision(
                    expected: command.expectedTripRevision,
                    actual: trip.revision
                )
            }
            let segmentRevision = try latestSegmentRevision(tripId: trip.id)?.revision ?? 0
            guard segmentRevision == command.expectedSegmentRevision else {
                throw TripStoreError.staleCalculationSegmentRevision(
                    expected: command.expectedSegmentRevision,
                    actual: segmentRevision
                )
            }
            guard trip.startedAt == command.expectedTripStartedAt,
                  endedAt == command.expectedTripEndedAt,
                  trip.timeZone == command.expectedTimeZone,
                  trip.captureOrigin == command.expectedCaptureOrigin else {
                throw TripStoreError.calculationTripSnapshotMismatch
            }

            guard try scalarInt64(
                "SELECT COUNT(*) FROM trip_calculation_history WHERE trip_id = ?",
                bindings: [.text(command.tripId)]
            ) < Int64(Self.maximumCalculationsPerTrip) else {
                throw TripStoreError.tooManyTripCalculations(
                    maximum: Self.maximumCalculationsPerTrip
                )
            }
            guard try scalarInt64("SELECT COUNT(*) FROM trip_calculation_history")
                    < Int64(Self.maximumCalculationCount) else {
                throw TripStoreError.tooManyTripCalculations(maximum: Self.maximumCalculationCount)
            }
            let currentBytes = try scalarInt64(
                "SELECT COALESCE(SUM(length(payload)), 0) FROM trip_calculation_history"
            )
            guard currentBytes <= Int64(Self.maximumCalculationPayloadBytes - command.archive.count) else {
                throw TripStoreError.calculationStorageLimitExceeded(
                    maximumBytes: Self.maximumCalculationPayloadBytes
                )
            }

            try execute(
                """
                INSERT INTO trip_calculation_history
                  (trip_id, input_id, calculation_kind, policy_version, model_version,
                   archive_format, trip_revision, segment_revision, trip_started_at,
                   trip_ended_at, time_zone, capture_origin, is_synthetic, created_at,
                   payload, payload_digest)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                bindings: [
                    .text(command.tripId),
                    .text(command.inputId),
                    .text(command.kind.rawValue),
                    .text(command.policyVersion),
                    .text(command.modelVersion),
                    .text(command.archiveFormat.rawValue),
                    .int(command.expectedTripRevision),
                    .int(command.expectedSegmentRevision),
                    .double(command.expectedTripStartedAt.timeIntervalSince1970),
                    .double(command.expectedTripEndedAt.timeIntervalSince1970),
                    .text(command.expectedTimeZone),
                    .text(command.expectedCaptureOrigin.rawValue),
                    .int(command.isSynthetic ? 1 : 0),
                    .double(command.createdAt.timeIntervalSince1970),
                    .blob(command.archive),
                    .text(payloadDigest),
                ]
            )
            guard let inserted = try calculationRecord(
                tripId: command.tripId,
                inputId: command.inputId
            ) else {
                throw TripStoreError.corruptStoredValue("calculation.insert")
            }
            return inserted
        }
    }

    public func fetchTripCalculationHistory(
        tripId: String
    ) throws -> TripCalculationHistorySnapshot? {
        try validateIdentifier(tripId)
        return try readTransaction {
            guard let trip = try trip(id: tripId) else { return nil }
            let context = try requiredCalculationContext(tripId: tripId)
            let segmentRevision = try latestSegmentRevision(tripId: tripId)?.revision ?? 0
            return TripCalculationHistorySnapshot(
                trip: trip,
                segmentRevision: segmentRevision,
                context: context,
                histories: try calculationHeaders(tripId: tripId)
            )
        }
    }

    public func fetchTripCalculation(
        tripId: String,
        inputId: String
    ) throws -> TripCalculationHistoryRecord? {
        try validateIdentifier(tripId)
        try validateIdentifier(inputId)
        return try readTransaction {
            _ = try requiredCalculationContext(tripId: tripId)
            return try calculationRecord(tripId: tripId, inputId: inputId)
        }
    }

    public func fetchDailyTripCalculationSnapshot(
        _ input: DailyTripCalculationSnapshotRequest
    ) throws -> DailyTripCalculationSnapshot {
        let range = try dailyTripReportRange(date: input.date)
        let request = DailyTripCalculationSnapshotRequest(
            date: input.date,
            captureOrigin: input.captureOrigin,
            selections: input.selections
        )
        guard request.selections.count <= Self.maximumDailyTripReportSelections else {
            throw TripStoreError.tooManyDailyTripReportSelections(
                maximum: Self.maximumDailyTripReportSelections
            )
        }
        var selectionsByTrip: [Data: DailyTripCalculationSelection] = [:]
        var canonicalSelectionIDs: [String: Data] = [:]
        for selection in request.selections {
            try validateDailyIdentifier(selection.tripId)
            try validateDailyIdentifier(selection.generation)
            try validateDailyIdentifier(selection.inputId)
            try validateDailyHeaderInput(selection.header)
            guard selection.deletionEpoch >= 0,
                  exactString(selection.header.tripId, selection.tripId),
                  exactString(selection.header.inputId, selection.inputId) else {
                throw TripStoreError.corruptStoredValue("dailyTripReport.selection")
            }
            let tripKey = Data(selection.tripId.utf8)
            if let existing = canonicalSelectionIDs[selection.tripId], existing != tripKey {
                throw TripStoreError.duplicateDailyTripReportSelection(selection.tripId)
            }
            canonicalSelectionIDs[selection.tripId] = tripKey
            guard selectionsByTrip.updateValue(selection, forKey: tripKey) == nil else {
                throw TripStoreError.duplicateDailyTripReportSelection(selection.tripId)
            }
        }

        return try readTransaction {
            try validateDailyCompletedTripMetadata(captureOrigin: request.captureOrigin)
            let candidates = try queryTrips(
                """
                SELECT id, started_at, ended_at, state, time_zone, revision, recording_mode,
                       last_checkpoint_at, capture_origin
                FROM trips
                WHERE state = ? AND capture_origin = ?
                  AND ended_at > started_at
                  AND started_at < ? AND ended_at > ?
                ORDER BY started_at ASC, id ASC
                LIMIT ?
                """,
                bindings: [
                    .text(TripState.completed.rawValue),
                    .text(request.captureOrigin.rawValue),
                    .double(range.upperBound.timeIntervalSince1970),
                    .double(range.lowerBound.timeIntervalSince1970),
                    .int(Self.maximumDailyTripReportTrips + 1),
                ]
            )
            var trips: [TripRecord] = []
            var canonicalTripIDs: [String: Data] = [:]
            for trip in candidates {
                guard !trip.id.isEmpty,
                      trip.startedAt.timeIntervalSince1970.isFinite,
                      let endedAt = trip.endedAt,
                      endedAt.timeIntervalSince1970.isFinite,
                      trip.timeZone == Self.supportedTimeZone,
                      trip.revision > 0 else {
                    throw TripStoreError.corruptStoredValue("dailyTripReport.trip")
                }
                if endedAt == trip.startedAt { continue }
                guard endedAt > trip.startedAt else {
                    throw TripStoreError.corruptStoredValue("dailyTripReport.trip")
                }
                if trip.startedAt < range.upperBound, endedAt > range.lowerBound {
                    let key = Data(trip.id.utf8)
                    if let existing = canonicalTripIDs[trip.id], existing != key {
                        throw TripStoreError.corruptStoredValue("dailyTripReport.ambiguousTripId")
                    }
                    canonicalTripIDs[trip.id] = key
                    trips.append(trip)
                }
            }
            guard trips.count <= Self.maximumDailyTripReportTrips else {
                throw TripStoreError.tooManyDailyTripReportTrips(
                    maximum: Self.maximumDailyTripReportTrips
                )
            }
            let tripIDs = Set(trips.map { Data($0.id.utf8) })
            let orphanedSelections = request.selections
                .filter { !tripIDs.contains(Data($0.tripId.utf8)) }
                .sorted { utf8Less($0.tripId, $1.tripId) }

            struct PreparedEntry {
                let trip: TripRecord
                let segmentRevision: Int
                let context: TripCalculationContext
                let histories: [TripCalculationHistoryHeader]
                let selection: DailyTripCalculationSelection?
                let status: DailyTripCalculationSelectionStatus
            }

            var prepared: [PreparedEntry] = []
            var headerCount = 0
            var selectedArchiveBytes = 0
            for trip in trips {
                guard trip.state == .completed,
                      let endedAt = trip.endedAt,
                      endedAt > trip.startedAt else {
                    throw TripStoreError.corruptStoredValue("dailyTripReport.trip")
                }
                let context = try dailyCalculationContext(tripId: trip.id)
                let segmentRevision = try dailySegmentRevision(
                    tripId: trip.id,
                    currentTripRevision: trip.revision
                )
                try validateDailyCalculationText(tripId: trip.id)
                let histories = try calculationHeaders(
                    tripId: trip.id,
                    limit: Self.maximumDailyTripReportHeaders - headerCount + 1
                )
                try rejectCanonicalAliases(
                    histories.map(\.inputId),
                    field: "dailyTripReport.ambiguousInputId"
                )
                headerCount += histories.count
                guard headerCount <= Self.maximumDailyTripReportHeaders else {
                    throw TripStoreError.tooManyDailyTripReportHeaders(
                        maximum: Self.maximumDailyTripReportHeaders
                    )
                }

                let selection = selectionsByTrip[Data(trip.id.utf8)]
                let status: DailyTripCalculationSelectionStatus
                if let selection {
                    if !exactString(selection.generation, context.generation)
                        || selection.deletionEpoch != context.deletionEpoch {
                        status = .identityChanged
                    } else if let current = histories.first(where: {
                        exactString($0.inputId, selection.inputId)
                    }) {
                        if exactHeader(current, selection.header) {
                            status = .available
                            if current.payloadByteCount <= Self.maximumCalculationArchiveBytes {
                                guard current.payloadByteCount >= 0,
                                      selectedArchiveBytes <= Self.maximumDailyTripReportArchiveBytes
                                        - current.payloadByteCount else {
                                    throw TripStoreError.dailyTripReportArchiveLimitExceeded(
                                        maximumBytes: Self.maximumDailyTripReportArchiveBytes
                                    )
                                }
                                selectedArchiveBytes += current.payloadByteCount
                            }
                        } else {
                            status = .identityChanged
                        }
                    } else {
                        status = .missing
                    }
                } else {
                    status = .notSelected
                }
                prepared.append(
                    PreparedEntry(
                        trip: trip,
                        segmentRevision: segmentRevision,
                        context: context,
                        histories: histories,
                        selection: selection,
                        status: status
                    )
                )
            }

            let entries = try prepared.map { value -> DailyTripCalculationEntry in
                guard value.status == .available, let selection = value.selection else {
                    return DailyTripCalculationEntry(
                        trip: value.trip,
                        segmentRevision: value.segmentRevision,
                        context: value.context,
                        histories: value.histories,
                        requestedSelection: value.selection,
                        selectionStatus: value.status,
                        selectedRecord: nil
                    )
                }
                do {
                    guard let record = try calculationRecord(
                        tripId: value.trip.id,
                        inputId: selection.inputId
                    ) else {
                        return DailyTripCalculationEntry(
                            trip: value.trip,
                            segmentRevision: value.segmentRevision,
                            context: value.context,
                            histories: value.histories,
                            requestedSelection: selection,
                            selectionStatus: .missing,
                            selectedRecord: nil
                        )
                    }
                    return DailyTripCalculationEntry(
                        trip: value.trip,
                        segmentRevision: value.segmentRevision,
                        context: value.context,
                        histories: value.histories,
                        requestedSelection: selection,
                        selectionStatus: .available,
                        selectedRecord: record
                    )
                } catch TripStoreError.calculationArchiveTooLarge,
                        TripStoreError.corruptStoredValue {
                    return DailyTripCalculationEntry(
                        trip: value.trip,
                        segmentRevision: value.segmentRevision,
                        context: value.context,
                        histories: value.histories,
                        requestedSelection: selection,
                        selectionStatus: .unreadable,
                        selectedRecord: nil
                    )
                }
            }
            return DailyTripCalculationSnapshot(
                date: request.date,
                startedAt: range.lowerBound,
                endedAt: range.upperBound,
                captureOrigin: request.captureOrigin,
                entries: entries,
                orphanedSelections: orphanedSelections
            )
        }
    }

    public func deleteTripCalculation(
        _ command: DeleteTripCalculationCommand
    ) throws -> DeleteTripCalculationResult {
        try validateIdentifier(command.tripId)
        try validateIdentifier(command.inputId)
        try validateIdentifier(command.expectedGeneration)
        guard command.expectedDeletionEpoch >= 0 else {
            throw TripStoreError.staleCalculationDeletionEpoch(
                expected: command.expectedDeletionEpoch,
                actual: 0
            )
        }

        return try transaction {
            _ = try requiredTrip(id: command.tripId)
            let context = try requiredCalculationContext(tripId: command.tripId)
            guard context.generation == command.expectedGeneration else {
                throw TripStoreError.staleCalculationGeneration
            }
            let exists = try calculationHistoryExists(
                tripId: command.tripId,
                inputId: command.inputId
            )
            if exists {
                guard context.deletionEpoch == command.expectedDeletionEpoch else {
                    throw TripStoreError.staleCalculationDeletionEpoch(
                        expected: command.expectedDeletionEpoch,
                        actual: context.deletionEpoch
                    )
                }
                guard context.deletionEpoch < Int.max else {
                    throw TripStoreError.calculationDeletionEpochOverflow
                }
                try execute(
                    "DELETE FROM trip_calculation_history WHERE trip_id = ? AND input_id = ?",
                    bindings: [.text(command.tripId), .text(command.inputId)]
                )
                guard sqlite3_changes(database) == 1 else { throw databaseError() }
                let nextEpoch = context.deletionEpoch + 1
                try execute(
                    "UPDATE trip_calculation_contexts SET deletion_epoch = ? WHERE trip_id = ?",
                    bindings: [.int(nextEpoch), .text(command.tripId)]
                )
                guard sqlite3_changes(database) == 1 else { throw databaseError() }
                return DeleteTripCalculationResult(deletionEpoch: nextEpoch, didDelete: true)
            }

            if context.deletionEpoch == command.expectedDeletionEpoch {
                return DeleteTripCalculationResult(
                    deletionEpoch: context.deletionEpoch,
                    didDelete: false
                )
            }
            if command.expectedDeletionEpoch < Int.max,
               context.deletionEpoch == command.expectedDeletionEpoch + 1 {
                return DeleteTripCalculationResult(
                    deletionEpoch: context.deletionEpoch,
                    didDelete: false
                )
            }
            throw TripStoreError.staleCalculationDeletionEpoch(
                expected: command.expectedDeletionEpoch,
                actual: context.deletionEpoch
            )
        }
    }

    public func fetchTripDeletionCommand(id: String) throws -> DeleteTripCommand? {
        try validateDailyIdentifier(id)
        return try deletionGeneration(tripId: id).map {
            DeleteTripCommand(tripId: id, expectedGeneration: $0)
        }
    }

    public func deleteTrip(_ command: DeleteTripCommand) throws {
        try validateDailyIdentifier(command.tripId)
        try validateDailyIdentifier(command.expectedGeneration)
        try transaction {
            guard let generation = try deletionGeneration(tripId: command.tripId) else { return }
            guard exactString(generation, command.expectedGeneration) else {
                throw TripStoreError.staleCalculationGeneration
            }
            try execute("DELETE FROM trips WHERE id = ?", bindings: [.text(command.tripId)])
            guard sqlite3_changes(database) == 1 else { throw databaseError() }
        }
    }

    public func deleteAll() throws {
        try transaction {
            try execute("DELETE FROM trip_route_templates")
            try execute("DELETE FROM trip_route_template_operations")
            try execute("DELETE FROM trip_route_template_tombstones")
            try execute("DELETE FROM trips")
        }
    }

    public func storageCounts() throws -> StoreCounts {
        StoreCounts(
            trips: try scalarInt("SELECT COUNT(*) FROM trips"),
            locationSamples: try scalarInt("SELECT COUNT(*) FROM location_samples"),
            sessionEvents: try scalarInt("SELECT COUNT(*) FROM session_events"),
            segmentRevisions: try scalarInt("SELECT COUNT(*) FROM trip_segment_revisions"),
            segmentAnnotations: try scalarInt("SELECT COUNT(*) FROM trip_segment_annotations"),
            routeTemplates: try scalarInt("SELECT COUNT(*) FROM trip_route_templates"),
            routeTemplateSegments: try scalarInt("SELECT COUNT(*) FROM trip_route_template_segments"),
            routeTemplateOperations: try scalarInt("SELECT COUNT(*) FROM trip_route_template_operations"),
            routeTemplateTombstones: try scalarInt("SELECT COUNT(*) FROM trip_route_template_tombstones"),
            calculationContexts: try scalarInt("SELECT COUNT(*) FROM trip_calculation_contexts"),
            calculationHistories: try scalarInt("SELECT COUNT(*) FROM trip_calculation_history"),
            calculationPayloadBytes: Int(
                try scalarInt64("SELECT COALESCE(SUM(length(payload)), 0) FROM trip_calculation_history")
            )
        )
    }
}

private extension SQLiteTripStore {
    enum Binding {
        case text(String)
        case double(Double)
        case int(Int)
        case blob(Data)
        case null
    }

    static func configure(_ database: OpaquePointer) throws {
        func rawExecute(_ sql: String) throws {
            var errorMessage: UnsafeMutablePointer<CChar>?
            let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
            guard result == SQLITE_OK else {
                let message = errorMessage.map { String(cString: $0) }
                    ?? String(cString: sqlite3_errmsg(database))
                sqlite3_free(errorMessage)
                throw TripStoreError.databaseFailure(message)
            }
        }

        try rawExecute("PRAGMA foreign_keys = ON")
        try rawExecute("PRAGMA busy_timeout = 5000")

        func readVersion() throws -> Int32 {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK,
                  let statement else {
                throw TripStoreError.databaseFailure(String(cString: sqlite3_errmsg(database)))
            }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw TripStoreError.databaseFailure(String(cString: sqlite3_errmsg(database)))
            }
            return sqlite3_column_int(statement, 0)
        }

        try rawExecute("BEGIN IMMEDIATE")
        do {
            let version = try readVersion()
            guard (0...Self.schemaVersion).contains(version) else {
                throw TripStoreError.unsupportedSchemaVersion(version)
            }
            if version < Self.schemaVersion {
                if version == 0 {
                    try createRecordingSchema(rawExecute)
                }
                if version < 2 {
                    try createSegmentSchema(rawExecute)
                }
                if version < 3 {
                    try createRouteTemplateSchema(rawExecute)
                }
                if version < 4 {
                    try createCalculationHistorySchema(rawExecute)
                }
                try rawExecute("PRAGMA user_version = \(Self.schemaVersion)")
            }
            try rawExecute("COMMIT")
        } catch {
            try? rawExecute("ROLLBACK")
            throw error
        }
        try rawExecute("PRAGMA journal_mode = WAL")
    }

    static func createRecordingSchema(_ execute: (String) throws -> Void) throws {
        try execute(
            """
            CREATE TABLE trips (
              id TEXT PRIMARY KEY NOT NULL,
              started_at REAL NOT NULL,
              ended_at REAL,
              state TEXT NOT NULL CHECK (state IN ('recording','interrupted','completed')),
              time_zone TEXT NOT NULL CHECK (time_zone = 'Asia/Seoul'),
              revision INTEGER NOT NULL CHECK (revision > 0),
              recording_mode TEXT NOT NULL CHECK (recording_mode IN ('gps','manual')),
              initial_recording_mode TEXT NOT NULL CHECK (initial_recording_mode IN ('gps','manual')),
              last_checkpoint_at REAL NOT NULL,
              capture_origin TEXT NOT NULL CHECK (capture_origin IN ('device','simulator','ui_test'))
            )
            """
        )
        try execute(
            """
            CREATE UNIQUE INDEX one_unfinished_trip
            ON trips ((1)) WHERE state IN ('recording','interrupted')
            """
        )
        try execute(
            """
            CREATE TABLE location_samples (
              id TEXT PRIMARY KEY NOT NULL,
              trip_id TEXT NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
              observed_at REAL NOT NULL,
              received_at REAL NOT NULL,
              latitude REAL NOT NULL,
              longitude REAL NOT NULL,
              horizontal_accuracy REAL NOT NULL,
              source TEXT NOT NULL CHECK (
                source IN ('core_location_device','core_location_simulator','ui_test','unknown')
              ),
              UNIQUE (trip_id, source, observed_at, latitude, longitude, horizontal_accuracy)
            )
            """
        )
        try execute(
            """
            CREATE TABLE session_events (
              id TEXT PRIMARY KEY NOT NULL,
              trip_id TEXT NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
              occurred_at REAL NOT NULL,
              kind TEXT NOT NULL,
              reason TEXT NOT NULL,
              gap_started_at REAL,
              gap_ended_at REAL,
              rejected_sample_count INTEGER,
              target_recording_mode TEXT CHECK (target_recording_mode IN ('gps','manual'))
            )
            """
        )
        try execute(
            """
            CREATE TABLE append_operations (
              id TEXT PRIMARY KEY NOT NULL,
              trip_id TEXT NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
              committed_at REAL NOT NULL,
              payload_digest TEXT NOT NULL,
              inserted_count INTEGER NOT NULL,
              duplicate_count INTEGER NOT NULL,
              rejected_count INTEGER NOT NULL
            )
            """
        )
    }

    static func createSegmentSchema(_ execute: (String) throws -> Void) throws {
        try execute(
            """
            CREATE TABLE trip_segment_revisions (
              trip_id TEXT NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
              segment_revision INTEGER NOT NULL CHECK (segment_revision > 0),
              operation_id TEXT NOT NULL UNIQUE,
              edited_at REAL NOT NULL,
              payload_digest TEXT NOT NULL,
              trip_revision INTEGER NOT NULL CHECK (trip_revision > 0),
              PRIMARY KEY (trip_id, segment_revision)
            )
            """
        )
        try execute(
            """
            CREATE TABLE trip_segment_annotations (
              trip_id TEXT NOT NULL,
              segment_revision INTEGER NOT NULL,
              id TEXT NOT NULL,
              ordinal INTEGER NOT NULL CHECK (ordinal >= 0),
              started_at REAL NOT NULL,
              ended_at REAL NOT NULL CHECK (ended_at > started_at),
              environment TEXT NOT NULL CHECK (
                environment IN ('outdoor','subway_platform','subway_car','unknown')
              ),
              activity TEXT NOT NULL CHECK (
                activity IN ('walking','running','resting','riding','unknown')
              ),
              line_label TEXT,
              origin_station_label TEXT,
              destination_station_label TEXT,
              is_transfer INTEGER NOT NULL CHECK (is_transfer IN (0, 1)),
              PRIMARY KEY (trip_id, segment_revision, id),
              UNIQUE (trip_id, segment_revision, ordinal),
              FOREIGN KEY (trip_id, segment_revision)
                REFERENCES trip_segment_revisions(trip_id, segment_revision) ON DELETE CASCADE
            )
            """
        )
        try execute(
            """
            CREATE INDEX trip_segment_annotations_timeline
            ON trip_segment_annotations (trip_id, segment_revision, started_at, ended_at, id)
            """
        )
    }

    static func createRouteTemplateSchema(_ execute: (String) throws -> Void) throws {
        try execute(
            """
            CREATE TABLE trip_route_templates (
              id TEXT PRIMARY KEY NOT NULL,
              name TEXT NOT NULL UNIQUE,
              created_at REAL NOT NULL,
              source_duration REAL NOT NULL CHECK (source_duration > 0),
              source_segment_revision INTEGER NOT NULL CHECK (source_segment_revision > 0),
              create_operation_id TEXT NOT NULL UNIQUE
            )
            """
        )
        try execute(
            """
            CREATE TABLE trip_route_template_segments (
              template_id TEXT NOT NULL REFERENCES trip_route_templates(id) ON DELETE CASCADE,
              ordinal INTEGER NOT NULL CHECK (ordinal >= 0),
              start_offset REAL NOT NULL CHECK (start_offset >= 0),
              end_offset REAL NOT NULL CHECK (end_offset > start_offset),
              environment TEXT NOT NULL CHECK (
                environment IN ('outdoor','subway_platform','subway_car','unknown')
              ),
              activity TEXT NOT NULL CHECK (
                activity IN ('walking','running','resting','riding','unknown')
              ),
              line_label TEXT,
              origin_station_label TEXT,
              destination_station_label TEXT,
              is_transfer INTEGER NOT NULL CHECK (is_transfer IN (0, 1)),
              PRIMARY KEY (template_id, ordinal)
            )
            """
        )
        try execute(
            """
            CREATE TABLE trip_route_template_operations (
              operation_id TEXT PRIMARY KEY NOT NULL,
              operation_kind TEXT NOT NULL CHECK (operation_kind IN ('create','delete')),
              template_id TEXT NOT NULL,
              payload_digest TEXT NOT NULL
            )
            """
        )
        try execute(
            """
            CREATE TABLE trip_route_template_tombstones (
              template_id TEXT PRIMARY KEY NOT NULL,
              delete_operation_id TEXT NOT NULL UNIQUE,
              payload_digest TEXT NOT NULL
            )
            """
        )
        try execute(
            """
            CREATE INDEX trip_route_templates_created
            ON trip_route_templates (created_at DESC, name ASC, id ASC)
            """
        )
    }

    static func createCalculationHistorySchema(_ execute: (String) throws -> Void) throws {
        try execute(
            """
            CREATE TABLE trip_calculation_contexts (
              trip_id TEXT PRIMARY KEY NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
              generation TEXT NOT NULL UNIQUE,
              deletion_epoch INTEGER NOT NULL CHECK (deletion_epoch >= 0)
            )
            """
        )
        try execute(
            """
            CREATE TABLE trip_calculation_history (
              trip_id TEXT NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
              input_id TEXT NOT NULL,
              calculation_kind TEXT NOT NULL,
              policy_version TEXT NOT NULL,
              model_version TEXT NOT NULL,
              archive_format TEXT NOT NULL,
              trip_revision INTEGER NOT NULL CHECK (trip_revision > 0),
              segment_revision INTEGER NOT NULL CHECK (segment_revision >= 0),
              trip_started_at REAL NOT NULL,
              trip_ended_at REAL NOT NULL CHECK (trip_ended_at > trip_started_at),
              time_zone TEXT NOT NULL,
              capture_origin TEXT NOT NULL CHECK (capture_origin IN ('device','simulator','ui_test')),
              is_synthetic INTEGER NOT NULL CHECK (is_synthetic IN (0, 1)),
              created_at REAL NOT NULL,
              payload BLOB NOT NULL,
              payload_digest TEXT NOT NULL CHECK (length(payload_digest) = 64),
              PRIMARY KEY (trip_id, input_id)
            )
            """
        )
        try execute(
            """
            CREATE INDEX trip_calculation_history_created
            ON trip_calculation_history (trip_id, created_at DESC, input_id ASC)
            """
        )
        try execute(
            """
            INSERT INTO trip_calculation_contexts (trip_id, generation, deletion_epoch)
            SELECT id, lower(hex(randomblob(16))), 0 FROM trips
            """
        )
    }

    func transaction<T>(_ operation: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try operation()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func readTransaction<T>(_ operation: () throws -> T) throws -> T {
        try execute("BEGIN")
        do {
            let value = try operation()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func execute(_ sql: String, bindings: [Binding] = []) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw databaseError()
        }
    }

    func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw databaseError()
        }
        return statement
    }

    func bind(_ bindings: [Binding], to statement: OpaquePointer) throws {
        for (offset, binding) in bindings.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch binding {
            case let .text(value):
                result = sqlite3_bind_text(
                    statement,
                    index,
                    value,
                    -1,
                    unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                )
            case let .double(value):
                result = sqlite3_bind_double(statement, index, value)
            case let .int(value):
                result = sqlite3_bind_int64(statement, index, sqlite3_int64(value))
            case let .blob(value):
                result = value.withUnsafeBytes { bytes in
                    sqlite3_bind_blob(
                        statement,
                        index,
                        bytes.baseAddress,
                        Int32(bytes.count),
                        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                    )
                }
            case .null:
                result = sqlite3_bind_null(statement, index)
            }
            guard result == SQLITE_OK else { throw databaseError() }
        }
    }

    func databaseError() -> TripStoreError {
        .databaseFailure(String(cString: sqlite3_errmsg(database)))
    }

    func queryTrips(_ sql: String, bindings: [Binding] = []) throws -> [TripRecord] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)
        var values: [TripRecord] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return values }
            guard result == SQLITE_ROW else { throw databaseError() }
            values.append(try decodeTrip(statement))
        }
    }

    func decodeTrip(_ statement: OpaquePointer) throws -> TripRecord {
        let stateRaw = try text(statement, 3, field: "trip.state")
        let modeRaw = try text(statement, 6, field: "trip.recordingMode")
        let originRaw = try text(statement, 8, field: "trip.captureOrigin")
        guard let state = TripState(rawValue: stateRaw) else {
            throw TripStoreError.corruptStoredValue("trip.state")
        }
        guard let mode = RecordingMode(rawValue: modeRaw) else {
            throw TripStoreError.corruptStoredValue("trip.recordingMode")
        }
        guard let origin = CaptureOrigin(rawValue: originRaw) else {
            throw TripStoreError.corruptStoredValue("trip.captureOrigin")
        }
        return TripRecord(
            id: try text(statement, 0, field: "trip.id"),
            startedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
            endedAt: sqlite3_column_type(statement, 2) == SQLITE_NULL
                ? nil
                : Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
            state: state,
            timeZone: try text(statement, 4, field: "trip.timeZone"),
            revision: Int(sqlite3_column_int64(statement, 5)),
            recordingMode: mode,
            lastCheckpointAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 7)),
            captureOrigin: origin
        )
    }

    func trip(id: String) throws -> TripRecord? {
        try queryTrips(
            """
            SELECT id, started_at, ended_at, state, time_zone, revision, recording_mode,
                   last_checkpoint_at, capture_origin
            FROM trips WHERE id = ?
            """,
            bindings: [.text(id)]
        ).first
    }

    func initialRecordingMode(tripId: String) throws -> RecordingMode {
        let statement = try prepare("SELECT initial_recording_mode FROM trips WHERE id = ?")
        defer { sqlite3_finalize(statement) }
        try bind([.text(tripId)], to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw TripStoreError.tripNotFound(tripId)
        }
        let rawValue = try text(statement, 0, field: "trip.initialRecordingMode")
        guard let mode = RecordingMode(rawValue: rawValue) else {
            throw TripStoreError.corruptStoredValue("trip.initialRecordingMode")
        }
        return mode
    }

    func requiredTrip(id: String) throws -> TripRecord {
        guard let value = try trip(id: id) else { throw TripStoreError.tripNotFound(id) }
        return value
    }

    func activeTrip() throws -> TripRecord? {
        try queryTrips(
            """
            SELECT id, started_at, ended_at, state, time_zone, revision, recording_mode,
                   last_checkpoint_at, capture_origin
            FROM trips WHERE state IN ('recording','interrupted') LIMIT 1
            """
        ).first
    }

    func locationSample(id: String) throws -> LocationSampleRecord? {
        let values = try queryLocationSamples(
            """
            SELECT id, trip_id, observed_at, received_at, latitude, longitude,
                   horizontal_accuracy, source
            FROM location_samples WHERE id = ?
            """,
            bindings: [.text(id)]
        )
        return values.first
    }

    func hasOriginalObservation(_ sample: LocationSampleInput, tripId: String) throws -> Bool {
        let statement = try prepare(
            """
            SELECT 1 FROM location_samples
            WHERE trip_id = ? AND source = ? AND observed_at = ? AND latitude = ?
              AND longitude = ? AND horizontal_accuracy = ? LIMIT 1
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind(
            [
                .text(tripId),
                .text(sample.source.rawValue),
                .double(sample.observedAt.timeIntervalSince1970),
                .double(sample.latitude),
                .double(sample.longitude),
                .double(sample.horizontalAccuracy),
            ],
            to: statement
        )
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW || result == SQLITE_DONE else { throw databaseError() }
        return result == SQLITE_ROW
    }

    func locationSamples(tripId: String) throws -> [LocationSampleRecord] {
        try queryLocationSamples(
            """
            SELECT id, trip_id, observed_at, received_at, latitude, longitude,
                   horizontal_accuracy, source
            FROM location_samples WHERE trip_id = ?
            ORDER BY observed_at ASC, received_at ASC, id ASC
            """,
            bindings: [.text(tripId)]
        )
    }

    func queryLocationSamples(
        _ sql: String,
        bindings: [Binding]
    ) throws -> [LocationSampleRecord] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)
        var values: [LocationSampleRecord] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return values }
            guard result == SQLITE_ROW else { throw databaseError() }
            let sourceRaw = try text(statement, 7, field: "location.source")
            guard let source = LocationSource(rawValue: sourceRaw) else {
                throw TripStoreError.corruptStoredValue("location.source")
            }
            values.append(
                LocationSampleRecord(
                    id: try text(statement, 0, field: "location.id"),
                    tripId: try text(statement, 1, field: "location.tripId"),
                    observedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                    receivedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3)),
                    latitude: sqlite3_column_double(statement, 4),
                    longitude: sqlite3_column_double(statement, 5),
                    horizontalAccuracy: sqlite3_column_double(statement, 6),
                    source: source
                )
            )
        }
    }

    func sessionEvent(id: String) throws -> SessionEventRecord? {
        try querySessionEvents(
            """
            SELECT id, trip_id, occurred_at, kind, reason, gap_started_at, gap_ended_at,
                   rejected_sample_count, target_recording_mode
            FROM session_events WHERE id = ?
            """,
            bindings: [.text(id)]
        ).first
    }

    func sessionEvents(tripId: String) throws -> [SessionEventRecord] {
        try querySessionEvents(
            """
            SELECT id, trip_id, occurred_at, kind, reason, gap_started_at, gap_ended_at,
                   rejected_sample_count, target_recording_mode
            FROM session_events WHERE trip_id = ?
            ORDER BY occurred_at ASC, id ASC
            """,
            bindings: [.text(tripId)]
        )
    }

    func querySessionEvents(
        _ sql: String,
        bindings: [Binding]
    ) throws -> [SessionEventRecord] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)
        var values: [SessionEventRecord] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return values }
            guard result == SQLITE_ROW else { throw databaseError() }
            let kindRaw = try text(statement, 3, field: "event.kind")
            let reasonRaw = try text(statement, 4, field: "event.reason")
            guard let kind = SessionEventKind(rawValue: kindRaw) else {
                throw TripStoreError.corruptStoredValue("event.kind")
            }
            guard let reason = SessionEventReason(rawValue: reasonRaw) else {
                throw TripStoreError.corruptStoredValue("event.reason")
            }
            let targetMode: RecordingMode?
            if sqlite3_column_type(statement, 8) == SQLITE_NULL {
                targetMode = nil
            } else {
                let rawTarget = try text(statement, 8, field: "event.targetRecordingMode")
                guard let decodedTarget = RecordingMode(rawValue: rawTarget) else {
                    throw TripStoreError.corruptStoredValue("event.targetRecordingMode")
                }
                targetMode = decodedTarget
            }
            values.append(
                SessionEventRecord(
                    id: try text(statement, 0, field: "event.id"),
                    tripId: try text(statement, 1, field: "event.tripId"),
                    occurredAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                    kind: kind,
                    reason: reason,
                    gapStartedAt: nullableDate(statement, 5),
                    gapEndedAt: nullableDate(statement, 6),
                    rejectedSampleCount: sqlite3_column_type(statement, 7) == SQLITE_NULL
                        ? nil
                        : Int(sqlite3_column_int64(statement, 7)),
                    targetRecordingMode: targetMode
                )
            )
        }
    }

    func insertEvent(tripId: String, input: SessionEventInput) throws -> Bool {
        if let existing = try sessionEvent(id: input.id) {
            guard existing.matches(input, tripId: tripId) else {
                throw TripStoreError.conflictingSessionEvent(input.id)
            }
            return false
        }
        try execute(
            """
            INSERT INTO session_events
              (id, trip_id, occurred_at, kind, reason, gap_started_at, gap_ended_at,
               rejected_sample_count, target_recording_mode)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            bindings: [
                .text(input.id),
                .text(tripId),
                .double(input.occurredAt.timeIntervalSince1970),
                .text(input.kind.rawValue),
                .text(input.reason.rawValue),
                input.gapStartedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                input.gapEndedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                input.rejectedSampleCount.map(Binding.int) ?? .null,
                input.targetRecordingMode.map { .text($0.rawValue) } ?? .null,
            ]
        )
        return true
    }

    func updateCheckpoint(tripId: String, at: Date, incrementRevision: Bool) throws {
        try execute(
            """
            UPDATE trips
            SET last_checkpoint_at = ?, revision = revision + ?
            WHERE id = ?
            """,
            bindings: [
                .double(at.timeIntervalSince1970),
                .int(incrementRevision ? 1 : 0),
                .text(tripId),
            ]
        )
    }

    struct AppendOperation {
        let tripId: String
        let committedAt: Date
        let payloadDigest: String
        let result: LocationAppendResult
    }

    func appendOperation(id: String) throws -> AppendOperation? {
        let statement = try prepare(
            """
            SELECT trip_id, committed_at, payload_digest, inserted_count, duplicate_count, rejected_count
            FROM append_operations WHERE id = ?
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(id)], to: statement)
        let step = sqlite3_step(statement)
        if step == SQLITE_DONE { return nil }
        guard step == SQLITE_ROW else { throw databaseError() }
        return AppendOperation(
            tripId: try text(statement, 0, field: "appendOperation.tripId"),
            committedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
            payloadDigest: try text(statement, 2, field: "appendOperation.payloadDigest"),
            result: LocationAppendResult(
                insertedCount: Int(sqlite3_column_int64(statement, 3)),
                duplicateCount: Int(sqlite3_column_int64(statement, 4)),
                rejectedCount: Int(sqlite3_column_int64(statement, 5))
            )
        )
    }

    func insertAppendOperation(
        id: String,
        tripId: String,
        committedAt: Date,
        payloadDigest: String,
        result: LocationAppendResult
    ) throws {
        try execute(
            """
            INSERT INTO append_operations
              (id, trip_id, committed_at, payload_digest, inserted_count, duplicate_count, rejected_count)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            bindings: [
                .text(id),
                .text(tripId),
                .double(committedAt.timeIntervalSince1970),
                .text(payloadDigest),
                .int(result.insertedCount),
                .int(result.duplicateCount),
                .int(result.rejectedCount),
            ]
        )
    }

    func canonicalAppendPayloadDigest(
        tripId: String,
        samples: [LocationSampleInput],
        committedAt: Date
    ) -> String {
        let canonicalSamples = samples.map { sample in
            canonicalFields([
                sample.id,
                bitPattern(sample.observedAt.timeIntervalSince1970),
                bitPattern(sample.receivedAt.timeIntervalSince1970),
                bitPattern(sample.latitude),
                bitPattern(sample.longitude),
                bitPattern(sample.horizontalAccuracy),
                sample.source.rawValue,
            ])
        }.sorted()
        let canonical = canonicalFields(
            [tripId, bitPattern(committedAt.timeIntervalSince1970), String(samples.count)]
                + canonicalSamples
        )
        return StableSHA256.hexDigest(Data(canonical.utf8))
    }

    func canonicalFields(_ fields: [String]) -> String {
        fields.map { "\($0.utf8.count):\($0)" }.joined()
    }

    func bitPattern(_ value: Double) -> String {
        String(value.bitPattern, radix: 16)
    }

    struct SegmentRevisionMetadata {
        let tripId: String
        let revision: Int
        let operationId: String
        let editedAt: Date
        let payloadDigest: String
        let tripRevision: Int
    }

    func canonicalSegmentCommand(
        _ command: ReplaceTripSegmentsCommand
    ) throws -> ReplaceTripSegmentsCommand {
        let segments = try command.segments.map { segment in
            TripSegmentInput(
                id: segment.id,
                startedAt: canonicalDate(segment.startedAt),
                endedAt: canonicalDate(segment.endedAt),
                environment: segment.environment,
                activity: segment.activity,
                lineLabel: try normalizedSegmentLabel(segment.lineLabel, field: "노선"),
                originStationLabel: try normalizedSegmentLabel(
                    segment.originStationLabel,
                    field: "출발역"
                ),
                destinationStationLabel: try normalizedSegmentLabel(
                    segment.destinationStationLabel,
                    field: "도착역"
                ),
                isTransfer: segment.isTransfer
            )
        }.sorted(by: segmentOrder)
        return ReplaceTripSegmentsCommand(
            tripId: command.tripId,
            operationId: command.operationId,
            expectedSegmentRevision: command.expectedSegmentRevision,
            editedAt: canonicalDate(command.editedAt),
            segments: segments
        )
    }

    func normalizedSegmentLabel(_ label: String?, field: String) throws -> String? {
        guard let label else { return nil }
        let normalized = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        guard normalized.count <= Self.maximumTripSegmentLabelLength,
              !normalized.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw TripStoreError.invalidTripSegmentLabel(field: field)
        }
        return normalized
    }

    func segmentOrder(_ lhs: TripSegmentInput, _ rhs: TripSegmentInput) -> Bool {
        if lhs.startedAt != rhs.startedAt { return lhs.startedAt < rhs.startedAt }
        if lhs.endedAt != rhs.endedAt { return lhs.endedAt < rhs.endedAt }
        return lhs.id < rhs.id
    }

    func validateSegmentEditableTrip(_ trip: TripRecord) throws -> Date {
        guard trip.state == .completed else {
            throw TripStoreError.segmentEditingRequiresCompletedTrip(actual: trip.state)
        }
        guard let endedAt = trip.endedAt, endedAt > trip.startedAt else {
            throw TripStoreError.segmentEditingRequiresPositiveDuration
        }
        return endedAt
    }

    func validateSegments(_ segments: [TripSegmentInput], within tripRange: Range<Date>) throws {
        var ids = Set<String>()
        var previous: TripSegmentInput?
        for segment in segments {
            try validateIdentifier(segment.id)
            guard ids.insert(segment.id).inserted else {
                throw TripStoreError.duplicateTripSegmentIdentifier(segment.id)
            }
            try validateFinite(segment.startedAt)
            try validateFinite(segment.endedAt)
            guard segment.endedAt > segment.startedAt else {
                throw TripStoreError.invalidTripSegmentRange(segment.id)
            }
            guard segment.startedAt >= tripRange.lowerBound,
                  segment.endedAt <= tripRange.upperBound else {
                throw TripStoreError.tripSegmentOutsideTrip(segment.id)
            }
            if let previous, segment.startedAt < previous.endedAt {
                throw TripStoreError.overlappingTripSegments(previous.id, segment.id)
            }
            previous = segment
        }
    }

    func canonicalSegmentPayloadDigest(_ command: ReplaceTripSegmentsCommand) -> String {
        let segmentFields = command.segments.map { segment in
            canonicalFields([
                segment.id,
                bitPattern(segment.startedAt.timeIntervalSince1970),
                bitPattern(segment.endedAt.timeIntervalSince1970),
                segment.environment.rawValue,
                segment.activity.rawValue,
                optionalCanonicalField(segment.lineLabel),
                optionalCanonicalField(segment.originStationLabel),
                optionalCanonicalField(segment.destinationStationLabel),
                segment.isTransfer ? "1" : "0",
            ])
        }
        let canonical = canonicalFields(
            [
                command.tripId,
                String(command.expectedSegmentRevision),
                bitPattern(command.editedAt.timeIntervalSince1970),
                String(command.segments.count),
            ] + segmentFields
        )
        return StableSHA256.hexDigest(Data(canonical.utf8))
    }

    func optionalCanonicalField(_ value: String?) -> String {
        value.map { canonicalFields(["some", $0]) } ?? canonicalFields(["none"])
    }

    func segmentRevision(operationId: String) throws -> SegmentRevisionMetadata? {
        try querySegmentRevisions(
            """
            SELECT trip_id, segment_revision, operation_id, edited_at, payload_digest, trip_revision
            FROM trip_segment_revisions WHERE operation_id = ?
            """,
            bindings: [.text(operationId)]
        ).first
    }

    func latestSegmentRevision(tripId: String) throws -> SegmentRevisionMetadata? {
        try querySegmentRevisions(
            """
            SELECT trip_id, segment_revision, operation_id, edited_at, payload_digest, trip_revision
            FROM trip_segment_revisions WHERE trip_id = ?
            ORDER BY segment_revision DESC LIMIT 1
            """,
            bindings: [.text(tripId)]
        ).first
    }

    func segmentRevision(tripId: String, revision: Int) throws -> SegmentRevisionMetadata? {
        try querySegmentRevisions(
            """
            SELECT trip_id, segment_revision, operation_id, edited_at, payload_digest, trip_revision
            FROM trip_segment_revisions WHERE trip_id = ? AND segment_revision = ?
            """,
            bindings: [.text(tripId), .int(revision)]
        ).first
    }

    func segmentRevisions(tripId: String) throws -> [SegmentRevisionMetadata] {
        try querySegmentRevisions(
            """
            SELECT trip_id, segment_revision, operation_id, edited_at, payload_digest, trip_revision
            FROM trip_segment_revisions WHERE trip_id = ?
            ORDER BY segment_revision ASC
            """,
            bindings: [.text(tripId)]
        )
    }

    func querySegmentRevisions(
        _ sql: String,
        bindings: [Binding]
    ) throws -> [SegmentRevisionMetadata] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)
        var values: [SegmentRevisionMetadata] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return values }
            guard result == SQLITE_ROW else { throw databaseError() }
            values.append(
                SegmentRevisionMetadata(
                    tripId: try text(statement, 0, field: "segmentRevision.tripId"),
                    revision: Int(sqlite3_column_int64(statement, 1)),
                    operationId: try text(statement, 2, field: "segmentRevision.operationId"),
                    editedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3)),
                    payloadDigest: try text(statement, 4, field: "segmentRevision.payloadDigest"),
                    tripRevision: Int(sqlite3_column_int64(statement, 5))
                )
            )
        }
    }

    func insertSegmentRevision(
        tripId: String,
        revision: Int,
        operationId: String,
        editedAt: Date,
        payloadDigest: String,
        tripRevision: Int
    ) throws {
        try execute(
            """
            INSERT INTO trip_segment_revisions
              (trip_id, segment_revision, operation_id, edited_at, payload_digest, trip_revision)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            bindings: [
                .text(tripId),
                .int(revision),
                .text(operationId),
                .double(editedAt.timeIntervalSince1970),
                .text(payloadDigest),
                .int(tripRevision),
            ]
        )
    }

    func insertSegments(
        _ segments: [TripSegmentInput],
        tripId: String,
        revision: Int
    ) throws {
        for (ordinal, segment) in segments.enumerated() {
            try execute(
                """
                INSERT INTO trip_segment_annotations
                  (trip_id, segment_revision, id, ordinal, started_at, ended_at,
                   environment, activity, line_label, origin_station_label,
                   destination_station_label, is_transfer)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                bindings: [
                    .text(tripId),
                    .int(revision),
                    .text(segment.id),
                    .int(ordinal),
                    .double(segment.startedAt.timeIntervalSince1970),
                    .double(segment.endedAt.timeIntervalSince1970),
                    .text(segment.environment.rawValue),
                    .text(segment.activity.rawValue),
                    segment.lineLabel.map(Binding.text) ?? .null,
                    segment.originStationLabel.map(Binding.text) ?? .null,
                    segment.destinationStationLabel.map(Binding.text) ?? .null,
                    .int(segment.isTransfer ? 1 : 0),
                ]
            )
        }
    }

    func segments(tripId: String, revision: Int) throws -> [TripSegmentRecord] {
        let statement = try prepare(
            """
            SELECT id, started_at, ended_at, environment, activity, line_label,
                   origin_station_label, destination_station_label, is_transfer
            FROM trip_segment_annotations
            WHERE trip_id = ? AND segment_revision = ?
            ORDER BY ordinal ASC
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(tripId), .int(revision)], to: statement)
        var values: [TripSegmentRecord] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return values }
            guard result == SQLITE_ROW else { throw databaseError() }
            let environmentRaw = try text(statement, 3, field: "segment.environment")
            let activityRaw = try text(statement, 4, field: "segment.activity")
            guard let environment = TripSegmentEnvironment(rawValue: environmentRaw) else {
                throw TripStoreError.corruptStoredValue("segment.environment")
            }
            guard let activity = TripSegmentActivity(rawValue: activityRaw) else {
                throw TripStoreError.corruptStoredValue("segment.activity")
            }
            values.append(
                TripSegmentRecord(
                    id: try text(statement, 0, field: "segment.id"),
                    startedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                    endedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                    environment: environment,
                    activity: activity,
                    lineLabel: optionalText(statement, 5),
                    originStationLabel: optionalText(statement, 6),
                    destinationStationLabel: optionalText(statement, 7),
                    isTransfer: sqlite3_column_int64(statement, 8) == 1
                )
            )
        }
    }

    func requiredSegmentSnapshot(tripId: String, revision: Int) throws -> TripSegmentSnapshot {
        let trip = try requiredTrip(id: tripId)
        let endedAt = try validateSegmentEditableTrip(trip)
        guard let metadata = try segmentRevision(tripId: tripId, revision: revision) else {
            throw TripStoreError.corruptStoredValue("segmentRevision")
        }
        let records = try segments(tripId: tripId, revision: revision)
        return TripSegmentSnapshot(
            tripId: tripId,
            revision: revision,
            tripRevision: metadata.tripRevision,
            tripStartedAt: trip.startedAt,
            tripEndedAt: endedAt,
            editedAt: metadata.editedAt,
            segments: records,
            timeline: makeSegmentTimeline(
                tripStartedAt: trip.startedAt,
                tripEndedAt: endedAt,
                segments: records
            )
        )
    }

    func baselineSegmentSnapshot(
        trip: TripRecord,
        tripRevision: Int? = nil
    ) throws -> TripSegmentSnapshot {
        let endedAt = try validateSegmentEditableTrip(trip)
        return TripSegmentSnapshot(
            tripId: trip.id,
            revision: 0,
            tripRevision: tripRevision ?? trip.revision,
            tripStartedAt: trip.startedAt,
            tripEndedAt: endedAt,
            editedAt: nil,
            segments: [],
            timeline: makeSegmentTimeline(
                tripStartedAt: trip.startedAt,
                tripEndedAt: endedAt,
                segments: []
            )
        )
    }

    func makeSegmentTimeline(
        tripStartedAt: Date,
        tripEndedAt: Date,
        segments: [TripSegmentRecord]
    ) -> [TripSegmentTimelineEntry] {
        var timeline: [TripSegmentTimelineEntry] = []
        var cursor = tripStartedAt
        for segment in segments {
            if cursor < segment.startedAt {
                timeline.append(unknownTimelineEntry(startedAt: cursor, endedAt: segment.startedAt))
            }
            timeline.append(
                TripSegmentTimelineEntry(
                    id: "confirmed:\(segment.id)",
                    confirmedSegmentId: segment.id,
                    startedAt: segment.startedAt,
                    endedAt: segment.endedAt,
                    environment: segment.environment,
                    activity: segment.activity,
                    lineLabel: segment.lineLabel,
                    originStationLabel: segment.originStationLabel,
                    destinationStationLabel: segment.destinationStationLabel,
                    isTransfer: segment.isTransfer,
                    source: .userConfirmed
                )
            )
            cursor = segment.endedAt
        }
        if cursor < tripEndedAt {
            timeline.append(unknownTimelineEntry(startedAt: cursor, endedAt: tripEndedAt))
        }
        return timeline
    }

    func unknownTimelineEntry(startedAt: Date, endedAt: Date) -> TripSegmentTimelineEntry {
        TripSegmentTimelineEntry(
            id: "unknown:\(bitPattern(startedAt.timeIntervalSince1970)):\(bitPattern(endedAt.timeIntervalSince1970))",
            confirmedSegmentId: nil,
            startedAt: startedAt,
            endedAt: endedAt,
            environment: .unknown,
            activity: .unknown,
            source: .unknownComplement
        )
    }

    enum RouteTemplateOperationKind: String {
        case create
        case delete
    }

    struct RouteTemplateOperationMetadata {
        let id: String
        let kind: RouteTemplateOperationKind
        let templateId: String
        let payloadDigest: String
    }

    func canonicalRouteTemplateCreateCommand(
        _ command: CreateTripRouteTemplateCommand
    ) throws -> CreateTripRouteTemplateCommand {
        let name = command.name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        guard !name.isEmpty,
              name.count <= Self.maximumRouteTemplateNameLength,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw TripStoreError.invalidRouteTemplateName
        }
        return CreateTripRouteTemplateCommand(
            templateId: command.templateId,
            operationId: command.operationId,
            name: name,
            createdAt: canonicalDate(command.createdAt),
            sourceTripId: command.sourceTripId,
            expectedSourceSegmentRevision: command.expectedSourceSegmentRevision
        )
    }

    func canonicalRouteTemplateCreateDigest(_ command: CreateTripRouteTemplateCommand) -> String {
        let canonical = canonicalFields([
            command.templateId,
            command.name,
            bitPattern(command.createdAt.timeIntervalSince1970),
            command.sourceTripId,
            String(command.expectedSourceSegmentRevision),
        ])
        return StableSHA256.hexDigest(Data(canonical.utf8))
    }

    func canonicalRouteTemplateDeleteDigest(_ command: DeleteTripRouteTemplateCommand) -> String {
        let canonical = canonicalFields([
            command.templateId,
            bitPattern(command.deletedAt.timeIntervalSince1970),
        ])
        return StableSHA256.hexDigest(Data(canonical.utf8))
    }

    func validateRouteTemplateSegments(
        _ segments: [TripRouteTemplateSegment],
        sourceDuration: TimeInterval
    ) throws {
        guard sourceDuration.isFinite, sourceDuration > 0 else {
            throw TripStoreError.corruptStoredValue("routeTemplate.sourceDuration")
        }
        guard !segments.isEmpty else { throw TripStoreError.routeTemplateRequiresSegments }
        guard segments.count <= Self.maximumTripSegmentCount else {
            throw TripStoreError.tooManyTripSegments(maximum: Self.maximumTripSegmentCount)
        }
        var previousEnd: TimeInterval?
        for (expectedOrdinal, segment) in segments.enumerated() {
            guard segment.ordinal == expectedOrdinal,
                  segment.startOffset.isFinite,
                  segment.endOffset.isFinite,
                  segment.startOffset >= 0,
                  segment.endOffset > segment.startOffset,
                  segment.endOffset <= sourceDuration,
                  previousEnd.map({ segment.startOffset >= $0 }) ?? true else {
                throw TripStoreError.corruptStoredValue("routeTemplate.segmentRange")
            }
            previousEnd = segment.endOffset
        }
    }

    func routeTemplateOperation(id: String) throws -> RouteTemplateOperationMetadata? {
        let statement = try prepare(
            """
            SELECT operation_id, operation_kind, template_id, payload_digest
            FROM trip_route_template_operations WHERE operation_id = ?
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(id)], to: statement)
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw databaseError() }
        let rawKind = try text(statement, 1, field: "routeTemplateOperation.kind")
        guard let kind = RouteTemplateOperationKind(rawValue: rawKind) else {
            throw TripStoreError.corruptStoredValue("routeTemplateOperation.kind")
        }
        return RouteTemplateOperationMetadata(
            id: try text(statement, 0, field: "routeTemplateOperation.id"),
            kind: kind,
            templateId: try text(statement, 2, field: "routeTemplateOperation.templateId"),
            payloadDigest: try text(statement, 3, field: "routeTemplateOperation.payloadDigest")
        )
    }

    func insertRouteTemplateOperation(
        id: String,
        kind: RouteTemplateOperationKind,
        templateId: String,
        payloadDigest: String
    ) throws {
        try execute(
            """
            INSERT INTO trip_route_template_operations
              (operation_id, operation_kind, template_id, payload_digest)
            VALUES (?, ?, ?, ?)
            """,
            bindings: [
                .text(id),
                .text(kind.rawValue),
                .text(templateId),
                .text(payloadDigest),
            ]
        )
    }

    func routeTemplateTombstoneExists(id: String) throws -> Bool {
        let statement = try prepare(
            "SELECT 1 FROM trip_route_template_tombstones WHERE template_id = ? LIMIT 1"
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(id)], to: statement)
        let result = sqlite3_step(statement)
        if result == SQLITE_ROW { return true }
        guard result == SQLITE_DONE else { throw databaseError() }
        return false
    }

    func routeTemplateNameExists(_ name: String) throws -> Bool {
        let statement = try prepare(
            "SELECT 1 FROM trip_route_templates WHERE name = ? LIMIT 1"
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(name)], to: statement)
        let result = sqlite3_step(statement)
        if result == SQLITE_ROW { return true }
        guard result == SQLITE_DONE else { throw databaseError() }
        return false
    }

    func insertRouteTemplate(
        command: CreateTripRouteTemplateCommand,
        sourceDuration: TimeInterval,
        segments: [TripRouteTemplateSegment]
    ) throws {
        try execute(
            """
            INSERT INTO trip_route_templates
              (id, name, created_at, source_duration, source_segment_revision, create_operation_id)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            bindings: [
                .text(command.templateId),
                .text(command.name),
                .double(command.createdAt.timeIntervalSince1970),
                .double(sourceDuration),
                .int(command.expectedSourceSegmentRevision),
                .text(command.operationId),
            ]
        )
        for segment in segments {
            try execute(
                """
                INSERT INTO trip_route_template_segments
                  (template_id, ordinal, start_offset, end_offset, environment, activity,
                   line_label, origin_station_label, destination_station_label, is_transfer)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                bindings: [
                    .text(command.templateId),
                    .int(segment.ordinal),
                    .double(segment.startOffset),
                    .double(segment.endOffset),
                    .text(segment.environment.rawValue),
                    .text(segment.activity.rawValue),
                    segment.lineLabel.map(Binding.text) ?? .null,
                    segment.originStationLabel.map(Binding.text) ?? .null,
                    segment.destinationStationLabel.map(Binding.text) ?? .null,
                    .int(segment.isTransfer ? 1 : 0),
                ]
            )
        }
    }

    func routeTemplate(id: String) throws -> TripRouteTemplate? {
        let statement = try prepare(
            """
            SELECT id, name, created_at, source_duration, source_segment_revision
            FROM trip_route_templates WHERE id = ?
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(id)], to: statement)
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw databaseError() }
        let templateId = try text(statement, 0, field: "routeTemplate.id")
        let segments = try routeTemplateSegments(templateId: templateId)
        let template = TripRouteTemplate(
            id: templateId,
            name: try text(statement, 1, field: "routeTemplate.name"),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
            sourceDuration: sqlite3_column_double(statement, 3),
            sourceSegmentRevision: Int(sqlite3_column_int64(statement, 4)),
            segments: segments
        )
        try validateRouteTemplateSegments(segments, sourceDuration: template.sourceDuration)
        return template
    }

    func requiredRouteTemplate(id: String) throws -> TripRouteTemplate {
        guard let template = try routeTemplate(id: id) else {
            if try routeTemplateTombstoneExists(id: id) {
                throw TripStoreError.routeTemplateDeleted(id)
            }
            throw TripStoreError.routeTemplateNotFound(id)
        }
        return template
    }

    func routeTemplateSegments(templateId: String) throws -> [TripRouteTemplateSegment] {
        let statement = try prepare(
            """
            SELECT ordinal, start_offset, end_offset, environment, activity, line_label,
                   origin_station_label, destination_station_label, is_transfer
            FROM trip_route_template_segments
            WHERE template_id = ? ORDER BY ordinal ASC
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(templateId)], to: statement)
        var segments: [TripRouteTemplateSegment] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return segments }
            guard result == SQLITE_ROW else { throw databaseError() }
            let environmentRaw = try text(statement, 3, field: "routeTemplateSegment.environment")
            let activityRaw = try text(statement, 4, field: "routeTemplateSegment.activity")
            guard let environment = TripSegmentEnvironment(rawValue: environmentRaw),
                  let activity = TripSegmentActivity(rawValue: activityRaw) else {
                throw TripStoreError.corruptStoredValue("routeTemplateSegment.classification")
            }
            segments.append(
                TripRouteTemplateSegment(
                    ordinal: Int(sqlite3_column_int64(statement, 0)),
                    startOffset: sqlite3_column_double(statement, 1),
                    endOffset: sqlite3_column_double(statement, 2),
                    environment: environment,
                    activity: activity,
                    lineLabel: optionalText(statement, 5),
                    originStationLabel: optionalText(statement, 6),
                    destinationStationLabel: optionalText(statement, 7),
                    isTransfer: sqlite3_column_int64(statement, 8) == 1
                )
            )
        }
    }

    func routeTemplateSummaries() throws -> [TripRouteTemplateSummary] {
        let statement = try prepare(
            """
            SELECT t.id, t.name, t.created_at, t.source_duration, t.source_segment_revision,
                   COUNT(s.ordinal)
            FROM trip_route_templates t
            LEFT JOIN trip_route_template_segments s ON s.template_id = t.id
            GROUP BY t.id
            ORDER BY t.created_at DESC, t.id ASC
            """
        )
        defer { sqlite3_finalize(statement) }
        var templates: [TripRouteTemplateSummary] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return templates }
            guard result == SQLITE_ROW else { throw databaseError() }
            let segmentCount = Int(sqlite3_column_int64(statement, 5))
            guard segmentCount > 0, segmentCount <= Self.maximumTripSegmentCount else {
                throw TripStoreError.corruptStoredValue("routeTemplate.segmentCount")
            }
            templates.append(
                TripRouteTemplateSummary(
                    id: try text(statement, 0, field: "routeTemplate.id"),
                    name: try text(statement, 1, field: "routeTemplate.name"),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                    sourceDuration: sqlite3_column_double(statement, 3),
                    sourceSegmentRevision: Int(sqlite3_column_int64(statement, 4)),
                    segmentCount: segmentCount
                )
            )
        }
    }

    func validateCalculationCommand(_ command: SaveTripCalculationCommand) throws {
        try validateIdentifier(command.tripId)
        try validateIdentifier(command.inputId)
        try validateIdentifier(command.expectedGeneration)
        try validateCalculationMetadata(command.policyVersion, field: "calculation.policyVersion")
        try validateCalculationMetadata(command.modelVersion, field: "calculation.modelVersion")
        guard command.expectedDeletionEpoch >= 0,
              command.expectedTripRevision > 0,
              command.expectedSegmentRevision >= 0 else {
            throw TripStoreError.calculationTripSnapshotMismatch
        }
        try validateFinite(command.expectedTripStartedAt)
        try validateFinite(command.expectedTripEndedAt)
        try validateFinite(command.createdAt)
        guard command.expectedTripEndedAt > command.expectedTripStartedAt,
              command.expectedTimeZone == Self.supportedTimeZone else {
            throw TripStoreError.calculationTripSnapshotMismatch
        }
        guard !command.archive.isEmpty,
              command.archive.count <= Self.maximumCalculationArchiveBytes else {
            throw TripStoreError.calculationArchiveTooLarge(
                maximumBytes: Self.maximumCalculationArchiveBytes
            )
        }
    }

    func validateCalculationMetadata(_ value: String, field: String) throws {
        guard !value.isEmpty,
              value.utf8.count <= 128,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw TripStoreError.corruptStoredValue(field)
        }
    }

    func requiredCalculationContext(tripId: String) throws -> TripCalculationContext {
        let statement = try prepare(
            "SELECT generation, deletion_epoch FROM trip_calculation_contexts WHERE trip_id = ?"
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(tripId)], to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw TripStoreError.corruptStoredValue("calculation.context")
        }
        let generation = try text(statement, 0, field: "calculation.generation")
        let epoch64 = sqlite3_column_int64(statement, 1)
        guard !generation.isEmpty, epoch64 >= 0, epoch64 <= Int64(Int.max) else {
            throw TripStoreError.corruptStoredValue("calculation.context")
        }
        return TripCalculationContext(
            tripId: tripId,
            generation: generation,
            deletionEpoch: Int(epoch64)
        )
    }

    func deletionGeneration(tripId: String) throws -> String? {
        let statement = try prepare(
            """
            SELECT c.generation
            FROM trips t
            LEFT JOIN trip_calculation_contexts c ON c.trip_id = t.id
            WHERE t.id = ?
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(tripId)], to: statement)
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw databaseError() }
        return try strictDailyText(statement, 0, field: "calculation.generation")
    }

    func calculationHeaders(
        tripId: String,
        limit: Int? = nil
    ) throws -> [TripCalculationHistoryHeader] {
        let limitClause = limit.map { " LIMIT \(max(0, $0))" } ?? ""
        let statement = try prepare(
            """
            SELECT input_id, trip_id, calculation_kind, policy_version, model_version,
                   archive_format, trip_revision, segment_revision, trip_started_at,
                   trip_ended_at, time_zone, capture_origin, is_synthetic, created_at,
                   length(payload), payload_digest
            FROM trip_calculation_history WHERE trip_id = ?
            ORDER BY created_at DESC, input_id ASC
            """ + limitClause
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(tripId)], to: statement)
        var values: [TripCalculationHistoryHeader] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return values }
            guard result == SQLITE_ROW else { throw databaseError() }
            values.append(try decodeCalculationHeader(statement))
        }
    }

    func calculationRecord(
        tripId: String,
        inputId: String
    ) throws -> TripCalculationHistoryRecord? {
        let statement = try prepare(
            """
            SELECT input_id, trip_id, calculation_kind, policy_version, model_version,
                   archive_format, trip_revision, segment_revision, trip_started_at,
                   trip_ended_at, time_zone, capture_origin, is_synthetic, created_at,
                   length(payload), payload_digest, payload
            FROM trip_calculation_history WHERE trip_id = ? AND input_id = ?
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(tripId), .text(inputId)], to: statement)
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw databaseError() }
        let header = try decodeCalculationHeader(statement)
        guard header.payloadByteCount <= Self.maximumCalculationArchiveBytes else {
            throw TripStoreError.calculationArchiveTooLarge(
                maximumBytes: Self.maximumCalculationArchiveBytes
            )
        }
        let archive = try blob(statement, 16, field: "calculation.payload")
        guard archive.count == header.payloadByteCount,
              StableSHA256.hexDigest(archive) == header.payloadDigest else {
            throw TripStoreError.corruptStoredValue("calculation.payloadDigest")
        }
        return TripCalculationHistoryRecord(header: header, archive: archive)
    }

    func decodeCalculationHeader(_ statement: OpaquePointer) throws -> TripCalculationHistoryHeader {
        let kindRaw = try text(statement, 2, field: "calculation.kind")
        let archiveRaw = try text(statement, 5, field: "calculation.archiveFormat")
        let originRaw = try text(statement, 11, field: "calculation.captureOrigin")
        guard let captureOrigin = CaptureOrigin(rawValue: originRaw) else {
            throw TripStoreError.corruptStoredValue("calculation.header")
        }
        let tripRevision64 = sqlite3_column_int64(statement, 6)
        let segmentRevision64 = sqlite3_column_int64(statement, 7)
        let synthetic64 = sqlite3_column_int64(statement, 12)
        let byteCount64 = sqlite3_column_int64(statement, 14)
        let startedAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 8))
        let endedAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 9))
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 13))
        guard tripRevision64 > 0,
              tripRevision64 <= Int64(Int.max),
              segmentRevision64 >= 0,
              segmentRevision64 <= Int64(Int.max),
              synthetic64 == 0 || synthetic64 == 1,
              byteCount64 >= 0,
              byteCount64 <= Int64(Int.max),
              startedAt.timeIntervalSince1970.isFinite,
              endedAt.timeIntervalSince1970.isFinite,
              createdAt.timeIntervalSince1970.isFinite,
              endedAt > startedAt else {
            throw TripStoreError.corruptStoredValue("calculation.header")
        }
        let policyVersion = try text(statement, 3, field: "calculation.policyVersion")
        let modelVersion = try text(statement, 4, field: "calculation.modelVersion")
        try validateCalculationMetadata(policyVersion, field: "calculation.policyVersion")
        try validateCalculationMetadata(modelVersion, field: "calculation.modelVersion")
        let digest = try text(statement, 15, field: "calculation.payloadDigest")
        return TripCalculationHistoryHeader(
            inputId: try text(statement, 0, field: "calculation.inputId"),
            tripId: try text(statement, 1, field: "calculation.tripId"),
            kind: kindRaw,
            policyVersion: policyVersion,
            modelVersion: modelVersion,
            archiveFormat: archiveRaw,
            tripRevision: Int(tripRevision64),
            segmentRevision: Int(segmentRevision64),
            tripStartedAt: startedAt,
            tripEndedAt: endedAt,
            timeZone: try text(statement, 10, field: "calculation.timeZone"),
            captureOrigin: captureOrigin,
            isSynthetic: synthetic64 == 1,
            createdAt: createdAt,
            payloadByteCount: Int(byteCount64),
            payloadDigest: digest
        )
    }

    func calculationRecord(
        _ record: TripCalculationHistoryRecord,
        matches command: SaveTripCalculationCommand,
        digest: String
    ) -> Bool {
        let header = record.header
        return header.inputId == command.inputId
            && header.tripId == command.tripId
            && header.kind == command.kind.rawValue
            && header.policyVersion == command.policyVersion
            && header.modelVersion == command.modelVersion
            && header.archiveFormat == command.archiveFormat.rawValue
            && header.tripRevision == command.expectedTripRevision
            && header.segmentRevision == command.expectedSegmentRevision
            && header.tripStartedAt == command.expectedTripStartedAt
            && header.tripEndedAt == command.expectedTripEndedAt
            && header.timeZone == command.expectedTimeZone
            && header.captureOrigin == command.expectedCaptureOrigin
            && header.isSynthetic == command.isSynthetic
            && header.payloadByteCount == command.archive.count
            && header.payloadDigest == digest
            && record.archive == command.archive
    }

    func calculationHistoryExists(tripId: String, inputId: String) throws -> Bool {
        let statement = try prepare(
            "SELECT 1 FROM trip_calculation_history WHERE trip_id = ? AND input_id = ? LIMIT 1"
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(tripId), .text(inputId)], to: statement)
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW || result == SQLITE_DONE else { throw databaseError() }
        return result == SQLITE_ROW
    }

    func captureEpoch(for tripId: String, fallback: Date) throws -> Date {
        let statement = try prepare(
            """
            SELECT MAX(occurred_at) FROM session_events
            WHERE trip_id = ? AND (
              kind IN ('started','resumed') OR
              (kind = 'recording_mode_changed' AND reason = 'authorization_granted')
            )
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(tripId)], to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { throw databaseError() }
        guard sqlite3_column_type(statement, 0) != SQLITE_NULL else { return fallback }
        return Date(timeIntervalSince1970: sqlite3_column_double(statement, 0))
    }

    func dailyTripReportRange(date: String) throws -> Range<Date> {
        let dateBytes = Array(date.utf8)
        guard dateBytes.count == 10,
              dateBytes.enumerated().allSatisfy({ index, byte in
                  index == 4 || index == 7
                      ? byte == 45
                      : (48...57).contains(byte)
              }),
              let timeZone = TimeZone(identifier: Self.supportedTimeZone) else {
            throw TripStoreError.invalidDailyTripReportRange
        }
        let parts = date.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            throw TripStoreError.invalidDailyTripReportRange
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(
            calendar: calendar,
            timeZone: timeZone,
            year: year,
            month: month,
            day: day,
            hour: 0,
            minute: 0,
            second: 0
        )
        guard let candidate = calendar.date(from: components),
              calendar.dateComponents([.year, .month, .day], from: candidate).year == year,
              calendar.dateComponents([.year, .month, .day], from: candidate).month == month,
              calendar.dateComponents([.year, .month, .day], from: candidate).day == day,
              let interval = calendar.dateInterval(of: .day, for: candidate),
              interval.start < interval.end else {
            throw TripStoreError.invalidDailyTripReportRange
        }
        return canonicalDate(interval.start)..<canonicalDate(interval.end)
    }

    func validateDailyCompletedTripMetadata(captureOrigin: CaptureOrigin) throws {
        let statement = try prepare(
            """
            SELECT id, started_at, ended_at, time_zone, revision, recording_mode,
                   last_checkpoint_at
            FROM trips
            WHERE state = ? AND capture_origin = ?
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind(
            [.text(TripState.completed.rawValue), .text(captureOrigin.rawValue)],
            to: statement
        )
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return }
            guard result == SQLITE_ROW else { throw databaseError() }
            let startType = sqlite3_column_type(statement, 1)
            let endType = sqlite3_column_type(statement, 2)
            let checkpointType = sqlite3_column_type(statement, 6)
            guard sqlite3_column_type(statement, 0) == SQLITE_TEXT,
                  startType == SQLITE_FLOAT || startType == SQLITE_INTEGER,
                  endType == SQLITE_FLOAT || endType == SQLITE_INTEGER,
                  sqlite3_column_type(statement, 3) == SQLITE_TEXT,
                  sqlite3_column_type(statement, 4) == SQLITE_INTEGER,
                  sqlite3_column_type(statement, 5) == SQLITE_TEXT,
                  checkpointType == SQLITE_FLOAT || checkpointType == SQLITE_INTEGER else {
                throw TripStoreError.corruptStoredValue("dailyTripReport.trip")
            }
            let id = try strictDailyText(statement, 0, field: "dailyTripReport.trip.id")
            let startedAt = sqlite3_column_double(statement, 1)
            let endedAt = sqlite3_column_double(statement, 2)
            let timeZone = try strictDailyText(
                statement,
                3,
                field: "dailyTripReport.trip.timeZone"
            )
            let revision = sqlite3_column_int64(statement, 4)
            let recordingMode = try strictDailyText(
                statement,
                5,
                field: "dailyTripReport.trip.recordingMode"
            )
            let checkpoint = sqlite3_column_double(statement, 6)
            guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  startedAt.isFinite,
                  endedAt.isFinite,
                  endedAt >= startedAt,
                  timeZone == Self.supportedTimeZone,
                  revision > 0,
                  recordingMode == RecordingMode.gps.rawValue
                    || recordingMode == RecordingMode.manual.rawValue,
                  checkpoint.isFinite else {
                throw TripStoreError.corruptStoredValue("dailyTripReport.trip")
            }
        }
    }

    func dailyCalculationContext(tripId: String) throws -> TripCalculationContext {
        let statement = try prepare(
            "SELECT generation, deletion_epoch FROM trip_calculation_contexts WHERE trip_id = ?"
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(tripId)], to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW,
              sqlite3_column_type(statement, 0) == SQLITE_TEXT,
              sqlite3_column_type(statement, 1) == SQLITE_INTEGER else {
            throw TripStoreError.corruptStoredValue("dailyTripReport.calculationContext")
        }
        let generation = try strictDailyText(
            statement,
            0,
            field: "dailyTripReport.calculationContext.generation"
        )
        let epoch = sqlite3_column_int64(statement, 1)
        guard !generation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              epoch >= 0,
              epoch <= Int64(Int.max) else {
            throw TripStoreError.corruptStoredValue("dailyTripReport.calculationContext")
        }
        return TripCalculationContext(
            tripId: tripId,
            generation: generation,
            deletionEpoch: Int(epoch)
        )
    }

    func validateDailyCalculationText(tripId: String) throws {
        let statement = try prepare(
            """
            SELECT input_id, trip_id, calculation_kind, policy_version, model_version,
                   archive_format, time_zone, capture_origin, payload_digest
            FROM trip_calculation_history WHERE trip_id = ?
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(tripId)], to: statement)
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return }
            guard result == SQLITE_ROW else { throw databaseError() }
            for index in 0..<9 {
                _ = try strictDailyText(
                    statement,
                    Int32(index),
                    field: "dailyTripReport.calculationHeader"
                )
            }
        }
    }

    func dailySegmentRevision(
        tripId: String,
        currentTripRevision: Int
    ) throws -> Int {
        let statement = try prepare(
            """
            SELECT segment_revision, operation_id, edited_at, payload_digest, trip_revision
            FROM trip_segment_revisions
            WHERE trip_id = ?
            ORDER BY segment_revision DESC
            LIMIT 1
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(tripId)], to: statement)
        var latest = 0
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return latest }
            guard result == SQLITE_ROW else { throw databaseError() }
            let editedType = sqlite3_column_type(statement, 2)
            guard sqlite3_column_type(statement, 0) == SQLITE_INTEGER,
                  sqlite3_column_type(statement, 1) == SQLITE_TEXT,
                  editedType == SQLITE_FLOAT || editedType == SQLITE_INTEGER,
                  sqlite3_column_type(statement, 3) == SQLITE_TEXT,
                  sqlite3_column_type(statement, 4) == SQLITE_INTEGER else {
                throw TripStoreError.corruptStoredValue("dailyTripReport.segmentRevision")
            }
            let revision = sqlite3_column_int64(statement, 0)
            let operationId = try strictDailyText(
                statement,
                1,
                field: "dailyTripReport.segmentRevision.operationId"
            )
            let editedAt = sqlite3_column_double(statement, 2)
            let digest = try strictDailyText(
                statement,
                3,
                field: "dailyTripReport.segmentRevision.payloadDigest"
            )
            let tripRevision = sqlite3_column_int64(statement, 4)
            guard revision > 0,
                  revision <= Int64(Int.max),
                  !operationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  editedAt.isFinite,
                  isLowercaseSHA256(digest),
                  tripRevision > 0,
                  tripRevision <= Int64(Int.max),
                  Int(tripRevision) == currentTripRevision else {
                throw TripStoreError.corruptStoredValue("dailyTripReport.segmentRevision")
            }
            if latest == 0 { latest = Int(revision) }
        }
    }

    func isLowercaseSHA256(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return bytes.count == 64 && bytes.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    func validateDailyIdentifier(_ value: String) throws {
        guard !value.utf8.contains(0),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TripStoreError.invalidIdentifier
        }
    }

    func validateDailyHeaderInput(_ header: TripCalculationHistoryHeader) throws {
        let values = [
            header.inputId,
            header.tripId,
            header.kind,
            header.policyVersion,
            header.modelVersion,
            header.archiveFormat,
            header.timeZone,
            header.payloadDigest,
        ]
        guard values.allSatisfy({ !$0.utf8.contains(0) }) else {
            throw TripStoreError.corruptStoredValue("dailyTripReport.selection.header")
        }
    }

    func strictDailyText(
        _ statement: OpaquePointer,
        _ index: Int32,
        field: String
    ) throws -> String {
        guard sqlite3_column_type(statement, index) == SQLITE_TEXT,
              let pointer = sqlite3_column_text(statement, index) else {
            throw TripStoreError.corruptStoredValue(field)
        }
        let count = Int(sqlite3_column_bytes(statement, index))
        let data = Data(bytes: pointer, count: count)
        guard !data.contains(0), let value = String(data: data, encoding: .utf8) else {
            throw TripStoreError.corruptStoredValue(field)
        }
        return value
    }

    func exactString(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }

    func utf8Less(_ lhs: String, _ rhs: String) -> Bool {
        Data(lhs.utf8).lexicographicallyPrecedes(Data(rhs.utf8))
    }

    func rejectCanonicalAliases(_ values: [String], field: String) throws {
        var canonical: [String: Data] = [:]
        for value in values {
            let bytes = Data(value.utf8)
            if let existing = canonical[value], existing != bytes {
                throw TripStoreError.corruptStoredValue(field)
            }
            canonical[value] = bytes
        }
    }

    func exactHeader(
        _ lhs: TripCalculationHistoryHeader,
        _ rhs: TripCalculationHistoryHeader
    ) -> Bool {
        exactString(lhs.inputId, rhs.inputId)
            && exactString(lhs.tripId, rhs.tripId)
            && exactString(lhs.kind, rhs.kind)
            && exactString(lhs.policyVersion, rhs.policyVersion)
            && exactString(lhs.modelVersion, rhs.modelVersion)
            && exactString(lhs.archiveFormat, rhs.archiveFormat)
            && lhs.tripRevision == rhs.tripRevision
            && lhs.segmentRevision == rhs.segmentRevision
            && lhs.tripStartedAt.timeIntervalSince1970.bitPattern
                == rhs.tripStartedAt.timeIntervalSince1970.bitPattern
            && lhs.tripEndedAt.timeIntervalSince1970.bitPattern
                == rhs.tripEndedAt.timeIntervalSince1970.bitPattern
            && exactString(lhs.timeZone, rhs.timeZone)
            && lhs.captureOrigin == rhs.captureOrigin
            && lhs.isSynthetic == rhs.isSynthetic
            && lhs.createdAt.timeIntervalSince1970.bitPattern
                == rhs.createdAt.timeIntervalSince1970.bitPattern
            && lhs.payloadByteCount == rhs.payloadByteCount
            && exactString(lhs.payloadDigest, rhs.payloadDigest)
    }

    func scalarInt(_ sql: String) throws -> Int {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw databaseError() }
        return Int(sqlite3_column_int64(statement, 0))
    }

    func scalarInt64(_ sql: String, bindings: [Binding] = []) throws -> Int64 {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { throw databaseError() }
        return sqlite3_column_int64(statement, 0)
    }

    func blob(_ statement: OpaquePointer, _ index: Int32, field: String) throws -> Data {
        let count = Int(sqlite3_column_bytes(statement, index))
        guard count >= 0 else { throw TripStoreError.corruptStoredValue(field) }
        if count == 0 { return Data() }
        guard let bytes = sqlite3_column_blob(statement, index) else {
            throw TripStoreError.corruptStoredValue(field)
        }
        return Data(bytes: bytes, count: count)
    }

    func text(_ statement: OpaquePointer, _ index: Int32, field: String) throws -> String {
        guard let value = sqlite3_column_text(statement, index) else {
            throw TripStoreError.corruptStoredValue(field)
        }
        return String(cString: value)
    }

    func nullableDate(_ statement: OpaquePointer, _ index: Int32) -> Date? {
        sqlite3_column_type(statement, index) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(statement, index))
    }

    func optionalText(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let value = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: value)
    }

    func canonicalDate(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970)
    }

    func canonicalLocationSample(_ sample: LocationSampleInput) -> LocationSampleInput {
        LocationSampleInput(
            id: sample.id,
            observedAt: canonicalDate(sample.observedAt),
            receivedAt: canonicalDate(sample.receivedAt),
            latitude: sample.latitude,
            longitude: sample.longitude,
            horizontalAccuracy: sample.horizontalAccuracy,
            source: sample.source
        )
    }

    func canonicalSessionEvent(_ event: SessionEventInput) -> SessionEventInput {
        SessionEventInput(
            id: event.id,
            occurredAt: canonicalDate(event.occurredAt),
            kind: event.kind,
            reason: event.reason,
            gapStartedAt: event.gapStartedAt.map(canonicalDate),
            gapEndedAt: event.gapEndedAt.map(canonicalDate),
            rejectedSampleCount: event.rejectedSampleCount,
            targetRecordingMode: event.targetRecordingMode
        )
    }

    func validateIdentifier(_ value: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TripStoreError.invalidIdentifier
        }
    }

    func validateFinite(_ date: Date) throws {
        guard date.timeIntervalSince1970.isFinite else { throw TripStoreError.invalidTime }
    }

    func validateForwardTime(_ value: Date, after checkpoint: Date) throws {
        guard value >= checkpoint else { throw TripStoreError.timeMovedBackward }
    }

    func validate(event: SessionEventInput, trip: TripRecord, committedAt: Date) throws {
        try validateIdentifier(event.id)
        try validateFinite(event.occurredAt)
        guard event.occurredAt >= trip.startedAt, event.occurredAt <= committedAt else {
            throw TripStoreError.timeMovedBackward
        }
        if let start = event.gapStartedAt {
            try validateFinite(start)
            guard start >= trip.startedAt else { throw TripStoreError.timeMovedBackward }
        }
        if let end = event.gapEndedAt {
            try validateFinite(end)
            guard let start = event.gapStartedAt, end >= start, end <= event.occurredAt else {
                throw TripStoreError.timeMovedBackward
            }
        } else if event.gapStartedAt != nil {
            throw TripStoreError.invalidTime
        }
        if let count = event.rejectedSampleCount, count <= 0 {
            throw TripStoreError.corruptStoredValue("event.rejectedSampleCount")
        }
        if event.kind == .recordingModeChanged {
            guard event.targetRecordingMode != nil else {
                throw TripStoreError.corruptStoredValue("event.targetRecordingMode")
            }
        } else if event.targetRecordingMode != nil {
            throw TripStoreError.corruptStoredValue("event.targetRecordingMode")
        }
    }

    func locationRejection(
        _ sample: LocationSampleInput,
        trip: TripRecord,
        observationFloor: Date,
        committedAt: Date
    ) -> SessionEventReason? {
        let coordinatesFinite = sample.latitude.isFinite && sample.longitude.isFinite
        guard coordinatesFinite,
              (-90...90).contains(sample.latitude),
              (-180...180).contains(sample.longitude) else {
            return .rejectedInvalidCoordinate
        }
        guard sample.horizontalAccuracy.isFinite, sample.horizontalAccuracy >= 0 else {
            return .rejectedInvalidAccuracy
        }
        guard sample.observedAt.timeIntervalSince1970.isFinite,
              sample.receivedAt.timeIntervalSince1970.isFinite else {
            return .rejectedFutureObservation
        }
        guard sample.observedAt >= trip.startedAt,
              sample.observedAt >= observationFloor else {
            return .rejectedCachedObservation
        }
        if let endedAt = trip.endedAt, sample.observedAt >= endedAt {
            return .rejectedFutureObservation
        }
        guard sample.observedAt <= sample.receivedAt,
              sample.receivedAt <= committedAt else {
            return .rejectedFutureObservation
        }
        return nil
    }
}

private extension LocationSampleRecord {
    func matchesOriginalObservation(_ input: LocationSampleInput, tripId: String) -> Bool {
        self.tripId == tripId
            && observedAt == input.observedAt
            && latitude == input.latitude
            && longitude == input.longitude
            && horizontalAccuracy == input.horizontalAccuracy
            && source == input.source
    }
}

private extension SessionEventRecord {
    func matches(_ input: SessionEventInput, tripId: String) -> Bool {
        self.tripId == tripId
            && occurredAt == input.occurredAt
            && kind == input.kind
            && reason == input.reason
            && gapStartedAt == input.gapStartedAt
            && gapEndedAt == input.gapEndedAt
            && rejectedSampleCount == input.rejectedSampleCount
            && targetRecordingMode == input.targetRecordingMode
    }
}

private final class SQLiteConnection: @unchecked Sendable {
    let pointer: OpaquePointer

    init(pointer: OpaquePointer) {
        self.pointer = pointer
    }

    deinit {
        sqlite3_close(pointer)
    }
}
