import Foundation
import SQLite3
import XCTest
@testable import TripCore

final class TripCalculationHistoryStoreTests: XCTestCase {
    func testVersionThreeMigrationCreatesOneStableContextAndPreservesExistingRows() async throws {
        let database = try CalculationTemporaryDatabase()
        let url = database.url
        try await createVersionThreeFixture(at: url)

        async let first = SQLiteTripStore(databaseURL: url)
        async let second = SQLiteTripStore(databaseURL: url)
        let (firstStore, secondStore) = try await (first, second)
        let loadedFirstHistory = try await firstStore.fetchTripCalculationHistory(tripId: "legacy-trip")
        let loadedSecondHistory = try await secondStore.fetchTripCalculationHistory(tripId: "legacy-trip")
        let firstHistory = try XCTUnwrap(loadedFirstHistory)
        let secondHistory = try XCTUnwrap(loadedSecondHistory)
        XCTAssertEqual(firstHistory.context, secondHistory.context)
        XCTAssertEqual(firstHistory.context.deletionEpoch, 0)
        XCTAssertFalse(firstHistory.context.generation.isEmpty)
        XCTAssertEqual(firstHistory.trip.id, "legacy-trip")
        XCTAssertEqual(firstHistory.segmentRevision, 1)

        let reopened = try SQLiteTripStore(databaseURL: url)
        let loadedReopenedHistory = try await reopened.fetchTripCalculationHistory(tripId: "legacy-trip")
        let reopenedHistory = try XCTUnwrap(loadedReopenedHistory)
        XCTAssertEqual(reopenedHistory.context, firstHistory.context)
        XCTAssertEqual(try sqliteScalar(url, "PRAGMA user_version"), 4)
        XCTAssertEqual(try sqliteScalar(url, "SELECT COUNT(*) FROM trips"), 1)
        XCTAssertEqual(try sqliteScalar(url, "SELECT COUNT(*) FROM trip_segment_revisions"), 1)
        XCTAssertEqual(try sqliteScalar(url, "SELECT COUNT(*) FROM trip_route_templates"), 1)
        XCTAssertEqual(try sqliteScalar(url, "SELECT COUNT(*) FROM trip_calculation_contexts"), 1)
    }

    func testSaveReopenDeduplicatesAndReplaySurvivesLaterSegmentEdit() async throws {
        let database = try CalculationTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store, id: "trip-a", start: 1_900_000_000)
        let segment = try await saveSegments(store: store, trip: trip, operation: "segments-a")
        let loadedSnapshot = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let snapshot = try XCTUnwrap(loadedSnapshot)
        let command = makeSave(
            inputId: "input-a",
            payload: Data("{\"value\":1}".utf8),
            snapshot: snapshot,
            createdAt: Date(timeIntervalSince1970: 1_900_002_000.1234567)
        )

        let first = try await store.saveTripCalculation(command)
        let reopened = try SQLiteTripStore(databaseURL: database.url)
        let retry = try await reopened.saveTripCalculation(
            makeSave(
                inputId: command.inputId,
                payload: command.archive,
                snapshot: snapshot,
                createdAt: command.createdAt.addingTimeInterval(300)
            )
        )
        XCTAssertEqual(retry, first)
        XCTAssertEqual(retry.header.createdAt, first.header.createdAt)
        XCTAssertEqual(retry.header.payloadDigest.count, 64)

        _ = try await reopened.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: "segments-b",
                expectedSegmentRevision: segment.revision,
                editedAt: Date(timeIntervalSince1970: 1_900_002_500),
                segments: []
            )
        )
        let afterEditRetry = try await reopened.saveTripCalculation(command)
        XCTAssertEqual(afterEditRetry, first, "A committed save is confirmed before revision CAS")
        let loadedHistories = try await reopened.fetchTripCalculationHistory(tripId: trip.id)
        let histories = try XCTUnwrap(loadedHistories)
        XCTAssertEqual(histories.histories.count, 1)
        XCTAssertNotEqual(histories.trip.revision, first.header.tripRevision)
        XCTAssertNotEqual(histories.segmentRevision, first.header.segmentRevision)
    }

    func testFenceCASAndConflictingPayloadAreRejected() async throws {
        let database = try CalculationTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store, id: "trip-fence", start: 1_900_010_000)
        _ = try await saveSegments(store: store, trip: trip, operation: "segments-fence")
        let loadedSnapshot = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let snapshot = try XCTUnwrap(loadedSnapshot)
        let command = makeSave(inputId: "same-input", payload: Data("one".utf8), snapshot: snapshot)
        _ = try await store.saveTripCalculation(command)

        await assertError(
            { _ = try await store.saveTripCalculation(
                self.makeSave(inputId: "same-input", payload: Data("two".utf8), snapshot: snapshot)
            ) },
            expected: .conflictingCalculationHistory("same-input")
        )
        await assertError(
            { _ = try await store.saveTripCalculation(
                self.makeSave(
                    inputId: "wrong-generation",
                    payload: Data("x".utf8),
                    snapshot: snapshot,
                    generation: "different"
                )
            ) },
            expected: .staleCalculationGeneration
        )
        await assertError(
            { _ = try await store.saveTripCalculation(
                self.makeSave(
                    inputId: "wrong-epoch",
                    payload: Data("x".utf8),
                    snapshot: snapshot,
                    epoch: 1
                )
            ) },
            expected: .staleCalculationDeletionEpoch(expected: 1, actual: 0)
        )
    }

    func testDeleteEpochBlocksLateSaveAndOldDeleteAfterExplicitResave() async throws {
        let database = try CalculationTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store, id: "trip-delete", start: 1_900_020_000)
        let loadedSnapshot = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let snapshot = try XCTUnwrap(loadedSnapshot)
        let save = makeSave(inputId: "input-delete", payload: Data("payload".utf8), snapshot: snapshot)
        _ = try await store.saveTripCalculation(save)
        let deletion = DeleteTripCalculationCommand(
            tripId: trip.id,
            inputId: save.inputId,
            expectedGeneration: snapshot.context.generation,
            expectedDeletionEpoch: 0
        )

        let deleted = try await store.deleteTripCalculation(deletion)
        XCTAssertTrue(deleted.didDelete)
        XCTAssertEqual(deleted.deletionEpoch, 1)
        let retry = try await store.deleteTripCalculation(deletion)
        XCTAssertFalse(retry.didDelete)
        XCTAssertEqual(retry.deletionEpoch, 1)
        await assertError(
            { _ = try await store.saveTripCalculation(save) },
            expected: .staleCalculationDeletionEpoch(expected: 0, actual: 1)
        )

        let loadedRefreshed = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let refreshed = try XCTUnwrap(loadedRefreshed)
        _ = try await store.saveTripCalculation(
            makeSave(inputId: save.inputId, payload: save.archive, snapshot: refreshed)
        )
        await assertError(
            { _ = try await store.deleteTripCalculation(deletion) },
            expected: .staleCalculationDeletionEpoch(expected: 0, actual: 1)
        )
        let restored = try await store.fetchTripCalculation(tripId: trip.id, inputId: save.inputId)
        XCTAssertNotNil(restored)
    }

    func testArchiveLimitAndTripDeletionCascadeContextAndHistory() async throws {
        let database = try CalculationTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store, id: "trip-cascade", start: 1_900_030_000)
        let loadedSnapshot = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let snapshot = try XCTUnwrap(loadedSnapshot)
        await assertError(
            { _ = try await store.saveTripCalculation(
                self.makeSave(
                    inputId: "too-large",
                    payload: Data(count: SQLiteTripStore.maximumCalculationArchiveBytes + 1),
                    snapshot: snapshot
                )
            ) },
            expected: .calculationArchiveTooLarge(
                maximumBytes: SQLiteTripStore.maximumCalculationArchiveBytes
            )
        )
        _ = try await store.saveTripCalculation(
            makeSave(inputId: "stored", payload: Data("saved".utf8), snapshot: snapshot)
        )
        let storedCounts = try await store.storageCounts()
        XCTAssertEqual(storedCounts.calculationHistories, 1)
        try await store.deleteTrip(
            DeleteTripCommand(tripId: trip.id, expectedGeneration: snapshot.context.generation)
        )
        let counts = try await store.storageCounts()
        XCTAssertEqual(counts.calculationContexts, 0)
        XCTAssertEqual(counts.calculationHistories, 0)
        XCTAssertEqual(counts.calculationPayloadBytes, 0)
    }

    func testNonCompletedAndZeroDurationTripsCannotCreateHistory() async throws {
        let database = try CalculationTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let started = try await store.startTrip(
            StartTripCommand(
                id: "active",
                startedAt: Date(timeIntervalSince1970: 1_900_040_000),
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "start-active"
            )
        )
        let loadedActiveSnapshot = try await store.fetchTripCalculationHistory(tripId: started.id)
        let activeSnapshot = try XCTUnwrap(loadedActiveSnapshot)
        await assertError(
            { _ = try await store.saveTripCalculation(
                self.makeSave(inputId: "active-input", payload: Data("x".utf8), snapshot: activeSnapshot)
            ) },
            expected: .calculationHistoryRequiresCompletedTrip(actual: .recording)
        )
        _ = try await store.completeTrip(
            tripId: started.id,
            at: started.startedAt,
            eventId: "complete-zero"
        )
        let loadedZeroSnapshot = try await store.fetchTripCalculationHistory(tripId: started.id)
        let zeroSnapshot = try XCTUnwrap(loadedZeroSnapshot)
        await assertError(
            { _ = try await store.saveTripCalculation(
                self.makeSave(
                    inputId: "zero-input",
                    payload: Data("x".utf8),
                    snapshot: zeroSnapshot,
                    expectedEnd: zeroSnapshot.trip.startedAt.addingTimeInterval(1)
                )
            ) },
            expected: .calculationHistoryRequiresPositiveDuration
        )
    }

    func testUnknownArchiveAndCorruptPayloadAreIsolatedToSelectedHistory() async throws {
        let database = try CalculationTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store, id: "trip-isolation", start: 1_900_050_000)
        let loadedSnapshot = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let snapshot = try XCTUnwrap(loadedSnapshot)
        for inputID in ["good", "corrupt", "future"] {
            _ = try await store.saveTripCalculation(
                makeSave(
                    inputId: inputID,
                    payload: Data("payload-\(inputID)".utf8),
                    snapshot: snapshot
                )
            )
        }
        try sqliteExecute(
            database.url,
            """
            UPDATE trip_calculation_history
            SET payload_digest = '\(String(repeating: "f", count: 64))'
            WHERE trip_id = 'trip-isolation' AND input_id = 'corrupt';
            UPDATE trip_calculation_history
            SET archive_format = 'future_archive_v2'
            WHERE trip_id = 'trip-isolation' AND input_id = 'future';
            """
        )

        let loadedHistory = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let history = try XCTUnwrap(loadedHistory)
        XCTAssertEqual(history.histories.count, 3)
        XCTAssertEqual(
            history.histories.first(where: { $0.inputId == "future" })?.archiveFormat,
            "future_archive_v2"
        )
        let good = try await store.fetchTripCalculation(tripId: trip.id, inputId: "good")
        XCTAssertNotNil(good)
        await assertError(
            { _ = try await store.fetchTripCalculation(tripId: trip.id, inputId: "corrupt") },
            expected: .corruptStoredValue("calculation.payloadDigest")
        )
        let future = try await store.fetchTripCalculation(tripId: trip.id, inputId: "future")
        XCTAssertNotNil(future)
    }
}

private extension TripCalculationHistoryStoreTests {
    func createVersionThreeFixture(at url: URL) async throws {
        do {
            let store = try SQLiteTripStore(databaseURL: url)
            let trip = try await completedTrip(
                store: store,
                id: "legacy-trip",
                start: 1_899_000_000
            )
            _ = try await saveSegments(store: store, trip: trip, operation: "legacy-segments")
            _ = try await store.createTripRouteTemplate(
                CreateTripRouteTemplateCommand(
                    templateId: "legacy-template",
                    operationId: "legacy-template-create",
                    name: "합성 기존 경로",
                    createdAt: trip.endedAt!,
                    sourceTripId: trip.id,
                    expectedSourceSegmentRevision: 1
                )
            )
        }
        try sqliteExecute(
            url,
            """
            DROP TABLE trip_calculation_history;
            DROP TABLE trip_calculation_contexts;
            PRAGMA user_version = 3;
            """
        )
    }

    func completedTrip(
        store: SQLiteTripStore,
        id: String,
        start: TimeInterval
    ) async throws -> TripRecord {
        let started = Date(timeIntervalSince1970: start)
        _ = try await store.startTrip(
            StartTripCommand(
                id: id,
                startedAt: started,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "start-\(id)"
            )
        )
        return try await store.completeTrip(
            tripId: id,
            at: started.addingTimeInterval(1_800),
            eventId: "complete-\(id)"
        )
    }

    func saveSegments(
        store: SQLiteTripStore,
        trip: TripRecord,
        operation: String
    ) async throws -> TripSegmentSnapshot {
        try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: operation,
                expectedSegmentRevision: 0,
                editedAt: try XCTUnwrap(trip.endedAt),
                segments: [
                    TripSegmentInput(
                        id: "segment-\(trip.id)",
                        startedAt: trip.startedAt,
                        endedAt: try XCTUnwrap(trip.endedAt),
                        environment: .outdoor,
                        activity: .walking
                    ),
                ]
            )
        )
    }

    func makeSave(
        inputId: String,
        payload: Data,
        snapshot: TripCalculationHistorySnapshot,
        createdAt: Date = Date(timeIntervalSince1970: 1_900_100_000),
        generation: String? = nil,
        epoch: Int? = nil,
        expectedEnd: Date? = nil
    ) -> SaveTripCalculationCommand {
        SaveTripCalculationCommand(
            tripId: snapshot.trip.id,
            inputId: inputId,
            kind: .outdoorStationScenario,
            policyVersion: "outdoor_station_scenario_v1",
            modelVersion: "outdoor_station_scenario_v1",
            archiveFormat: .outdoorStationArchiveV1,
            expectedGeneration: generation ?? snapshot.context.generation,
            expectedDeletionEpoch: epoch ?? snapshot.context.deletionEpoch,
            expectedTripRevision: snapshot.trip.revision,
            expectedSegmentRevision: snapshot.segmentRevision,
            expectedTripStartedAt: snapshot.trip.startedAt,
            expectedTripEndedAt: expectedEnd ?? snapshot.trip.endedAt
                ?? snapshot.trip.startedAt.addingTimeInterval(1),
            expectedTimeZone: snapshot.trip.timeZone,
            expectedCaptureOrigin: snapshot.trip.captureOrigin,
            isSynthetic: true,
            createdAt: createdAt,
            archive: payload
        )
    }

    func assertError(
        _ operation: @escaping () async throws -> Void,
        expected: TripStoreError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await operation()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? TripStoreError, expected, file: file, line: line)
        }
    }
}

private func sqliteExecute(_ url: URL, _ sql: String) throws {
    var database: OpaquePointer?
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
          let database else {
        throw TripStoreError.databaseOpenFailed("test sqlite open")
    }
    defer { sqlite3_close(database) }
    guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
        throw TripStoreError.databaseFailure(String(cString: sqlite3_errmsg(database)))
    }
}

private func sqliteScalar(_ url: URL, _ sql: String) throws -> Int {
    var database: OpaquePointer?
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
          let database else {
        throw TripStoreError.databaseOpenFailed("test sqlite open")
    }
    defer { sqlite3_close(database) }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
          let statement else {
        throw TripStoreError.databaseFailure("test sqlite prepare")
    }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else {
        throw TripStoreError.databaseFailure("test sqlite row")
    }
    return Int(sqlite3_column_int64(statement, 0))
}

private final class CalculationTemporaryDatabase {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TripCalculationHistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("trip.sqlite")
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}
