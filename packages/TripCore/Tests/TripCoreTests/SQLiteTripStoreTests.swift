import Foundation
import SQLite3
import XCTest
@testable import TripCore

final class SQLiteTripStoreTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testStateTransitionsAndRetriesAreIdempotent() async throws {
        let database = try TemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let command = startCommand(id: "trip-1", eventId: "start-1")

        let started = try await store.startTrip(command)
        let startRetry = try await store.startTrip(command)
        XCTAssertEqual(started, startRetry)
        XCTAssertEqual(started.revision, 1)

        do {
            _ = try await store.startTrip(startCommand(mode: .gps))
            XCTFail("A retry with a different initial mode must conflict")
        } catch {
            XCTAssertEqual(error as? TripStoreError, .conflictingIdentifier("trip-1"))
        }

        do {
            _ = try await store.startTrip(startCommand(id: "trip-2", eventId: "start-2"))
            XCTFail("A second unfinished trip must be rejected")
        } catch {
            XCTAssertEqual(error as? TripStoreError, .activeTripExists("trip-1"))
        }

        let checkpointed = try await store.checkpoint(
            tripId: command.id,
            at: start.addingTimeInterval(10)
        )
        let checkpointRetry = try await store.checkpoint(
            tripId: command.id,
            at: start.addingTimeInterval(10)
        )
        XCTAssertEqual(checkpointed.revision, 2)
        XCTAssertEqual(checkpointRetry.revision, 2)

        let completed = try await store.completeTrip(
            tripId: command.id,
            at: start.addingTimeInterval(20),
            eventId: "complete-1"
        )
        let completionRetry = try await store.completeTrip(
            tripId: command.id,
            at: start.addingTimeInterval(20),
            eventId: "complete-1"
        )
        XCTAssertEqual(completed, completionRetry)
        XCTAssertEqual(completed.state, .completed)
        XCTAssertEqual(completed.endedAt, start.addingTimeInterval(20))
        XCTAssertEqual(completed.revision, 3)
    }

    func testReopenRecoveryPersistsGapAndResumeRejectsCachedLocation() async throws {
        let database = try TemporaryDatabase()
        let firstStore = try SQLiteTripStore(databaseURL: database.url)
        _ = try await firstStore.startTrip(startCommand(mode: .gps))
        _ = try await firstStore.checkpoint(tripId: "trip-1", at: start.addingTimeInterval(10))

        let reopenedStore = try SQLiteTripStore(databaseURL: database.url)
        let recoveredValue = try await reopenedStore.recoverRecordingTrip(
            at: start.addingTimeInterval(30),
            eventId: "recovery-1"
        )
        let recovery = try XCTUnwrap(recoveredValue)
        XCTAssertEqual(recovery.trip.state, .interrupted)
        XCTAssertEqual(recovery.trip.recordingMode, .gps)
        XCTAssertEqual(recovery.recoveryGap?.gapStartedAt, start.addingTimeInterval(10))
        XCTAssertEqual(recovery.recoveryGap?.gapEndedAt, start.addingTimeInterval(30))

        let resumed = try await reopenedStore.resumeInterruptedTrip(
            tripId: "trip-1",
            at: start.addingTimeInterval(40),
            eventId: "resume-1"
        )
        let resumeRetry = try await reopenedStore.resumeInterruptedTrip(
            tripId: "trip-1",
            at: start.addingTimeInterval(40),
            eventId: "resume-1"
        )
        XCTAssertEqual(resumed, resumeRetry)
        XCTAssertEqual(resumed.state, .recording)

        let append = try await reopenedStore.appendLocationSamples(
            tripId: "trip-1",
            samples: [sample(id: "cached", observed: 35, received: 41)],
            committedAt: start.addingTimeInterval(41),
            operationId: "append-cached"
        )
        XCTAssertEqual(append.insertedCount, 0)
        XCTAssertEqual(append.rejectedCount, 1)
        let fetchedDetails = try await reopenedStore.fetchTripDetails(id: "trip-1")
        let details = try XCTUnwrap(fetchedDetails)
        XCTAssertTrue(
            details.sessionEvents.contains {
                $0.reason == .rejectedCachedObservation && $0.rejectedSampleCount == 1
            }
        )
    }

    func testSamplesValidateDedupeByOriginalObservationAndSortByObservedTime() async throws {
        let database = try TemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        _ = try await store.startTrip(startCommand(mode: .gps))

        let first = sample(id: "sample-first", observed: 5, received: 6)
        let firstAppend = try await store.appendLocationSamples(
            tripId: "trip-1",
            samples: [first],
            committedAt: start.addingTimeInterval(6),
            operationId: "append-1"
        )
        XCTAssertEqual(firstAppend.insertedCount, 1)

        let redelivered = LocationSampleInput(
            id: "a-different-delivery-id",
            observedAt: first.observedAt,
            receivedAt: start.addingTimeInterval(8),
            latitude: first.latitude,
            longitude: first.longitude,
            horizontalAccuracy: first.horizontalAccuracy,
            source: first.source
        )
        let mixedSamples = [
            redelivered,
            sample(id: "later", observed: 10, received: 11),
            sample(id: "earlier", observed: 9, received: 12),
            sample(id: "bad-coordinate", observed: 9, received: 12, latitude: 91),
            sample(id: "bad-accuracy", observed: 9, received: 12, accuracy: -1),
            sample(id: "cached", observed: -1, received: 12),
            sample(id: "future", observed: 13, received: 12),
        ]
        let mixed = try await store.appendLocationSamples(
            tripId: "trip-1",
            samples: mixedSamples,
            committedAt: start.addingTimeInterval(12),
            operationId: "append-2"
        )

        XCTAssertEqual(mixed.insertedCount, 2)
        XCTAssertEqual(mixed.duplicateCount, 1)
        XCTAssertEqual(mixed.rejectedCount, 4)
        let revisionAfterAppend = try await store.fetchActiveTrip()?.revision
        let reopenedStore = try SQLiteTripStore(databaseURL: database.url)
        let operationRetry = try await reopenedStore.appendLocationSamples(
            tripId: "trip-1",
            samples: Array(mixedSamples.reversed()),
            committedAt: start.addingTimeInterval(12),
            operationId: "append-2"
        )
        XCTAssertEqual(operationRetry, mixed)
        let revisionAfterRetry = try await reopenedStore.fetchActiveTrip()?.revision
        XCTAssertEqual(revisionAfterRetry, revisionAfterAppend)
        do {
            _ = try await reopenedStore.appendLocationSamples(
                tripId: "trip-1",
                samples: [redelivered],
                committedAt: start.addingTimeInterval(12),
                operationId: "append-2"
            )
            XCTFail("The same operation ID with a different complete payload must conflict")
        } catch {
            XCTAssertEqual(error as? TripStoreError, .conflictingIdentifier("append-2"))
        }
        let fetchedDetails = try await reopenedStore.fetchTripDetails(id: "trip-1")
        let details = try XCTUnwrap(fetchedDetails)
        XCTAssertEqual(details.locationSamples.map(\.id), ["sample-first", "earlier", "later"])
        XCTAssertEqual(details.locationSamples.first?.receivedAt, start.addingTimeInterval(6))
        XCTAssertEqual(
            details.sessionEvents.compactMap(\.rejectedSampleCount).reduce(0, +),
            4
        )
        let persistedDigest = try scalarText(
            databaseURL: database.url,
            sql: "SELECT payload_digest FROM append_operations WHERE id = 'append-2'"
        )
        XCTAssertEqual(persistedDigest.count, 64)
        XCTAssertFalse(persistedDigest.contains("bad-coordinate"))
        XCTAssertFalse(persistedDigest.contains(String(Double(91).bitPattern, radix: 16)))
    }

    func testModeChangeAndInterruptionRetriesComparePayloadAndPreserveGPSMode() async throws {
        let database = try TemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        _ = try await store.startTrip(startCommand(mode: .gps))
        _ = try await store.checkpoint(tripId: "trip-1", at: start.addingTimeInterval(10))

        let manual = try await store.changeRecordingMode(
            tripId: "trip-1",
            to: .manual,
            at: start.addingTimeInterval(11),
            eventId: "mode-1",
            reason: .authorizationDenied
        )
        let manualRetry = try await store.changeRecordingMode(
            tripId: "trip-1",
            to: .manual,
            at: start.addingTimeInterval(11),
            eventId: "mode-1",
            reason: .authorizationDenied
        )
        XCTAssertEqual(manualRetry.revision, manual.revision)
        do {
            _ = try await store.changeRecordingMode(
                tripId: "trip-1",
                to: .gps,
                at: start.addingTimeInterval(11),
                eventId: "mode-1",
                reason: .authorizationDenied
            )
            XCTFail("The same event ID cannot target the opposite mode")
        } catch {
            XCTAssertEqual(error as? TripStoreError, .conflictingSessionEvent("mode-1"))
        }

        _ = try await store.changeRecordingMode(
            tripId: "trip-1",
            to: .gps,
            at: start.addingTimeInterval(12),
            eventId: "mode-2",
            reason: .authorizationGranted
        )
        let interrupted = try await store.interruptTrip(
            tripId: "trip-1",
            at: start.addingTimeInterval(20),
            eventId: "interrupt-1",
            reason: .storageFailure
        )
        let interruptRetry = try await store.interruptTrip(
            tripId: "trip-1",
            at: start.addingTimeInterval(20),
            eventId: "interrupt-1",
            reason: .storageFailure
        )
        XCTAssertEqual(interruptRetry, interrupted)
        XCTAssertEqual(interrupted.recordingMode, .gps)
        do {
            _ = try await store.interruptTrip(
                tripId: "trip-1",
                at: start.addingTimeInterval(20),
                eventId: "interrupt-1",
                reason: .deleteFailure
            )
            XCTFail("The same interruption ID with a different reason must conflict")
        } catch {
            XCTAssertEqual(error as? TripStoreError, .conflictingSessionEvent("interrupt-1"))
        }

        let fetchedAfterInterrupt = try await store.fetchTripDetails(id: "trip-1")
        let detailsAfterInterrupt = try XCTUnwrap(fetchedAfterInterrupt)
        let interruption = try XCTUnwrap(
            detailsAfterInterrupt.sessionEvents.first { $0.id == "interrupt-1" }
        )
        XCTAssertEqual(interruption.gapStartedAt, start.addingTimeInterval(12))
        XCTAssertEqual(interruption.gapEndedAt, start.addingTimeInterval(20))

        _ = try await store.resumeInterruptedTrip(
            tripId: "trip-1",
            at: start.addingTimeInterval(30),
            eventId: "resume-after-failure"
        )
        let completed = try await store.completeTrip(
            tripId: "trip-1",
            at: start.addingTimeInterval(40),
            eventId: "complete-after-failure"
        )
        XCTAssertEqual(completed.recordingMode, .gps)
    }

    func testDelayedSampleAndEventKeepLaterCommittedCheckpoint() async throws {
        let database = try TemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        _ = try await store.startTrip(startCommand(mode: .gps))
        let heartbeat = try await store.checkpoint(
            tripId: "trip-1",
            at: start.addingTimeInterval(20)
        )

        let append = try await store.appendLocationSamples(
            tripId: "trip-1",
            samples: [sample(id: "delayed", observed: 5, received: 6)],
            committedAt: start.addingTimeInterval(6),
            operationId: "delayed-append"
        )
        XCTAssertEqual(append.insertedCount, 1)
        let activeAfterAppend = try await store.fetchActiveTrip()
        let afterAppend = try XCTUnwrap(activeAfterAppend)
        XCTAssertEqual(afterAppend.lastCheckpointAt, heartbeat.lastCheckpointAt)

        try await store.recordSessionEvent(
            tripId: "trip-1",
            event: SessionEventInput(
                id: "delayed-event",
                occurredAt: start.addingTimeInterval(7),
                kind: .locationUnavailable,
                reason: .locationFailure
            ),
            committedAt: start.addingTimeInterval(8)
        )
        let activeAfterEvent = try await store.fetchActiveTrip()
        let afterEvent = try XCTUnwrap(activeAfterEvent)
        XCTAssertEqual(afterEvent.lastCheckpointAt, heartbeat.lastCheckpointAt)
        let fetchedDetails = try await store.fetchTripDetails(id: "trip-1")
        let details = try XCTUnwrap(fetchedDetails)
        XCTAssertEqual(details.locationSamples.map(\.id), ["delayed"])
        XCTAssertTrue(details.sessionEvents.contains { $0.id == "delayed-event" })
    }

    func testConflictingSampleRollsBackEarlierInsertAndCheckpoint() async throws {
        let database = try TemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        _ = try await store.startTrip(startCommand(mode: .gps))
        _ = try await store.appendLocationSamples(
            tripId: "trip-1",
            samples: [sample(id: "conflict", observed: 1, received: 2)],
            committedAt: start.addingTimeInterval(2),
            operationId: "setup"
        )
        let fetchedBefore = try await store.fetchActiveTrip()
        let before = try XCTUnwrap(fetchedBefore)

        do {
            _ = try await store.appendLocationSamples(
                tripId: "trip-1",
                samples: [
                    sample(id: "would-roll-back", observed: 3, received: 4),
                    sample(id: "conflict", observed: 3, received: 4, latitude: 38),
                ],
                committedAt: start.addingTimeInterval(4),
                operationId: "failing-batch"
            )
            XCTFail("The batch must fail atomically")
        } catch {
            XCTAssertEqual(error as? TripStoreError, .conflictingLocationSample("conflict"))
        }

        let fetchedAfter = try await store.fetchTripDetails(id: "trip-1")
        let after = try XCTUnwrap(fetchedAfter)
        XCTAssertEqual(after.locationSamples.map(\.id), ["conflict"])
        XCTAssertEqual(after.trip.revision, before.revision)
        XCTAssertEqual(after.trip.lastCheckpointAt, before.lastCheckpointAt)
    }

    func testTimeReversalIsRejectedForStateTransitions() async throws {
        let database = try TemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        _ = try await store.startTrip(startCommand())
        _ = try await store.checkpoint(tripId: "trip-1", at: start.addingTimeInterval(10))

        do {
            _ = try await store.completeTrip(
                tripId: "trip-1",
                at: start.addingTimeInterval(9),
                eventId: "backward-complete"
            )
            XCTFail("Backward completion must fail")
        } catch {
            XCTAssertEqual(error as? TripStoreError, .timeMovedBackward)
        }
        let activeAfterFailure = try await store.fetchActiveTrip()
        XCTAssertEqual(activeAfterFailure?.state, .recording)
    }

    func testIndividualAndAllDeletionCascadeAndAreIdempotent() async throws {
        let database = try TemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        _ = try await store.startTrip(startCommand(mode: .gps))
        _ = try await store.appendLocationSamples(
            tripId: "trip-1",
            samples: [sample(id: "sample", observed: 1, received: 2)],
            committedAt: start.addingTimeInterval(2),
            operationId: "append"
        )
        _ = try await store.completeTrip(
            tripId: "trip-1",
            at: start.addingTimeInterval(3),
            eventId: "complete"
        )
        let populatedCounts = try await store.storageCounts()
        XCTAssertEqual(populatedCounts.locationSamples, 1)

        let loadedDeleteCommand = try await store.fetchTripDeletionCommand(id: "trip-1")
        let deleteCommand = try XCTUnwrap(loadedDeleteCommand)
        try await store.deleteTrip(deleteCommand)
        try await store.deleteTrip(deleteCommand)
        let individualDeleteCounts = try await store.storageCounts()
        XCTAssertEqual(
            individualDeleteCounts,
            StoreCounts(trips: 0, locationSamples: 0, sessionEvents: 0)
        )

        _ = try await store.startTrip(startCommand(id: "trip-1", eventId: "start-recreated"))
        let loadedRecreatedContext = try await store.fetchTripCalculationHistory(tripId: "trip-1")
        let recreatedContext = try XCTUnwrap(loadedRecreatedContext).context
        XCTAssertNotEqual(recreatedContext.generation, deleteCommand.expectedGeneration)
        do {
            try await store.deleteTrip(deleteCommand)
            XCTFail("An old delete command must not delete a recreated trip with the same ID")
        } catch {
            XCTAssertEqual(error as? TripStoreError, .staleCalculationGeneration)
        }
        let recreatedDetails = try await store.fetchTripDetails(id: "trip-1")
        XCTAssertNotNil(recreatedDetails)

        for invalidCommand in [
            DeleteTripCommand(
                tripId: "trip-1\0suffix",
                expectedGeneration: recreatedContext.generation
            ),
            DeleteTripCommand(
                tripId: "trip-1",
                expectedGeneration: recreatedContext.generation + "\0suffix"
            ),
        ] {
            do {
                try await store.deleteTrip(invalidCommand)
                XCTFail("NUL-containing delete identity must be rejected")
            } catch {
                XCTAssertEqual(error as? TripStoreError, .invalidIdentifier)
            }
        }
        let detailsAfterInvalidCommands = try await store.fetchTripDetails(id: "trip-1")
        XCTAssertNotNil(detailsAfterInvalidCommands)

        try await store.deleteAll()
        try await store.deleteAll()
        let allDeleteCounts = try await store.storageCounts()
        XCTAssertEqual(
            allDeleteCounts,
            StoreCounts(trips: 0, locationSamples: 0, sessionEvents: 0)
        )
    }

    func testManualTripWithoutSamplesKeepsFullElapsedRange() async throws {
        let database = try TemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        _ = try await store.startTrip(startCommand(mode: .manual))
        let completed = try await store.completeTrip(
            tripId: "trip-1",
            at: start.addingTimeInterval(1_800),
            eventId: "complete"
        )
        let fetchedDetails = try await store.fetchTripDetails(id: "trip-1")
        let details = try XCTUnwrap(fetchedDetails)

        XCTAssertEqual(completed.endedAt?.timeIntervalSince(completed.startedAt), 1_800)
        XCTAssertEqual(details.locationSamples.count, 0)
        XCTAssertEqual(details.trip.recordingMode, .manual)
    }

    func testUnknownFutureSchemaIsNotReplaced() throws {
        let database = try TemporaryDatabase()
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.url.path, &connection), SQLITE_OK)
        let databaseConnection = try XCTUnwrap(connection)
        XCTAssertEqual(sqlite3_exec(databaseConnection, "PRAGMA user_version = 999", nil, nil, nil), SQLITE_OK)
        sqlite3_close(databaseConnection)
        let sizeBefore = try FileManager.default.attributesOfItem(atPath: database.url.path)[.size] as? NSNumber

        XCTAssertThrowsError(try SQLiteTripStore(databaseURL: database.url)) { error in
            XCTAssertEqual(error as? TripStoreError, .unsupportedSchemaVersion(999))
        }
        let sizeAfter = try FileManager.default.attributesOfItem(atPath: database.url.path)[.size] as? NSNumber
        XCTAssertEqual(sizeAfter, sizeBefore)
    }

    func testStableSHA256MatchesPublishedVector() {
        XCTAssertEqual(
            StableSHA256.hexDigest(Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223" + "b00361a396177a9cb410ff61f20015ad"
        )
    }

    func testFractionalDatesUseSQLiteEpochPrecisionAcrossReopenAndSameBoundaryTransitions() async throws {
        let database = try TemporaryDatabase()
        let fractionalStart = try upwardRoundTripDate(after: start)
        let serializedStart = Date(timeIntervalSince1970: fractionalStart.timeIntervalSince1970)
        XCTAssertLessThan(fractionalStart, serializedStart)
        XCTAssertEqual(fractionalStart.timeIntervalSince1970, serializedStart.timeIntervalSince1970)

        let startCommand = StartTripCommand(
            id: "fractional-trip",
            startedAt: fractionalStart,
            recordingMode: .gps,
            captureOrigin: .uiTest,
            eventId: "fractional-start"
        )
        let firstStore = try SQLiteTripStore(databaseURL: database.url)
        let started = try await firstStore.startTrip(startCommand)
        let reopenedAfterStart = try SQLiteTripStore(databaseURL: database.url)
        let startRetry = try await reopenedAfterStart.startTrip(startCommand)
        XCTAssertEqual(startRetry.revision, started.revision)

        let sample = LocationSampleInput(
            id: "fractional-sample",
            observedAt: fractionalStart.addingTimeInterval(0.1),
            receivedAt: fractionalStart.addingTimeInterval(0.2),
            latitude: 37.5,
            longitude: 127,
            horizontalAccuracy: 5,
            source: .uiTest
        )
        let appendCommittedAt = fractionalStart.addingTimeInterval(0.3)
        let append = try await reopenedAfterStart.appendLocationSamples(
            tripId: startCommand.id,
            samples: [sample],
            committedAt: appendCommittedAt,
            operationId: "fractional-append"
        )
        let reopenedAfterAppend = try SQLiteTripStore(databaseURL: database.url)
        let appendRetry = try await reopenedAfterAppend.appendLocationSamples(
            tripId: startCommand.id,
            samples: [sample],
            committedAt: appendCommittedAt,
            operationId: "fractional-append"
        )
        XCTAssertEqual(appendRetry, append)

        let modeAt = fractionalStart.addingTimeInterval(0.4)
        let modeChanged = try await reopenedAfterAppend.changeRecordingMode(
            tripId: startCommand.id,
            to: .manual,
            at: modeAt,
            eventId: "fractional-mode",
            reason: .authorizationDenied
        )
        let reopenedAfterMode = try SQLiteTripStore(databaseURL: database.url)
        let modeRetry = try await reopenedAfterMode.changeRecordingMode(
            tripId: startCommand.id,
            to: .manual,
            at: modeAt,
            eventId: "fractional-mode",
            reason: .authorizationDenied
        )
        XCTAssertEqual(modeRetry.revision, modeChanged.revision)

        let storedModeEpoch = modeAt.timeIntervalSince1970
        let strictlyEarlier = Date(
            timeIntervalSince1970: storedModeEpoch.nextDown
        )
        do {
            _ = try await reopenedAfterMode.checkpoint(
                tripId: startCommand.id,
                at: strictlyEarlier
            )
            XCTFail("A distinct earlier serialized epoch must be rejected")
        } catch {
            XCTAssertEqual(error as? TripStoreError, .timeMovedBackward)
        }

        let boundary = try upwardRoundTripDate(after: modeAt.addingTimeInterval(0.5))
        let gapEvent = SessionEventInput(
            id: "fractional-gap",
            occurredAt: boundary,
            kind: .interruption,
            reason: .osPaused,
            gapStartedAt: modeAt,
            gapEndedAt: boundary
        )
        try await reopenedAfterMode.recordSessionEvent(
            tripId: startCommand.id,
            event: gapEvent,
            committedAt: boundary
        )
        let reopenedAfterEvent = try SQLiteTripStore(databaseURL: database.url)
        try await reopenedAfterEvent.recordSessionEvent(
            tripId: startCommand.id,
            event: gapEvent,
            committedAt: boundary
        )

        let interrupted = try await reopenedAfterEvent.interruptTrip(
            tripId: startCommand.id,
            at: boundary,
            eventId: "fractional-interrupt",
            reason: .storageFailure
        )
        let reopenedAfterInterrupt = try SQLiteTripStore(databaseURL: database.url)
        let interruptRetry = try await reopenedAfterInterrupt.interruptTrip(
            tripId: startCommand.id,
            at: boundary,
            eventId: "fractional-interrupt",
            reason: .storageFailure
        )
        XCTAssertEqual(interruptRetry.revision, interrupted.revision)

        let resumeAt = boundary.addingTimeInterval(0.5)
        _ = try await reopenedAfterInterrupt.resumeInterruptedTrip(
            tripId: startCommand.id,
            at: resumeAt,
            eventId: "fractional-resume"
        )
        let completedAt = boundary.addingTimeInterval(1)
        let completed = try await reopenedAfterInterrupt.completeTrip(
            tripId: startCommand.id,
            at: completedAt,
            eventId: "fractional-complete"
        )
        let finalStore = try SQLiteTripStore(databaseURL: database.url)
        let completionRetry = try await finalStore.completeTrip(
            tripId: startCommand.id,
            at: completedAt,
            eventId: "fractional-complete"
        )
        XCTAssertEqual(completionRetry.revision, completed.revision)
        XCTAssertEqual(completionRetry.state, .completed)
    }
}

private extension SQLiteTripStoreTests {
    func startCommand(
        id: String = "trip-1",
        eventId: String = "start-1",
        mode: RecordingMode = .manual,
        origin: CaptureOrigin = .uiTest
    ) -> StartTripCommand {
        StartTripCommand(
            id: id,
            startedAt: start,
            recordingMode: mode,
            captureOrigin: origin,
            eventId: eventId
        )
    }

    func sample(
        id: String,
        observed: TimeInterval,
        received: TimeInterval,
        latitude: Double = 37.5,
        longitude: Double = 127,
        accuracy: Double = 5,
        source: LocationSource = .uiTest
    ) -> LocationSampleInput {
        LocationSampleInput(
            id: id,
            observedAt: start.addingTimeInterval(observed),
            receivedAt: start.addingTimeInterval(received),
            latitude: latitude,
            longitude: longitude,
            horizontalAccuracy: accuracy,
            source: source
        )
    }

    func scalarText(databaseURL: URL, sql: String) throws -> String {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let connection else {
            throw TripStoreError.databaseOpenFailed("test read")
        }
        defer { sqlite3_close(connection) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw TripStoreError.databaseFailure("test query")
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let value = sqlite3_column_text(statement, 0) else {
            throw TripStoreError.databaseFailure("test row")
        }
        return String(cString: value)
    }

    func upwardRoundTripDate(after lowerBound: Date) throws -> Date {
        for offset in 1...10_000 {
            let candidate = lowerBound.addingTimeInterval(Double(offset) / 10_000)
            let roundTrip = Date(timeIntervalSince1970: candidate.timeIntervalSince1970)
            if candidate < roundTrip {
                return candidate
            }
        }
        throw TripStoreError.databaseFailure("No upward fractional Date round trip found")
    }
}

private final class TemporaryDatabase {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TripCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("trips.sqlite3")
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}
