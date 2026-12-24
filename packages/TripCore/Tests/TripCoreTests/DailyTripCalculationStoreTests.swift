import Foundation
import SQLite3
import XCTest
@testable import TripCore

final class DailyTripCalculationStoreTests: XCTestCase {
    func testAtomicDaySnapshotFiltersOriginAndRequiresExactSelectionIdentity() async throws {
        let database = try TemporaryDailyDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let start = utc("2026-09-14T00:00:00Z")
        let device = try await completedTrip(
            store: store,
            id: "device",
            start: start,
            end: start.addingTimeInterval(600),
            origin: .device
        )
        _ = try await completedTrip(
            store: store,
            id: "simulator",
            start: start,
            end: start.addingTimeInterval(600),
            origin: .simulator
        )
        let saved = try await save(store: store, trip: device, inputID: "input", archive: Data("one".utf8))
        let initial = try await store.fetchDailyTripCalculationSnapshot(
            request(date: "2026-09-14")
        )

        XCTAssertEqual(initial.entries.map(\.id), ["device"])
        XCTAssertEqual(initial.entries[0].selectionStatus, .notSelected)
        XCTAssertEqual(initial.entries[0].histories, [saved.header])
        let context = initial.entries[0].context
        let selection = DailyTripCalculationSelection(
            tripId: device.id,
            generation: context.generation,
            deletionEpoch: context.deletionEpoch,
            inputId: saved.header.inputId,
            header: saved.header
        )
        let selected = try await store.fetchDailyTripCalculationSnapshot(
            request(date: "2026-09-14", selections: [selection])
        )
        XCTAssertEqual(selected.entries[0].selectionStatus, .available)
        XCTAssertEqual(selected.entries[0].selectedRecord, saved)

        let deleted = try await store.deleteTripCalculation(
            DeleteTripCalculationCommand(
                tripId: device.id,
                inputId: saved.header.inputId,
                expectedGeneration: context.generation,
                expectedDeletionEpoch: context.deletionEpoch
            )
        )
        XCTAssertTrue(deleted.didDelete)
        let stale = try await store.fetchDailyTripCalculationSnapshot(
            request(date: "2026-09-14", selections: [selection])
        )
        XCTAssertEqual(stale.entries[0].selectionStatus, .identityChanged)
        XCTAssertNil(stale.entries[0].selectedRecord)
    }

    func testCorruptSelectedPayloadIsIsolatedFromOtherSelectedTrip() async throws {
        let database = try TemporaryDailyDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let start = utc("2026-09-14T02:00:00Z")
        let firstTrip = try await completedTrip(
            store: store,
            id: "first",
            start: start,
            end: start.addingTimeInterval(300),
            origin: .device
        )
        let secondTrip = try await completedTrip(
            store: store,
            id: "second",
            start: start.addingTimeInterval(300),
            end: start.addingTimeInterval(600),
            origin: .device
        )
        let first = try await save(store: store, trip: firstTrip, inputID: "first-input", archive: Data("aaa".utf8))
        let second = try await save(store: store, trip: secondTrip, inputID: "second-input", archive: Data("bbb".utf8))
        let before = try await store.fetchDailyTripCalculationSnapshot(
            request(date: "2026-09-14")
        )
        let contexts = Dictionary(uniqueKeysWithValues: before.entries.map { ($0.id, $0.context) })

        try corruptPayload(database: database.url, tripID: firstTrip.id, inputID: first.header.inputId)
        let selected = try await store.fetchDailyTripCalculationSnapshot(
            request(
                date: "2026-09-14",
                selections: [
                    selection(record: first, context: try XCTUnwrap(contexts[firstTrip.id])),
                    selection(record: second, context: try XCTUnwrap(contexts[secondTrip.id])),
                ]
            )
        )
        XCTAssertEqual(selected.entries.first(where: { $0.id == "first" })?.selectionStatus, .unreadable)
        XCTAssertNil(selected.entries.first(where: { $0.id == "first" })?.selectedRecord)
        XCTAssertEqual(selected.entries.first(where: { $0.id == "second" })?.selectionStatus, .available)
        XCTAssertEqual(selected.entries.first(where: { $0.id == "second" })?.selectedRecord, second)
    }

    func testInvalidRangeDuplicateAndOutsideSelectionsAreExplicitErrors() async throws {
        let database = try TemporaryDailyDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let start = utc("2026-09-14T04:00:00Z")
        let trip = try await completedTrip(
            store: store,
            id: "trip",
            start: start,
            end: start.addingTimeInterval(300),
            origin: .device
        )
        let record = try await save(store: store, trip: trip, inputID: "input", archive: Data("abc".utf8))
        let initial = try await store.fetchDailyTripCalculationSnapshot(
            request(date: "2026-09-14")
        )
        let value = selection(record: record, context: initial.entries[0].context)

        await assertError(.invalidDailyTripReportRange) {
            _ = try await store.fetchDailyTripCalculationSnapshot(
                self.request(date: "2026-02-30")
            )
        }
        await assertError(.duplicateDailyTripReportSelection("trip")) {
            _ = try await store.fetchDailyTripCalculationSnapshot(
                self.request(date: "2026-09-14", selections: [value, value])
            )
        }
        let outside = DailyTripCalculationSelection(
            tripId: "outside",
            generation: value.generation,
            deletionEpoch: value.deletionEpoch,
            inputId: value.inputId,
            header: TripCalculationHistoryHeader(
                inputId: value.header.inputId,
                tripId: "outside",
                kind: value.header.kind,
                policyVersion: value.header.policyVersion,
                modelVersion: value.header.modelVersion,
                archiveFormat: value.header.archiveFormat,
                tripRevision: value.header.tripRevision,
                segmentRevision: value.header.segmentRevision,
                tripStartedAt: value.header.tripStartedAt,
                tripEndedAt: value.header.tripEndedAt,
                timeZone: value.header.timeZone,
                captureOrigin: value.header.captureOrigin,
                isSynthetic: value.header.isSynthetic,
                createdAt: value.header.createdAt,
                payloadByteCount: value.header.payloadByteCount,
                payloadDigest: value.header.payloadDigest
            )
        )
        let orphan = try await store.fetchDailyTripCalculationSnapshot(
            self.request(date: "2026-09-14", selections: [outside])
        )
        XCTAssertEqual(orphan.orphanedSelections, [outside])
    }

    func testUTF8ExactIdentityKeepsSingleNFDAndRejectsCanonicalAmbiguity() async throws {
        let database = try TemporaryDailyDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let start = utc("2026-09-14T06:00:00Z")
        let nfdTripID = "cafe\u{301}"
        let nfcTripID = "caf\u{E9}"
        let nfdPolicy = "mode\u{301}"
        let nfcPolicy = "mod\u{E9}"
        let trip = try await completedTrip(
            store: store,
            id: nfdTripID,
            start: start,
            end: start.addingTimeInterval(300),
            origin: .device
        )
        let saved = try await save(
            store: store,
            trip: trip,
            inputID: "input-nfd",
            archive: Data("nfd".utf8),
            policyVersion: nfdPolicy,
            modelVersion: nfdPolicy
        )
        let initial = try await store.fetchDailyTripCalculationSnapshot(
            request(date: "2026-09-14")
        )
        XCTAssertTrue(initial.entries[0].trip.id.utf8.elementsEqual(nfdTripID.utf8))

        let context = initial.entries[0].context
        let aliasTripHeader = copyHeader(saved.header, tripId: nfcTripID)
        let aliasTripSelection = DailyTripCalculationSelection(
            tripId: nfcTripID,
            generation: context.generation,
            deletionEpoch: context.deletionEpoch,
            inputId: saved.header.inputId,
            header: aliasTripHeader
        )
        let orphan = try await store.fetchDailyTripCalculationSnapshot(
            request(date: "2026-09-14", selections: [aliasTripSelection])
        )
        XCTAssertEqual(orphan.entries[0].selectionStatus, .notSelected)
        XCTAssertEqual(orphan.orphanedSelections.count, 1)
        XCTAssertTrue(orphan.orphanedSelections[0].tripId.utf8.elementsEqual(nfcTripID.utf8))

        let aliasHeader = copyHeader(saved.header, policyVersion: nfcPolicy)
        let aliasHeaderSelection = DailyTripCalculationSelection(
            tripId: nfdTripID,
            generation: context.generation,
            deletionEpoch: context.deletionEpoch,
            inputId: saved.header.inputId,
            header: aliasHeader
        )
        let changed = try await store.fetchDailyTripCalculationSnapshot(
            request(date: "2026-09-14", selections: [aliasHeaderSelection])
        )
        XCTAssertEqual(changed.entries[0].selectionStatus, .identityChanged)

        let nulSelection = DailyTripCalculationSelection(
            tripId: "\(nfdTripID)\0suffix",
            generation: context.generation,
            deletionEpoch: context.deletionEpoch,
            inputId: saved.header.inputId,
            header: copyHeader(saved.header, tripId: "\(nfdTripID)\0suffix")
        )
        await assertError(.invalidIdentifier) {
            _ = try await store.fetchDailyTripCalculationSnapshot(
                self.request(date: "2026-09-14", selections: [nulSelection])
            )
        }

        _ = try await completedTrip(
            store: store,
            id: nfcTripID,
            start: start.addingTimeInterval(300),
            end: start.addingTimeInterval(600),
            origin: .device
        )
        await assertError(.corruptStoredValue("dailyTripReport.ambiguousTripId")) {
            _ = try await store.fetchDailyTripCalculationSnapshot(
                self.request(date: "2026-09-14")
            )
        }
    }

    func testCorruptCompletedMetadataAndLatestSegmentMetadataFailTheWholeRead() async throws {
        let tripDatabase = try TemporaryDailyDatabase()
        let tripStore = try SQLiteTripStore(databaseURL: tripDatabase.url)
        let start = utc("2026-09-14T08:00:00Z")
        _ = try await completedTrip(
            store: tripStore,
            id: "in-day",
            start: start,
            end: start.addingTimeInterval(300),
            origin: .device
        )
        _ = try await completedTrip(
            store: tripStore,
            id: "outside-day",
            start: utc("2026-08-01T00:00:00Z"),
            end: utc("2026-08-01T00:05:00Z"),
            origin: .device
        )
        try rawExecute(
            tripDatabase.url,
            sql: "PRAGMA ignore_check_constraints=ON; UPDATE trips SET time_zone='Etc/UTC' WHERE id='outside-day'"
        )
        await assertError(.corruptStoredValue("dailyTripReport.trip")) {
            _ = try await tripStore.fetchDailyTripCalculationSnapshot(
                self.request(date: "2026-09-14")
            )
        }

        let segmentDatabase = try TemporaryDailyDatabase()
        let segmentStore = try SQLiteTripStore(databaseURL: segmentDatabase.url)
        let segmentTrip = try await completedTrip(
            store: segmentStore,
            id: "segment-trip",
            start: start,
            end: start.addingTimeInterval(300),
            origin: .device
        )
        _ = try await segmentStore.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: segmentTrip.id,
                operationId: "segment-op",
                expectedSegmentRevision: 0,
                editedAt: try XCTUnwrap(segmentTrip.endedAt),
                segments: [
                    TripSegmentInput(
                        id: "segment",
                        startedAt: segmentTrip.startedAt,
                        endedAt: try XCTUnwrap(segmentTrip.endedAt),
                        environment: .outdoor,
                        activity: .walking
                    )
                ]
            )
        )
        try rawExecute(
            segmentDatabase.url,
            sql: """
            UPDATE trip_segment_revisions
            SET trip_revision=(SELECT revision + 997 FROM trips WHERE id='segment-trip')
            WHERE trip_id='segment-trip'
            """
        )
        await assertError(.corruptStoredValue("dailyTripReport.segmentRevision")) {
            _ = try await segmentStore.fetchDailyTripCalculationSnapshot(
                self.request(date: "2026-09-14")
            )
        }
        try rawExecute(
            segmentDatabase.url,
            sql: """
            UPDATE trip_segment_revisions
            SET trip_revision=(SELECT revision FROM trips WHERE id='segment-trip')
            WHERE trip_id='segment-trip'
            """
        )
        try rawExecute(
            segmentDatabase.url,
            sql: "UPDATE trip_segment_revisions SET payload_digest='bad' WHERE trip_id='segment-trip'"
        )
        await assertError(.corruptStoredValue("dailyTripReport.segmentRevision")) {
            _ = try await segmentStore.fetchDailyTripCalculationSnapshot(
                self.request(date: "2026-09-14")
            )
        }

        let nulDatabase = try TemporaryDailyDatabase()
        let nulStore = try SQLiteTripStore(databaseURL: nulDatabase.url)
        try rawExecute(
            nulDatabase.url,
            sql: """
            INSERT INTO trips
              (id, started_at, ended_at, state, time_zone, revision, recording_mode,
               initial_recording_mode, last_checkpoint_at, capture_origin)
            VALUES
              (CAST(X'6E756C006964' AS TEXT), 1789372800, 1789373100, 'completed',
               'Asia/Seoul', 2, 'manual', 'manual', 1789373100, 'device')
            """
        )
        await assertError(.corruptStoredValue("dailyTripReport.trip.id")) {
            _ = try await nulStore.fetchDailyTripCalculationSnapshot(
                self.request(date: "2026-09-14")
            )
        }
    }
}

private extension DailyTripCalculationStoreTests {
    func request(
        date: String,
        selections: [DailyTripCalculationSelection] = []
    ) -> DailyTripCalculationSnapshotRequest {
        .init(date: date, captureOrigin: .device, selections: selections)
    }

    func selection(
        record: TripCalculationHistoryRecord,
        context: TripCalculationContext
    ) -> DailyTripCalculationSelection {
        .init(
            tripId: record.header.tripId,
            generation: context.generation,
            deletionEpoch: context.deletionEpoch,
            inputId: record.header.inputId,
            header: record.header
        )
    }

    func completedTrip(
        store: SQLiteTripStore,
        id: String,
        start: Date,
        end: Date,
        origin: CaptureOrigin
    ) async throws -> TripRecord {
        _ = try await store.startTrip(
            StartTripCommand(
                id: id,
                startedAt: start,
                recordingMode: .manual,
                captureOrigin: origin,
                eventId: "start-\(id)"
            )
        )
        return try await store.completeTrip(
            tripId: id,
            at: end,
            eventId: "end-\(id)"
        )
    }

    func save(
        store: SQLiteTripStore,
        trip: TripRecord,
        inputID: String,
        archive: Data,
        policyVersion: String = "outdoor_station_scenario_v1",
        modelVersion: String = "outdoor_station_scenario_v1"
    ) async throws -> TripCalculationHistoryRecord {
        let loaded = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let history = try XCTUnwrap(loaded)
        return try await store.saveTripCalculation(
            SaveTripCalculationCommand(
                tripId: trip.id,
                inputId: inputID,
                kind: .outdoorStationScenario,
                policyVersion: policyVersion,
                modelVersion: modelVersion,
                archiveFormat: .outdoorStationArchiveV1,
                expectedGeneration: history.context.generation,
                expectedDeletionEpoch: history.context.deletionEpoch,
                expectedTripRevision: trip.revision,
                expectedSegmentRevision: 0,
                expectedTripStartedAt: trip.startedAt,
                expectedTripEndedAt: try XCTUnwrap(trip.endedAt),
                expectedTimeZone: trip.timeZone,
                expectedCaptureOrigin: trip.captureOrigin,
                isSynthetic: trip.captureOrigin != .device,
                createdAt: try XCTUnwrap(trip.endedAt),
                archive: archive
            )
        )
    }

    func copyHeader(
        _ value: TripCalculationHistoryHeader,
        tripId: String? = nil,
        policyVersion: String? = nil
    ) -> TripCalculationHistoryHeader {
        TripCalculationHistoryHeader(
            inputId: value.inputId,
            tripId: tripId ?? value.tripId,
            kind: value.kind,
            policyVersion: policyVersion ?? value.policyVersion,
            modelVersion: value.modelVersion,
            archiveFormat: value.archiveFormat,
            tripRevision: value.tripRevision,
            segmentRevision: value.segmentRevision,
            tripStartedAt: value.tripStartedAt,
            tripEndedAt: value.tripEndedAt,
            timeZone: value.timeZone,
            captureOrigin: value.captureOrigin,
            isSynthetic: value.isSynthetic,
            createdAt: value.createdAt,
            payloadByteCount: value.payloadByteCount,
            payloadDigest: value.payloadDigest
        )
    }

    func rawExecute(_ database: URL, sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(database.path, &db) == SQLITE_OK, let db else {
            throw TripStoreError.databaseOpenFailed("test")
        }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw TripStoreError.databaseFailure("test")
        }
    }

    func corruptPayload(database: URL, tripID: String, inputID: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(database.path, &db) == SQLITE_OK, let db else {
            throw TripStoreError.databaseOpenFailed("test")
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "UPDATE trip_calculation_history SET payload = X'7A7A7A' WHERE trip_id = ? AND input_id = ?",
            -1,
            &statement,
            nil
        ) == SQLITE_OK, let statement else { throw TripStoreError.databaseFailure("test") }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, tripID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        sqlite3_bind_text(statement, 2, inputID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(statement) == SQLITE_DONE else { throw TripStoreError.databaseFailure("test") }
    }

    func assertError(
        _ expected: TripStoreError,
        operation: () async throws -> Void
    ) async {
        do {
            try await operation()
            XCTFail("expected \(expected)")
        } catch {
            XCTAssertEqual(error as? TripStoreError, expected)
        }
    }

    func utc(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
}

private final class TemporaryDailyDatabase {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DailyTripStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("trips.sqlite")
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}
