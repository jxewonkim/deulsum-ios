import Foundation
import SQLite3
import XCTest
@testable import TripCore

final class TripSegmentStoreTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_057_000.1234567)

    func testVersionOneMigrationPreservesRawRecordsAndStartsWithVirtualBaseline() async throws {
        let database = try SegmentTemporaryDatabase()
        try createVersionOneDatabase(at: database.url)

        let store = try SQLiteTripStore(databaseURL: database.url)
        let loadedDetails = try await store.fetchTripDetails(id: "legacy-trip")
        let loadedSnapshot = try await store.fetchTripSegmentSnapshot(tripId: "legacy-trip")
        let details = try XCTUnwrap(loadedDetails)
        let snapshot = try XCTUnwrap(loadedSnapshot)

        XCTAssertEqual(
            try scalarInt(database.url, "PRAGMA user_version"),
            Int(SQLiteTripStore.schemaVersion)
        )
        XCTAssertEqual(details.locationSamples.map(\.id), ["legacy-sample"])
        XCTAssertEqual(details.sessionEvents.map(\.id), ["legacy-start", "legacy-complete"])
        XCTAssertEqual(details.trip.revision, 2)
        XCTAssertEqual(snapshot.revision, 0)
        XCTAssertTrue(snapshot.segments.isEmpty)
        XCTAssertEqual(snapshot.timeline.count, 1)
        XCTAssertEqual(snapshot.timeline[0].source, .unknownComplement)
        XCTAssertEqual(snapshot.unassignedDuration, 1_800)
    }

    func testMigrationFailureRollsBackSchemaVersionAndPartialTables() throws {
        let database = try SegmentTemporaryDatabase()
        try createVersionOneDatabase(at: database.url)
        try executeSQL(
            database.url,
            "CREATE TABLE trip_segment_revisions (unexpected TEXT NOT NULL)"
        )

        XCTAssertThrowsError(try SQLiteTripStore(databaseURL: database.url))
        XCTAssertEqual(try scalarInt(database.url, "PRAGMA user_version"), 1)
        XCTAssertEqual(
            try scalarInt(
                database.url,
                "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='trip_segment_annotations'"
            ),
            0
        )
        XCTAssertEqual(try scalarInt(database.url, "SELECT COUNT(*) FROM trips"), 1)
    }

    func testConcurrentFreshAndVersionOneDatabaseOpensSerializeSchemaConfiguration() async throws {
        for iteration in 0..<20 {
            let freshDatabase = try SegmentTemporaryDatabase()
            let freshURL = freshDatabase.url
            async let freshLeft = openTripStore(at: freshURL)
            async let freshRight = openTripStore(at: freshURL)
            let freshStores = try await (freshLeft, freshRight)
            XCTAssertEqual(
                try scalarInt(freshURL, "PRAGMA user_version"),
                Int(SQLiteTripStore.schemaVersion),
                "fresh database iteration \(iteration)"
            )
            _ = freshStores

            let versionOneDatabase = try SegmentTemporaryDatabase()
            let versionOneURL = versionOneDatabase.url
            try createVersionOneDatabase(at: versionOneURL)
            async let versionOneLeft = openTripStore(at: versionOneURL)
            async let versionOneRight = openTripStore(at: versionOneURL)
            let versionOneStores = try await (versionOneLeft, versionOneRight)
            XCTAssertEqual(
                try scalarInt(versionOneURL, "PRAGMA user_version"),
                Int(SQLiteTripStore.schemaVersion),
                "version-one database iteration \(iteration)"
            )
            XCTAssertEqual(try scalarInt(versionOneURL, "SELECT COUNT(*) FROM trips"), 1)
            _ = versionOneStores
        }
    }

    func testSnapshotSortsAdjacentFractionalSegmentsAndComplementsWholeTripAcrossMidnight() async throws {
        let database = try SegmentTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: SQLiteTripStore.supportedTimeZone))
        let midnightTripStart = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 9, day: 10, hour: 23, minute: 50))
        )
        let trip = try await completedTrip(
            store: store,
            duration: 1_800,
            startedAt: midnightTripStart
        )
        let firstBoundary = trip.startedAt.addingTimeInterval(300.25)
        let secondBoundary = trip.startedAt.addingTimeInterval(900.5)
        let endedAt = try XCTUnwrap(trip.endedAt)

        let snapshot = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: "segments-1",
                expectedSegmentRevision: 0,
                editedAt: endedAt,
                segments: [
                    segment(
                        id: "second",
                        start: firstBoundary,
                        end: secondBoundary,
                        environment: .unknown,
                        activity: .riding,
                        line: "  합성 노선  "
                    ),
                    segment(
                        id: "first",
                        start: trip.startedAt,
                        end: firstBoundary,
                        environment: .outdoor,
                        activity: .walking
                    ),
                ]
            )
        )

        XCTAssertEqual(snapshot.segments.map(\.id), ["first", "second"])
        XCTAssertEqual(snapshot.segments[1].lineLabel, "합성 노선")
        XCTAssertEqual(snapshot.timeline.map(\.source), [.userConfirmed, .userConfirmed, .unknownComplement])
        XCTAssertEqual(snapshot.totalDuration, 1_800)
        XCTAssertEqual(snapshot.userConfirmedDuration, 900.5)
        XCTAssertEqual(snapshot.unassignedDuration, 899.5)
        XCTAssertEqual(snapshot.knownEnvironmentDuration, 300.25)
        XCTAssertEqual(snapshot.knownActivityDuration, 900.5)
        XCTAssertNotEqual(
            calendar.dateComponents([.year, .month, .day], from: snapshot.tripStartedAt),
            calendar.dateComponents([.year, .month, .day], from: snapshot.tripEndedAt)
        )
        XCTAssertEqual(
            snapshot.timeline.reduce(0) { $0 + $1.endedAt.timeIntervalSince($1.startedAt) },
            snapshot.totalDuration
        )
    }

    func testConcurrentSegmentCompareAndSwapHasOneWinnerAndExactReplay() async throws {
        let database = try SegmentTemporaryDatabase()
        let firstStore = try SQLiteTripStore(databaseURL: database.url)
        let secondStore = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: firstStore, duration: 60)
        let endedAt = try XCTUnwrap(trip.endedAt)
        let firstCommand = ReplaceTripSegmentsCommand(
            tripId: trip.id,
            operationId: "cas-left",
            expectedSegmentRevision: 0,
            editedAt: endedAt,
            segments: [
                segment(
                    id: "left",
                    start: trip.startedAt,
                    end: endedAt,
                    environment: .outdoor,
                    activity: .walking
                ),
            ]
        )
        let secondCommand = ReplaceTripSegmentsCommand(
            tripId: trip.id,
            operationId: "cas-right",
            expectedSegmentRevision: 0,
            editedAt: endedAt,
            segments: [
                segment(
                    id: "right",
                    start: trip.startedAt,
                    end: endedAt,
                    environment: .subwayCar,
                    activity: .riding
                ),
            ]
        )

        async let leftOutcome = segmentMutationOutcome(firstStore, firstCommand)
        async let rightOutcome = segmentMutationOutcome(secondStore, secondCommand)
        let outcomes = await [leftOutcome, rightOutcome]
        XCTAssertEqual(outcomes.filter { $0 == .revision(1) }.count, 1)
        XCTAssertEqual(
            outcomes.filter { $0 == .error(.staleSegmentRevision(expected: 0, actual: 1)) }.count,
            1
        )

        let sharedCommand = ReplaceTripSegmentsCommand(
            tripId: trip.id,
            operationId: "cas-shared-replay",
            expectedSegmentRevision: 1,
            editedAt: endedAt.addingTimeInterval(1),
            segments: []
        )
        async let firstReplay = segmentMutationOutcome(firstStore, sharedCommand)
        async let secondReplay = segmentMutationOutcome(secondStore, sharedCommand)
        let replayOutcomes = await [firstReplay, secondReplay]
        XCTAssertEqual(replayOutcomes, [.revision(2), .revision(2)])

        let history = try await firstStore.fetchTripSegmentHistory(tripId: trip.id)
        XCTAssertEqual(history.map(\.revision), [0, 1, 2])
        XCTAssertEqual(
            try scalarInt(
                database.url,
                "SELECT COUNT(*) FROM trip_segment_revisions WHERE operation_id='cas-shared-replay'"
            ),
            1
        )
    }

    func testRevisionReplayConflictHistoryAndEmptySnapshot() async throws {
        let database = try SegmentTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store, duration: 60)
        let end = try XCTUnwrap(trip.endedAt)
        let originalTripRevision = trip.revision
        let input = segment(
            id: "segment-a",
            start: trip.startedAt,
            end: end,
            environment: .subwayCar,
            activity: .riding,
            line: " 합성 2호선 ",
            origin: " 합성 출발 ",
            destination: " 합성 도착 ",
            transfer: true
        )
        let command = ReplaceTripSegmentsCommand(
            tripId: trip.id,
            operationId: "operation-1",
            expectedSegmentRevision: 0,
            editedAt: end,
            segments: [input]
        )
        let first = try await store.replaceTripSegments(command)
        XCTAssertEqual(first.revision, 1)
        XCTAssertEqual(first.tripRevision, originalTripRevision + 1)

        let second = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: "operation-2",
                expectedSegmentRevision: 1,
                editedAt: end.addingTimeInterval(1),
                segments: [input]
            )
        )
        XCTAssertEqual(second.revision, 2, "A new operation preserves a new history entry")
        XCTAssertEqual(second.tripRevision, first.tripRevision + 1)

        let reopened = try SQLiteTripStore(databaseURL: database.url)
        let replay = try await reopened.replaceTripSegments(command)
        XCTAssertEqual(replay, first, "An old exact operation returns its stored historical result")
        let latestAfterReplay = try await reopened.fetchTripSegmentSnapshot(tripId: trip.id)
        XCTAssertEqual(latestAfterReplay?.revision, 2)

        do {
            _ = try await reopened.replaceTripSegments(
                ReplaceTripSegmentsCommand(
                    tripId: trip.id,
                    operationId: "operation-1",
                    expectedSegmentRevision: 0,
                    editedAt: end,
                    segments: []
                )
            )
            XCTFail("The same operation ID with a different full snapshot must conflict")
        } catch {
            XCTAssertEqual(error as? TripStoreError, .conflictingSegmentOperation("operation-1"))
        }

        do {
            _ = try await reopened.replaceTripSegments(
                ReplaceTripSegmentsCommand(
                    tripId: trip.id,
                    operationId: "operation-stale",
                    expectedSegmentRevision: 1,
                    editedAt: end.addingTimeInterval(2),
                    segments: []
                )
            )
            XCTFail("A stale new operation must not overwrite a newer snapshot")
        } catch {
            XCTAssertEqual(
                error as? TripStoreError,
                .staleSegmentRevision(expected: 1, actual: 2)
            )
        }

        let empty = try await reopened.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: "operation-empty",
                expectedSegmentRevision: 2,
                editedAt: end.addingTimeInterval(2),
                segments: []
            )
        )
        XCTAssertEqual(empty.revision, 3)
        XCTAssertEqual(empty.timeline.map(\.source), [.unknownComplement])
        XCTAssertEqual(empty.unassignedDuration, 60)
        let history = try await reopened.fetchTripSegmentHistory(tripId: trip.id)
        XCTAssertEqual(history.map(\.revision), [0, 1, 2, 3])

        let digest = try scalarText(
            database.url,
            "SELECT payload_digest FROM trip_segment_revisions WHERE operation_id='operation-1'"
        )
        XCTAssertEqual(digest.count, 64)
        XCTAssertFalse(digest.contains("합성 2호선"))
    }

    func testValidationRejectsIneligibleTripsRangesOverlapsLabelsAndRollback() async throws {
        let database = try SegmentTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let recording = try await store.startTrip(startCommand(id: "recording"))
        do {
            _ = try await store.replaceTripSegments(
                ReplaceTripSegmentsCommand(
                    tripId: recording.id,
                    operationId: "recording-edit",
                    expectedSegmentRevision: 0,
                    editedAt: recording.startedAt,
                    segments: []
                )
            )
            XCTFail("Recording trips are not editable")
        } catch {
            XCTAssertEqual(
                error as? TripStoreError,
                .segmentEditingRequiresCompletedTrip(actual: .recording)
            )
        }
        _ = try await store.completeTrip(
            tripId: recording.id,
            at: recording.startedAt,
            eventId: "zero-complete"
        )
        do {
            _ = try await store.fetchTripSegmentSnapshot(tripId: recording.id)
            XCTFail("Zero duration trips are not editable")
        } catch {
            XCTAssertEqual(error as? TripStoreError, .segmentEditingRequiresPositiveDuration)
        }

        let trip = try await completedTrip(store: store, id: "valid", duration: 100)
        let end = try XCTUnwrap(trip.endedAt)
        let invalidCases: [(String, [TripSegmentInput], TripStoreError)] = [
            (
                "zero",
                [segment(id: "zero", start: trip.startedAt, end: trip.startedAt)],
                .invalidTripSegmentRange("zero")
            ),
            (
                "outside",
                [segment(id: "outside", start: trip.startedAt.addingTimeInterval(-1), end: end)],
                .tripSegmentOutsideTrip("outside")
            ),
            (
                "overlap",
                [
                    segment(id: "a", start: trip.startedAt, end: trip.startedAt.addingTimeInterval(60)),
                    segment(id: "b", start: trip.startedAt.addingTimeInterval(59), end: end),
                ],
                .overlappingTripSegments("a", "b")
            ),
            (
                "duplicate",
                [
                    segment(id: "same", start: trip.startedAt, end: trip.startedAt.addingTimeInterval(40)),
                    segment(id: "same", start: trip.startedAt.addingTimeInterval(40), end: end),
                ],
                .duplicateTripSegmentIdentifier("same")
            ),
        ]
        for (operation, segments, expectedError) in invalidCases {
            do {
                _ = try await store.replaceTripSegments(
                    ReplaceTripSegmentsCommand(
                        tripId: trip.id,
                        operationId: operation,
                        expectedSegmentRevision: 0,
                        editedAt: end,
                        segments: segments
                    )
                )
                XCTFail("Expected \(operation) to fail")
            } catch {
                XCTAssertEqual(error as? TripStoreError, expectedError)
            }
        }

        let control = segment(
            id: "control",
            start: trip.startedAt,
            end: end,
            line: "합성\n노선"
        )
        await assertSegmentError(
            store,
            command: ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: "control",
                expectedSegmentRevision: 0,
                editedAt: end,
                segments: [control]
            ),
            expected: .invalidTripSegmentLabel(field: "노선")
        )
        let tooMany = (0...SQLiteTripStore.maximumTripSegmentCount).map { index in
            segment(
                id: "segment-\(index)",
                start: trip.startedAt,
                end: end
            )
        }
        await assertSegmentError(
            store,
            command: ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: "too-many",
                expectedSegmentRevision: 0,
                editedAt: end,
                segments: tooMany
            ),
            expected: .tooManyTripSegments(maximum: SQLiteTripStore.maximumTripSegmentCount)
        )

        let snapshotAfterValidation = try await store.fetchTripSegmentSnapshot(tripId: trip.id)
        let detailsAfterValidation = try await store.fetchTripDetails(id: trip.id)
        XCTAssertEqual(snapshotAfterValidation?.revision, 0)
        XCTAssertEqual(detailsAfterValidation?.trip.revision, trip.revision)
    }

    func testInsertFailureRollsBackSnapshotAndTripRevision() async throws {
        let database = try SegmentTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store, duration: 100)
        let end = try XCTUnwrap(trip.endedAt)
        try executeSQL(
            database.url,
            """
            CREATE TRIGGER reject_second_segment
            BEFORE INSERT ON trip_segment_annotations
            WHEN NEW.id = 'reject'
            BEGIN SELECT RAISE(ABORT, 'synthetic transaction failure'); END
            """
        )

        do {
            _ = try await store.replaceTripSegments(
                ReplaceTripSegmentsCommand(
                    tripId: trip.id,
                    operationId: "rollback-operation",
                    expectedSegmentRevision: 0,
                    editedAt: end,
                    segments: [
                        segment(id: "first", start: trip.startedAt, end: trip.startedAt.addingTimeInterval(50)),
                        segment(id: "reject", start: trip.startedAt.addingTimeInterval(50), end: end),
                    ]
                )
            )
            XCTFail("The trigger must abort the complete snapshot transaction")
        } catch {
            XCTAssertNotNil(error as? TripStoreError)
        }

        let snapshotAfterFailure = try await store.fetchTripSegmentSnapshot(tripId: trip.id)
        let detailsAfterFailure = try await store.fetchTripDetails(id: trip.id)
        XCTAssertEqual(snapshotAfterFailure?.revision, 0)
        XCTAssertEqual(detailsAfterFailure?.trip.revision, trip.revision)
        XCTAssertEqual(try scalarInt(database.url, "SELECT COUNT(*) FROM trip_segment_revisions"), 0)
        XCTAssertEqual(try scalarInt(database.url, "SELECT COUNT(*) FROM trip_segment_annotations"), 0)
    }

    func testTripDeletionCascadesCurrentHistoryAndOperations() async throws {
        let database = try SegmentTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store, duration: 10)
        let end = try XCTUnwrap(trip.endedAt)
        let input = segment(id: "segment", start: trip.startedAt, end: end)
        _ = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: "revision-1",
                expectedSegmentRevision: 0,
                editedAt: end,
                segments: [input]
            )
        )
        _ = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: "revision-2",
                expectedSegmentRevision: 1,
                editedAt: end.addingTimeInterval(1),
                segments: []
            )
        )
        let populated = try await store.storageCounts()
        XCTAssertEqual(populated.segmentRevisions, 2)
        XCTAssertEqual(populated.segmentAnnotations, 1)

        let loadedDeleteContext = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let deleteContext = try XCTUnwrap(loadedDeleteContext).context
        try await store.deleteTrip(
            DeleteTripCommand(tripId: trip.id, expectedGeneration: deleteContext.generation)
        )
        let empty = try await store.storageCounts()
        XCTAssertEqual(empty.segmentRevisions, 0)
        XCTAssertEqual(empty.segmentAnnotations, 0)
        do {
            _ = try await store.replaceTripSegments(
                ReplaceTripSegmentsCommand(
                    tripId: trip.id,
                    operationId: "revision-1",
                    expectedSegmentRevision: 0,
                    editedAt: end,
                    segments: [input]
                )
            )
            XCTFail("A late retry must not recreate a deleted trip")
        } catch {
            XCTAssertEqual(error as? TripStoreError, .tripNotFound(trip.id))
        }
    }
}

private extension TripSegmentStoreTests {
    func startCommand(id: String, startedAt: Date? = nil) -> StartTripCommand {
        StartTripCommand(
            id: id,
            startedAt: startedAt ?? start,
            recordingMode: .manual,
            captureOrigin: .uiTest,
            eventId: "start-\(id)"
        )
    }

    func completedTrip(
        store: SQLiteTripStore,
        id: String = "trip",
        duration: TimeInterval,
        startedAt: Date? = nil
    ) async throws -> TripRecord {
        let startedAt = startedAt ?? start
        _ = try await store.startTrip(startCommand(id: id, startedAt: startedAt))
        return try await store.completeTrip(
            tripId: id,
            at: startedAt.addingTimeInterval(duration),
            eventId: "complete-\(id)"
        )
    }

    func segment(
        id: String,
        start: Date,
        end: Date,
        environment: TripSegmentEnvironment = .unknown,
        activity: TripSegmentActivity = .unknown,
        line: String? = nil,
        origin: String? = nil,
        destination: String? = nil,
        transfer: Bool = false
    ) -> TripSegmentInput {
        TripSegmentInput(
            id: id,
            startedAt: start,
            endedAt: end,
            environment: environment,
            activity: activity,
            lineLabel: line,
            originStationLabel: origin,
            destinationStationLabel: destination,
            isTransfer: transfer
        )
    }

    func assertSegmentError(
        _ store: SQLiteTripStore,
        command: ReplaceTripSegmentsCommand,
        expected: TripStoreError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await store.replaceTripSegments(command)
            XCTFail("Expected command to fail", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? TripStoreError, expected, file: file, line: line)
        }
    }

    func createVersionOneDatabase(at url: URL) throws {
        try executeSQL(
            url,
            """
            PRAGMA foreign_keys = ON;
            CREATE TABLE trips (
              id TEXT PRIMARY KEY NOT NULL, started_at REAL NOT NULL, ended_at REAL,
              state TEXT NOT NULL, time_zone TEXT NOT NULL, revision INTEGER NOT NULL,
              recording_mode TEXT NOT NULL, initial_recording_mode TEXT NOT NULL,
              last_checkpoint_at REAL NOT NULL, capture_origin TEXT NOT NULL
            );
            CREATE UNIQUE INDEX one_unfinished_trip
              ON trips ((1)) WHERE state IN ('recording','interrupted');
            CREATE TABLE location_samples (
              id TEXT PRIMARY KEY NOT NULL,
              trip_id TEXT NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
              observed_at REAL NOT NULL, received_at REAL NOT NULL,
              latitude REAL NOT NULL, longitude REAL NOT NULL,
              horizontal_accuracy REAL NOT NULL, source TEXT NOT NULL,
              UNIQUE (trip_id, source, observed_at, latitude, longitude, horizontal_accuracy)
            );
            CREATE TABLE session_events (
              id TEXT PRIMARY KEY NOT NULL,
              trip_id TEXT NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
              occurred_at REAL NOT NULL, kind TEXT NOT NULL, reason TEXT NOT NULL,
              gap_started_at REAL, gap_ended_at REAL, rejected_sample_count INTEGER,
              target_recording_mode TEXT
            );
            CREATE TABLE append_operations (
              id TEXT PRIMARY KEY NOT NULL,
              trip_id TEXT NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
              committed_at REAL NOT NULL, payload_digest TEXT NOT NULL,
              inserted_count INTEGER NOT NULL, duplicate_count INTEGER NOT NULL,
              rejected_count INTEGER NOT NULL
            );
            INSERT INTO trips VALUES
              ('legacy-trip', 1800057000, 1800058800, 'completed', 'Asia/Seoul', 2,
               'gps', 'gps', 1800058800, 'ui_test');
            INSERT INTO location_samples VALUES
              ('legacy-sample', 'legacy-trip', 1800057001, 1800057002, 37.5, 127, 5, 'ui_test');
            INSERT INTO session_events VALUES
              ('legacy-start', 'legacy-trip', 1800057000, 'started', 'user_started', NULL, NULL, NULL, NULL),
              ('legacy-complete', 'legacy-trip', 1800058800, 'completed', 'user_completed', NULL, NULL, NULL, NULL);
            INSERT INTO append_operations VALUES
              ('legacy-append', 'legacy-trip', 1800057002, 'digest', 1, 0, 0);
            PRAGMA user_version = 1;
            """
        )
    }

    func executeSQL(_ url: URL, _ sql: String) throws {
        var connection: OpaquePointer?
        guard sqlite3_open(url.path, &connection) == SQLITE_OK, let connection else {
            throw NSError(domain: "TripSegmentStoreTests", code: 1)
        }
        defer { sqlite3_close(connection) }
        var message: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(connection, sql, nil, nil, &message)
        guard result == SQLITE_OK else {
            let text = message.map { String(cString: $0) }
                ?? String(cString: sqlite3_errmsg(connection))
            sqlite3_free(message)
            throw NSError(domain: "TripSegmentStoreTests", code: Int(result), userInfo: [NSLocalizedDescriptionKey: text])
        }
    }

    func scalarInt(_ url: URL, _ sql: String) throws -> Int {
        Int(try scalarInt64(url, sql))
    }

    func scalarText(_ url: URL, _ sql: String) throws -> String {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let connection else { throw NSError(domain: "TripSegmentStoreTests", code: 2) }
        defer { sqlite3_close(connection) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw NSError(domain: "TripSegmentStoreTests", code: 3) }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let value = sqlite3_column_text(statement, 0) else {
            throw NSError(domain: "TripSegmentStoreTests", code: 4)
        }
        return String(cString: value)
    }

    func scalarInt64(_ url: URL, _ sql: String) throws -> Int64 {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let connection else { throw NSError(domain: "TripSegmentStoreTests", code: 5) }
        defer { sqlite3_close(connection) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw NSError(domain: "TripSegmentStoreTests", code: 6) }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw NSError(domain: "TripSegmentStoreTests", code: 7)
        }
        return sqlite3_column_int64(statement, 0)
    }
}

private enum SegmentMutationOutcome: Equatable, Sendable {
    case revision(Int)
    case error(TripStoreError)
}

private func openTripStore(at url: URL) async throws -> SQLiteTripStore {
    try SQLiteTripStore(databaseURL: url)
}

private func segmentMutationOutcome(
    _ store: SQLiteTripStore,
    _ command: ReplaceTripSegmentsCommand
) async -> SegmentMutationOutcome {
    do {
        return .revision(try await store.replaceTripSegments(command).revision)
    } catch let error as TripStoreError {
        return .error(error)
    } catch {
        return .error(.databaseFailure(String(describing: error)))
    }
}

private final class SegmentTemporaryDatabase {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TripSegmentStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("trips.sqlite")
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}
