import Foundation
import SQLite3
import XCTest
@testable import TripCore

final class TripCalculationHistoryFailureTests: XCTestCase {
    func testHistoryInsertAbortRollsBackCountsAndSnapshot() async throws {
        let database = try HistoryFailureDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store, id: "insert-trip", start: 1_901_000_000)
        let beforeHistory = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let before = try XCTUnwrap(beforeHistory)
        let countsBefore = try await store.storageCounts()
        try executeSQL(
            database.url,
            """
            CREATE TRIGGER abort_history_insert BEFORE INSERT ON trip_calculation_history
            BEGIN SELECT RAISE(ABORT, 'synthetic history insert failure'); END;
            """
        )

        await assertDatabaseFailure {
            _ = try await store.saveTripCalculation(self.saveCommand(snapshot: before, inputId: "insert"))
        }

        let afterHistory = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let after = try XCTUnwrap(afterHistory)
        XCTAssertEqual(after.trip.revision, before.trip.revision)
        XCTAssertEqual(after.segmentRevision, before.segmentRevision)
        XCTAssertEqual(after.context, before.context)
        XCTAssertEqual(after.histories, before.histories)
        let countsAfter = try await store.storageCounts()
        XCTAssertEqual(countsAfter, countsBefore)
    }

    func testDeleteEpochUpdateAbortRestoresDeletedHistoryRow() async throws {
        let database = try HistoryFailureDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store, id: "epoch-trip", start: 1_901_010_000)
        let initialHistory = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let snapshot = try XCTUnwrap(initialHistory)
        let save = saveCommand(snapshot: snapshot, inputId: "epoch-history")
        _ = try await store.saveTripCalculation(save)
        let beforeHistory = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let before = try XCTUnwrap(beforeHistory)
        try executeSQL(
            database.url,
            """
            CREATE TRIGGER abort_context_epoch BEFORE UPDATE OF deletion_epoch ON trip_calculation_contexts
            BEGIN SELECT RAISE(ABORT, 'synthetic epoch update failure'); END;
            """
        )

        await assertDatabaseFailure {
            _ = try await store.deleteTripCalculation(
                DeleteTripCalculationCommand(
                    tripId: trip.id,
                    inputId: save.inputId,
                    expectedGeneration: before.context.generation,
                    expectedDeletionEpoch: before.context.deletionEpoch
                )
            )
        }

        let afterHistory = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let after = try XCTUnwrap(afterHistory)
        XCTAssertEqual(after.context, before.context)
        XCTAssertEqual(after.histories, before.histories)
        let restored = try await store.fetchTripCalculation(tripId: trip.id, inputId: save.inputId)
        XCTAssertNotNil(restored)
    }

    func testTripDeleteCascadeAbortPreservesTripRawDataContextAndHistory() async throws {
        let database = try HistoryFailureDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store, id: "cascade-trip", start: 1_901_020_000, withRawSample: true)
        let initialHistory = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let snapshot = try XCTUnwrap(initialHistory)
        let save = saveCommand(snapshot: snapshot, inputId: "cascade-history")
        _ = try await store.saveTripCalculation(save)
        try executeSQL(
            database.url,
            """
            CREATE TRIGGER abort_cascade_history_delete BEFORE DELETE ON trip_calculation_history
            BEGIN SELECT RAISE(ABORT, 'synthetic cascade failure'); END;
            """
        )

        await assertDatabaseFailure {
            try await store.deleteTrip(
                DeleteTripCommand(
                    tripId: trip.id,
                    expectedGeneration: snapshot.context.generation
                )
            )
        }

        let loadedDetails = try await store.fetchTripDetails(id: trip.id)
        let details = try XCTUnwrap(loadedDetails)
        let afterHistory = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let after = try XCTUnwrap(afterHistory)
        XCTAssertEqual(details.trip, trip)
        XCTAssertEqual(details.locationSamples.map(\.id), ["raw-cascade-trip"])
        XCTAssertEqual(after.context, snapshot.context)
        XCTAssertEqual(after.histories.map(\.inputId), [save.inputId])
    }

    func testTripDeleteUsesOnlyImmutableIdentityWhenOtherTripMetadataIsCorrupt() async throws {
        let database = try HistoryFailureDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(
            store: store,
            id: "corrupt-metadata-delete",
            start: 1_901_025_000,
            withRawSample: true
        )
        let loadedHistory = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let history = try XCTUnwrap(loadedHistory)
        _ = try await store.saveTripCalculation(
            saveCommand(snapshot: history, inputId: "corrupt-metadata-history")
        )
        try executeSQL(
            database.url,
            """
            PRAGMA ignore_check_constraints = ON;
            UPDATE trips SET state = 'synthetic-corrupt-state' WHERE id = 'corrupt-metadata-delete';
            """
        )

        let loadedDeleteCommand = try await store.fetchTripDeletionCommand(id: trip.id)
        let deleteCommand = try XCTUnwrap(loadedDeleteCommand)

        try await store.deleteTrip(deleteCommand)

        let counts = try await store.storageCounts()
        XCTAssertEqual(counts, StoreCounts(trips: 0, locationSamples: 0, sessionEvents: 0))
    }

    func testDeleteAllCascadeAbortRollsBackTripsHistoriesAndTemplate() async throws {
        let database = try HistoryFailureDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let source = try await completedTrip(store: store, id: "source-trip", start: 1_901_030_000)
        let other = try await completedTrip(store: store, id: "other-trip", start: 1_901_040_000)
        try await createTemplate(store: store, source: source)
        for trip in [source, other] {
            let loadedHistory = try await store.fetchTripCalculationHistory(tripId: trip.id)
            let snapshot = try XCTUnwrap(loadedHistory)
            _ = try await store.saveTripCalculation(
                saveCommand(snapshot: snapshot, inputId: "history-\(trip.id)")
            )
        }
        let before = try await store.storageCounts()
        try executeSQL(
            database.url,
            """
            CREATE TRIGGER abort_delete_all_history BEFORE DELETE ON trip_calculation_history
            BEGIN SELECT RAISE(ABORT, 'synthetic delete all cascade failure'); END;
            """
        )

        await assertDatabaseFailure { try await store.deleteAll() }

        let after = try await store.storageCounts()
        let trips = try await store.fetchTrips()
        let templates = try await store.fetchTripRouteTemplates()
        XCTAssertEqual(after, before)
        XCTAssertEqual(trips.map(\.id), ["other-trip", "source-trip"])
        XCTAssertEqual(templates.map(\.id), ["source-template"])
        for trip in [source, other] {
            let loadedHistory = try await store.fetchTripCalculationHistory(tripId: trip.id)
            let history = try XCTUnwrap(loadedHistory)
            XCTAssertEqual(history.histories.count, 1)
            XCTAssertEqual(history.context.deletionEpoch, 0)
        }
    }

    func testD16IndividualAndAllDeletionRemoveEveryOwnedTableAfterReopen() async throws {
        let database = try HistoryFailureDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let source = try await completedTrip(
            store: store,
            id: "d16-source",
            start: 1_901_060_000,
            withRawSample: true
        )
        let other = try await completedTrip(
            store: store,
            id: "d16-other",
            start: 1_901_070_000,
            withRawSample: true
        )
        try await createTemplate(
            store: store,
            source: source,
            templateID: "d16-kept-template",
            operationID: "d16-kept-template-create",
            segmentOperationID: "d16-source-segments"
        )
        let loadedSourceHistory = try await store.fetchTripCalculationHistory(tripId: source.id)
        let sourceHistory = try XCTUnwrap(loadedSourceHistory)
        _ = try await store.saveTripCalculation(
            saveCommand(snapshot: sourceHistory, inputId: "d16-source-history-a")
        )
        _ = try await store.saveTripCalculation(
            saveCommand(snapshot: sourceHistory, inputId: "d16-source-history-b")
        )
        let loadedOtherHistory = try await store.fetchTripCalculationHistory(tripId: other.id)
        let otherHistory = try XCTUnwrap(loadedOtherHistory)
        _ = try await store.saveTripCalculation(
            saveCommand(snapshot: otherHistory, inputId: "d16-other-history")
        )
        _ = try await store.createTripRouteTemplate(
            CreateTripRouteTemplateCommand(
                templateId: "d16-deleted-template",
                operationId: "d16-deleted-template-create",
                name: "Synthetic deleted template",
                createdAt: try XCTUnwrap(source.endedAt).addingTimeInterval(1),
                sourceTripId: source.id,
                expectedSourceSegmentRevision: sourceHistory.segmentRevision
            )
        )
        try await store.deleteTripRouteTemplate(
            DeleteTripRouteTemplateCommand(
                templateId: "d16-deleted-template",
                operationId: "d16-deleted-template-delete",
                deletedAt: try XCTUnwrap(source.endedAt).addingTimeInterval(2)
            )
        )

        XCTAssertEqual(try scalarCount(database.url, table: "append_operations"), 2)
        let populatedCounts = try await store.storageCounts()
        XCTAssertEqual(populatedCounts.calculationHistories, 3)
        try await store.deleteTrip(
            DeleteTripCommand(
                tripId: source.id,
                expectedGeneration: sourceHistory.context.generation
            )
        )

        let afterIndividualDelete = try SQLiteTripStore(databaseURL: database.url)
        let deletedSource = try await afterIndividualDelete.fetchTripDetails(id: source.id)
        let preservedOther = try await afterIndividualDelete.fetchTripDetails(id: other.id)
        let preservedTemplates = try await afterIndividualDelete.fetchTripRouteTemplates()
        XCTAssertNil(deletedSource)
        XCTAssertNotNil(preservedOther)
        XCTAssertEqual(preservedTemplates.map(\.id), ["d16-kept-template"])
        XCTAssertEqual(try scalarCount(database.url, table: "append_operations"), 1)
        let individualCounts = try await afterIndividualDelete.storageCounts()
        XCTAssertEqual(individualCounts.calculationHistories, 1)

        try await afterIndividualDelete.deleteAll()
        let reopenedEmpty = try SQLiteTripStore(databaseURL: database.url)
        let emptyCounts = try await reopenedEmpty.storageCounts()
        XCTAssertEqual(emptyCounts, StoreCounts(trips: 0, locationSamples: 0, sessionEvents: 0))
        for table in [
            "trips",
            "location_samples",
            "session_events",
            "append_operations",
            "trip_segment_revisions",
            "trip_segment_annotations",
            "trip_route_templates",
            "trip_route_template_segments",
            "trip_route_template_operations",
            "trip_route_template_tombstones",
            "trip_calculation_contexts",
            "trip_calculation_history",
        ] {
            XCTAssertEqual(try scalarCount(database.url, table: table), 0, table)
        }
    }
}

private extension TripCalculationHistoryFailureTests {
    func completedTrip(
        store: SQLiteTripStore,
        id: String,
        start: TimeInterval,
        withRawSample: Bool = false
    ) async throws -> TripRecord {
        let startedAt = Date(timeIntervalSince1970: start)
        _ = try await store.startTrip(
            StartTripCommand(
                id: id,
                startedAt: startedAt,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "start-\(id)"
            )
        )
        if withRawSample {
            _ = try await store.appendLocationSamples(
                tripId: id,
                samples: [
                    LocationSampleInput(
                        id: "raw-\(id)",
                        observedAt: startedAt.addingTimeInterval(30),
                        receivedAt: startedAt.addingTimeInterval(31),
                        latitude: 37.5,
                        longitude: 127.0,
                        horizontalAccuracy: 5,
                        source: .uiTest
                    ),
                ],
                committedAt: startedAt.addingTimeInterval(31),
                operationId: "raw-operation-\(id)"
            )
        }
        return try await store.completeTrip(
            tripId: id,
            at: startedAt.addingTimeInterval(1_800),
            eventId: "complete-\(id)"
        )
    }

    func saveCommand(
        snapshot: TripCalculationHistorySnapshot,
        inputId: String
    ) -> SaveTripCalculationCommand {
        SaveTripCalculationCommand(
            tripId: snapshot.trip.id,
            inputId: inputId,
            kind: .outdoorStationScenario,
            policyVersion: "outdoor_station_scenario_v1",
            modelVersion: "outdoor_station_scenario_v1",
            archiveFormat: .outdoorStationArchiveV1,
            expectedGeneration: snapshot.context.generation,
            expectedDeletionEpoch: snapshot.context.deletionEpoch,
            expectedTripRevision: snapshot.trip.revision,
            expectedSegmentRevision: snapshot.segmentRevision,
            expectedTripStartedAt: snapshot.trip.startedAt,
            expectedTripEndedAt: snapshot.trip.endedAt!,
            expectedTimeZone: snapshot.trip.timeZone,
            expectedCaptureOrigin: snapshot.trip.captureOrigin,
            isSynthetic: true,
            createdAt: Date(timeIntervalSince1970: 1_901_050_000),
            archive: Data("synthetic archive".utf8)
        )
    }

    func createTemplate(
        store: SQLiteTripStore,
        source: TripRecord,
        templateID: String = "source-template",
        operationID: String = "source-template-create",
        segmentOperationID: String = "source-segments"
    ) async throws {
        let endedAt = try XCTUnwrap(source.endedAt)
        let snapshot = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: source.id,
                operationId: segmentOperationID,
                expectedSegmentRevision: 0,
                editedAt: endedAt,
                segments: [
                    TripSegmentInput(
                        id: "source-segment",
                        startedAt: source.startedAt,
                        endedAt: endedAt,
                        environment: .outdoor,
                        activity: .walking
                    ),
                ]
            )
        )
        _ = try await store.createTripRouteTemplate(
            CreateTripRouteTemplateCommand(
                templateId: templateID,
                operationId: operationID,
                name: "Synthetic source template",
                createdAt: endedAt,
                sourceTripId: source.id,
                expectedSourceSegmentRevision: snapshot.revision
            )
        )
    }

    func assertDatabaseFailure(
        _ operation: @escaping () async throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await operation()
            XCTFail("Expected database failure", file: file, line: line)
        } catch {
            guard case .databaseFailure = error as? TripStoreError else {
                XCTFail("Expected database failure, got \(error)", file: file, line: line)
                return
            }
        }
    }
}

private func executeSQL(_ url: URL, _ sql: String) throws {
    var database: OpaquePointer?
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
          let database else {
        throw TripStoreError.databaseOpenFailed("failure test sqlite open")
    }
    defer { sqlite3_close(database) }
    guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
        throw TripStoreError.databaseFailure(String(cString: sqlite3_errmsg(database)))
    }
}

private func scalarCount(_ url: URL, table: String) throws -> Int {
    var database: OpaquePointer?
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
          let database else {
        throw TripStoreError.databaseOpenFailed("D16 count sqlite open")
    }
    defer { sqlite3_close(database) }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM \(table)", -1, &statement, nil)
            == SQLITE_OK,
          let statement else {
        throw TripStoreError.databaseFailure("D16 count sqlite prepare")
    }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else {
        throw TripStoreError.databaseFailure("D16 count sqlite row")
    }
    return Int(sqlite3_column_int64(statement, 0))
}

private final class HistoryFailureDatabase {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TripCalculationHistoryFailureTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("trip.sqlite")
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}
