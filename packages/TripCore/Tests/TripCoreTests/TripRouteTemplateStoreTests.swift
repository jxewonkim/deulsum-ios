import Foundation
import SQLite3
import XCTest
@testable import TripCore

final class TripRouteTemplateStoreTests: XCTestCase {
    func testVersionTwoMigrationPreservesTripAndSegmentHistory() async throws {
        let database = try RouteTemporaryDatabase()
        try createVersionTwoDatabase(at: database.url)

        let store = try SQLiteTripStore(databaseURL: database.url)
        let loadedDetails = try await store.fetchTripDetails(id: "legacy-trip")
        let loadedSnapshot = try await store.fetchTripSegmentSnapshot(tripId: "legacy-trip")
        let details = try XCTUnwrap(loadedDetails)
        let snapshot = try XCTUnwrap(loadedSnapshot)

        XCTAssertEqual(try scalarInt(database.url, "PRAGMA user_version"), 4)
        XCTAssertEqual(details.trip.revision, 3)
        XCTAssertEqual(details.locationSamples.map(\.id), ["legacy-sample"])
        XCTAssertEqual(details.sessionEvents.map(\.id), ["legacy-start", "legacy-complete"])
        XCTAssertEqual(snapshot.revision, 1)
        XCTAssertEqual(snapshot.segments.map(\.id), ["legacy-segment"])
        XCTAssertEqual(snapshot.segments[0].environment, .subwayCar)
        XCTAssertEqual(snapshot.segments[0].lineLabel, "합성 노선")
        let templates = try await store.fetchTripRouteTemplates()
        XCTAssertTrue(templates.isEmpty)
    }

    func testConcurrentVersionTwoOpenSerializesRouteTemplateMigration() async throws {
        for iteration in 0..<20 {
            let database = try RouteTemporaryDatabase()
            let url = database.url
            try createVersionTwoDatabase(at: url)
            async let first = openRouteStore(at: url)
            async let second = openRouteStore(at: url)
            let stores = try await (first, second)
            XCTAssertEqual(try scalarInt(url, "PRAGMA user_version"), 4, "iteration \(iteration)")
            XCTAssertEqual(try scalarInt(url, "SELECT COUNT(*) FROM trips"), 1)
            XCTAssertEqual(try scalarInt(url, "SELECT COUNT(*) FROM trip_segment_revisions"), 1)
            _ = stores
        }
    }

    func testCreateCopiesLatestStoredSnapshotNormalizesNameAndReplaysBeforeSourceCAS() async throws {
        let database = try RouteTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let source = try await completedTrip(
            store: store,
            id: "source",
            startedAt: Date(timeIntervalSince1970: 1_800_000_000.1234567),
            duration: 1_800
        )
        let revisionOne = try await saveSourceSegments(store: store, trip: source)
        let createdAt = try XCTUnwrap(source.endedAt).addingTimeInterval(3.1234567)
        let decomposedName = "  Cafe\u{301} 출근  "
        let command = CreateTripRouteTemplateCommand(
            templateId: "template-a",
            operationId: "create-a",
            name: decomposedName,
            createdAt: createdAt,
            sourceTripId: source.id,
            expectedSourceSegmentRevision: revisionOne.revision
        )

        let created = try await store.createTripRouteTemplate(command)
        XCTAssertEqual(created.name, "Café 출근")
        XCTAssertEqual(created.sourceDuration, 1_800)
        XCTAssertEqual(created.sourceSegmentRevision, 1)
        XCTAssertEqual(created.segments.count, 2)
        XCTAssertEqual(created.segments.map(\.ordinal), [0, 1])
        XCTAssertEqual(created.segments.map(\.startOffset), [300.25, 600.5])
        XCTAssertEqual(created.segments.map(\.endOffset), [600.5, 900.75])
        XCTAssertEqual(created.segments[0].lineLabel, "합성 노선")
        XCTAssertEqual(created.createdAt, Date(timeIntervalSince1970: createdAt.timeIntervalSince1970))

        _ = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: source.id,
                operationId: "source-revision-two",
                expectedSegmentRevision: 1,
                editedAt: createdAt.addingTimeInterval(1),
                segments: []
            )
        )
        let reopened = try SQLiteTripStore(databaseURL: database.url)
        let replayed = try await reopened.createTripRouteTemplate(command)
        XCTAssertEqual(
            replayed,
            created,
            "An exact create retry resolves before checking the now-stale source revision"
        )

        await assertRouteError(
            reopened,
            operation: {
                _ = try await reopened.createTripRouteTemplate(
                    CreateTripRouteTemplateCommand(
                        templateId: "template-stale",
                        operationId: "create-stale",
                        name: "다른 이름",
                        createdAt: createdAt,
                        sourceTripId: source.id,
                        expectedSourceSegmentRevision: 1
                    )
                )
            },
            expected: .staleSourceSegmentRevision(expected: 1, actual: 2)
        )

        let loadedDeleteContext = try await reopened.fetchTripCalculationHistory(tripId: source.id)
        let deleteContext = try XCTUnwrap(loadedDeleteContext).context
        try await reopened.deleteTrip(
            DeleteTripCommand(tripId: source.id, expectedGeneration: deleteContext.generation)
        )
        let independentTemplate = try await reopened.fetchTripRouteTemplate(id: created.id)
        XCTAssertEqual(independentTemplate, created)
        XCTAssertEqual(
            try scalarInt(
                database.url,
                "SELECT COUNT(*) FROM pragma_foreign_key_list('trip_route_templates')"
            ),
            0
        )
        let receiptDigest = try scalarText(
            database.url,
            "SELECT payload_digest FROM trip_route_template_operations WHERE operation_id='create-a'"
        )
        XCTAssertEqual(receiptDigest.count, 64)
        XCTAssertFalse(receiptDigest.contains(source.id))
        XCTAssertFalse(receiptDigest.contains(created.name))

        await assertRouteError(
            reopened,
            operation: {
                _ = try await reopened.createTripRouteTemplate(
                    CreateTripRouteTemplateCommand(
                        templateId: command.templateId,
                        operationId: command.operationId,
                        name: "충돌 이름",
                        createdAt: command.createdAt,
                        sourceTripId: command.sourceTripId,
                        expectedSourceSegmentRevision: command.expectedSourceSegmentRevision
                    )
                )
            },
            expected: .conflictingRouteTemplateOperation(command.operationId)
        )
    }

    func testNameValidationDuplicateAndActiveLimitAreEnforced() async throws {
        let database = try RouteTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let source = try await completedTrip(
            store: store,
            id: "source",
            startedAt: Date(timeIntervalSince1970: 1_800_010_000),
            duration: 60
        )
        _ = try await saveSingleFullSegment(store: store, trip: source)
        let createdAt = try XCTUnwrap(source.endedAt)

        for (index, invalidName) in ["   ", "bad\nname", String(repeating: "가", count: 61)].enumerated() {
            await assertRouteError(
                store,
                operation: {
                    _ = try await store.createTripRouteTemplate(
                        self.createCommand(
                            index: "invalid-\(index)",
                            name: invalidName,
                            source: source,
                            createdAt: createdAt
                        )
                    )
                },
                expected: .invalidRouteTemplateName
            )
        }

        _ = try await store.createTripRouteTemplate(
            createCommand(index: "nfc-a", name: "Cafe\u{301}", source: source, createdAt: createdAt)
        )
        await assertRouteError(
            store,
            operation: {
                _ = try await store.createTripRouteTemplate(
                    self.createCommand(
                        index: "nfc-b",
                        name: "Café",
                        source: source,
                        createdAt: createdAt
                    )
                )
            },
            expected: .duplicateRouteTemplateName("Café")
        )

        for index in 1..<SQLiteTripStore.maximumRouteTemplateCount {
            _ = try await store.createTripRouteTemplate(
                createCommand(
                    index: "limit-\(index)",
                    name: "합성 경로 \(index)",
                    source: source,
                    createdAt: createdAt.addingTimeInterval(TimeInterval(index))
                )
            )
        }
        let fullList = try await store.fetchTripRouteTemplates()
        XCTAssertEqual(fullList.count, 100)
        await assertRouteError(
            store,
            operation: {
                _ = try await store.createTripRouteTemplate(
                    self.createCommand(
                        index: "overflow",
                        name: "한도 초과",
                        source: source,
                        createdAt: createdAt.addingTimeInterval(101)
                    )
                )
            },
            expected: .tooManyRouteTemplates(maximum: 100)
        )
    }

    func testDeleteReplayTombstoneRollbackAndDeleteAllOwnership() async throws {
        let database = try RouteTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let source = try await completedTrip(
            store: store,
            id: "source",
            startedAt: Date(timeIntervalSince1970: 1_800_020_000),
            duration: 60
        )
        _ = try await saveSingleFullSegment(store: store, trip: source)
        let createdAt = try XCTUnwrap(source.endedAt)
        let create = createCommand(
            index: "delete",
            name: "삭제할 경로",
            source: source,
            createdAt: createdAt
        )
        _ = try await store.createTripRouteTemplate(create)
        let deletion = DeleteTripRouteTemplateCommand(
            templateId: create.templateId,
            operationId: "delete-operation",
            deletedAt: createdAt.addingTimeInterval(1)
        )

        try executeSQL(
            database.url,
            """
            CREATE TRIGGER fail_template_delete BEFORE DELETE ON trip_route_templates
            BEGIN SELECT RAISE(ABORT, 'synthetic delete failure'); END
            """
        )
        await assertRouteError(
            store,
            operation: { try await store.deleteTripRouteTemplate(deletion) },
            matching: { if case .databaseFailure = $0 { true } else { false } }
        )
        let templateAfterRollback = try await store.fetchTripRouteTemplate(id: create.templateId)
        XCTAssertNotNil(templateAfterRollback)
        XCTAssertEqual(try scalarInt(database.url, "SELECT COUNT(*) FROM trip_route_template_tombstones"), 0)
        XCTAssertEqual(
            try scalarInt(
                database.url,
                "SELECT COUNT(*) FROM trip_route_template_operations WHERE operation_kind='delete'"
            ),
            0
        )
        try executeSQL(database.url, "DROP TRIGGER fail_template_delete")

        try await store.deleteTripRouteTemplate(deletion)
        try await store.deleteTripRouteTemplate(deletion)
        let deletedTemplate = try await store.fetchTripRouteTemplate(id: create.templateId)
        XCTAssertNil(deletedTemplate)
        await assertRouteError(
            store,
            operation: {
                try await store.deleteTripRouteTemplate(
                    DeleteTripRouteTemplateCommand(
                        templateId: create.templateId,
                        operationId: deletion.operationId,
                        deletedAt: deletion.deletedAt.addingTimeInterval(1)
                    )
                )
            },
            expected: .conflictingRouteTemplateOperation(deletion.operationId)
        )
        await assertRouteError(
            store,
            operation: { _ = try await store.createTripRouteTemplate(create) },
            expected: .routeTemplateDeleted(create.templateId)
        )
        await assertRouteError(
            store,
            operation: {
                _ = try await store.createTripRouteTemplate(
                    self.createCommand(
                        index: "delete",
                        operationId: "new-create-after-delete",
                        name: "삭제할 경로",
                        source: source,
                        createdAt: createdAt
                    )
                )
            },
            expected: .routeTemplateDeleted(create.templateId)
        )

        let beforeAll = try await store.storageCounts()
        XCTAssertEqual(beforeAll.trips, 1)
        XCTAssertEqual(beforeAll.routeTemplateOperations, 2)
        XCTAssertEqual(beforeAll.routeTemplateTombstones, 1)
        try await store.deleteAll()
        let afterAll = try await store.storageCounts()
        XCTAssertEqual(afterAll.trips, 0)
        XCTAssertEqual(afterAll.routeTemplates, 0)
        XCTAssertEqual(afterAll.routeTemplateSegments, 0)
        XCTAssertEqual(afterAll.routeTemplateOperations, 0)
        XCTAssertEqual(afterAll.routeTemplateTombstones, 0)
    }

    func testCreateFailureRollsBackTemplateRowsAndReceipt() async throws {
        let database = try RouteTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let source = try await completedTrip(
            store: store,
            id: "source",
            startedAt: Date(timeIntervalSince1970: 1_800_025_000),
            duration: 60
        )
        _ = try await saveSingleFullSegment(store: store, trip: source)
        try executeSQL(
            database.url,
            """
            CREATE TRIGGER fail_template_segment_insert
            BEFORE INSERT ON trip_route_template_segments
            BEGIN SELECT RAISE(ABORT, 'synthetic create failure'); END
            """
        )

        await assertRouteError(
            store,
            operation: {
                _ = try await store.createTripRouteTemplate(
                    self.createCommand(
                        index: "rollback",
                        name: "롤백 경로",
                        source: source,
                        createdAt: try XCTUnwrap(source.endedAt)
                    )
                )
            },
            matching: { if case .databaseFailure = $0 { true } else { false } }
        )
        let counts = try await store.storageCounts()
        XCTAssertEqual(counts.routeTemplates, 0)
        XCTAssertEqual(counts.routeTemplateSegments, 0)
        XCTAssertEqual(counts.routeTemplateOperations, 0)
        XCTAssertEqual(counts.routeTemplateTombstones, 0)
    }

    func testMaterializeUsesFixedOffsetsAllowsShorterBaselineAndPreservesStorage() async throws {
        let database = try RouteTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let source = try await completedTrip(
            store: store,
            id: "source",
            startedAt: seoulDate(year: 2026, month: 9, day: 14, hour: 23, minute: 50),
            duration: 1_800
        )
        let sourceSnapshot = try await saveSourceSegments(store: store, trip: source)
        let template = try await store.createTripRouteTemplate(
            createCommand(
                index: "apply",
                name: "자정 합성 경로",
                source: source,
                createdAt: try XCTUnwrap(source.endedAt),
                expectedRevision: sourceSnapshot.revision
            )
        )
        let target = try await completedTrip(
            store: store,
            id: "target",
            startedAt: seoulDate(year: 2026, month: 9, day: 16, hour: 7, minute: 0),
            duration: 1_000
        )
        let countsBefore = try await store.storageCounts()
        let materialized = try await store.materializeTripRouteTemplate(
            MaterializeTripRouteTemplateCommand(
                templateId: template.id,
                targetTripId: target.id,
                expectedTargetSegmentRevision: 0,
                segmentIds: ["new-a", "new-b"]
            )
        )

        XCTAssertEqual(materialized.templateName, template.name)
        XCTAssertEqual(materialized.targetSegmentRevision, 0)
        XCTAssertEqual(materialized.segments.map(\.id), ["new-a", "new-b"])
        XCTAssertEqual(
            materialized.segments[0].startedAt,
            Date(timeIntervalSince1970: target.startedAt.timeIntervalSince1970 + 300.25)
        )
        XCTAssertEqual(
            materialized.segments[1].endedAt,
            Date(timeIntervalSince1970: target.startedAt.timeIntervalSince1970 + 900.75)
        )
        XCTAssertEqual(materialized.segments[0].lineLabel, "합성 노선")
        let countsAfterMaterialize = try await store.storageCounts()
        let targetAfterMaterialize = try await store.fetchTripSegmentSnapshot(tripId: target.id)
        XCTAssertEqual(countsAfterMaterialize, countsBefore, "Materialization is read-only")
        XCTAssertEqual(targetAfterMaterialize?.revision, 0)

        let saved = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: target.id,
                operationId: "save-materialized",
                expectedSegmentRevision: materialized.targetSegmentRevision,
                editedAt: try XCTUnwrap(target.endedAt).addingTimeInterval(1),
                segments: materialized.segments
            )
        )
        XCTAssertEqual(saved.timeline.map(\.source), [
            .unknownComplement, .userConfirmed, .userConfirmed, .unknownComplement,
        ])
        XCTAssertEqual(saved.unassignedDuration, 399.5)
        let templateAfterTargetSave = try await store.fetchTripRouteTemplate(id: template.id)
        XCTAssertEqual(templateAfterTargetSave, template)

        await assertRouteError(
            store,
            operation: {
                _ = try await store.materializeTripRouteTemplate(
                    MaterializeTripRouteTemplateCommand(
                        templateId: template.id,
                        targetTripId: target.id,
                        expectedTargetSegmentRevision: 0,
                        segmentIds: ["stale-a", "stale-b"]
                    )
                )
            },
            expected: .staleTargetSegmentRevision(expected: 0, actual: 1)
        )
    }

    func testMaterializeRejectsWholeRequestForOverflowIdentifierMismatchAndPrecisionCollapse() async throws {
        let database = try RouteTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let source = try await completedTrip(
            store: store,
            id: "source",
            startedAt: Date(timeIntervalSince1970: 0),
            duration: 1_800
        )
        let sourceSnapshot = try await saveSourceSegments(store: store, trip: source)
        let template = try await store.createTripRouteTemplate(
            createCommand(
                index: "reject",
                name: "거부 합성 경로",
                source: source,
                createdAt: try XCTUnwrap(source.endedAt),
                expectedRevision: sourceSnapshot.revision
            )
        )
        let shortTarget = try await completedTrip(
            store: store,
            id: "short-target",
            startedAt: Date(timeIntervalSince1970: 1_000_000),
            duration: 900.5
        )
        await assertRouteError(
            store,
            operation: {
                _ = try await store.materializeTripRouteTemplate(
                    MaterializeTripRouteTemplateCommand(
                        templateId: template.id,
                        targetTripId: shortTarget.id,
                        expectedTargetSegmentRevision: 0,
                        segmentIds: ["short-a", "short-b"]
                    )
                )
            },
            expected: .routeTemplateDoesNotFit(template.id)
        )
        await assertRouteError(
            store,
            operation: {
                _ = try await store.materializeTripRouteTemplate(
                    MaterializeTripRouteTemplateCommand(
                        templateId: template.id,
                        targetTripId: shortTarget.id,
                        expectedTargetSegmentRevision: 0,
                        segmentIds: ["only-one"]
                    )
                )
            },
            expected: .invalidRouteTemplateSegmentIdentifiers
        )
        let shortTargetAfterFailures = try await store.fetchTripSegmentSnapshot(tripId: shortTarget.id)
        XCTAssertEqual(shortTargetAfterFailures?.revision, 0)

        let tinySource = try await completedTrip(
            store: store,
            id: "tiny-source",
            startedAt: Date(timeIntervalSince1970: 0),
            duration: 1
        )
        let tinyEnd = tinySource.startedAt.addingTimeInterval(0.000_001)
        let tinySnapshot = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: tinySource.id,
                operationId: "tiny-segment",
                expectedSegmentRevision: 0,
                editedAt: try XCTUnwrap(tinySource.endedAt),
                segments: [
                    TripSegmentInput(
                        id: "tiny",
                        startedAt: tinySource.startedAt,
                        endedAt: tinyEnd,
                        environment: .unknown,
                        activity: .unknown
                    ),
                ]
            )
        )
        let tinyTemplate = try await store.createTripRouteTemplate(
            createCommand(
                index: "tiny",
                name: "소수초 합성 경로",
                source: tinySource,
                createdAt: try XCTUnwrap(tinySource.endedAt),
                expectedRevision: tinySnapshot.revision
            )
        )
        let largeEpochTarget = try await completedTrip(
            store: store,
            id: "large-epoch-target",
            startedAt: Date(timeIntervalSince1970: 1_000_000_000_000),
            duration: 10
        )
        await assertRouteError(
            store,
            operation: {
                _ = try await store.materializeTripRouteTemplate(
                    MaterializeTripRouteTemplateCommand(
                        templateId: tinyTemplate.id,
                        targetTripId: largeEpochTarget.id,
                        expectedTargetSegmentRevision: 0,
                        segmentIds: ["collapsed"]
                    )
                )
            },
            expected: .routeTemplateDoesNotFit(tinyTemplate.id)
        )
    }
}

private extension TripRouteTemplateStoreTests {
    func completedTrip(
        store: SQLiteTripStore,
        id: String,
        startedAt: Date,
        duration: TimeInterval
    ) async throws -> TripRecord {
        let started = try await store.startTrip(
            StartTripCommand(
                id: id,
                startedAt: startedAt,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "start-\(id)"
            )
        )
        return try await store.completeTrip(
            tripId: id,
            at: started.startedAt.addingTimeInterval(duration),
            eventId: "complete-\(id)"
        )
    }

    func saveSourceSegments(
        store: SQLiteTripStore,
        trip: TripRecord
    ) async throws -> TripSegmentSnapshot {
        let endedAt = try XCTUnwrap(trip.endedAt)
        return try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: "segments-\(trip.id)",
                expectedSegmentRevision: 0,
                editedAt: endedAt,
                segments: [
                    TripSegmentInput(
                        id: "source-a",
                        startedAt: trip.startedAt.addingTimeInterval(300.25),
                        endedAt: trip.startedAt.addingTimeInterval(600.5),
                        environment: .subwayPlatform,
                        activity: .walking,
                        lineLabel: "합성 노선",
                        originStationLabel: "합성 출발"
                    ),
                    TripSegmentInput(
                        id: "source-b",
                        startedAt: trip.startedAt.addingTimeInterval(600.5),
                        endedAt: trip.startedAt.addingTimeInterval(900.75),
                        environment: .subwayCar,
                        activity: .riding,
                        destinationStationLabel: "합성 도착",
                        isTransfer: true
                    ),
                ]
            )
        )
    }

    func saveSingleFullSegment(
        store: SQLiteTripStore,
        trip: TripRecord
    ) async throws -> TripSegmentSnapshot {
        try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: "segments-\(trip.id)",
                expectedSegmentRevision: 0,
                editedAt: try XCTUnwrap(trip.endedAt),
                segments: [
                    TripSegmentInput(
                        id: "source-full",
                        startedAt: trip.startedAt,
                        endedAt: try XCTUnwrap(trip.endedAt),
                        environment: .outdoor,
                        activity: .walking
                    ),
                ]
            )
        )
    }

    func createCommand(
        index: String,
        operationId: String? = nil,
        name: String,
        source: TripRecord,
        createdAt: Date,
        expectedRevision: Int = 1
    ) -> CreateTripRouteTemplateCommand {
        CreateTripRouteTemplateCommand(
            templateId: "template-\(index)",
            operationId: operationId ?? "create-\(index)",
            name: name,
            createdAt: createdAt,
            sourceTripId: source.id,
            expectedSourceSegmentRevision: expectedRevision
        )
    }

    func seoulDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: SQLiteTripStore.supportedTimeZone)!
        return calendar.date(
            from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        )!
    }

    func assertRouteError(
        _ store: SQLiteTripStore,
        operation: () async throws -> Void,
        expected: TripStoreError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        await assertRouteError(
            store,
            operation: operation,
            matching: { $0 == expected },
            file: file,
            line: line
        )
    }

    func assertRouteError(
        _ store: SQLiteTripStore,
        operation: () async throws -> Void,
        matching: (TripStoreError) -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await operation()
            XCTFail("Expected route template operation to fail", file: file, line: line)
        } catch let error as TripStoreError {
            XCTAssertTrue(matching(error), "Unexpected error: \(error)", file: file, line: line)
        } catch {
            XCTFail("Unexpected error: \(error)", file: file, line: line)
        }
    }

    func createVersionTwoDatabase(at url: URL) throws {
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
            CREATE TABLE trip_segment_revisions (
              trip_id TEXT NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
              segment_revision INTEGER NOT NULL, operation_id TEXT NOT NULL UNIQUE,
              edited_at REAL NOT NULL, payload_digest TEXT NOT NULL,
              trip_revision INTEGER NOT NULL, PRIMARY KEY (trip_id, segment_revision)
            );
            CREATE TABLE trip_segment_annotations (
              trip_id TEXT NOT NULL, segment_revision INTEGER NOT NULL,
              id TEXT NOT NULL, ordinal INTEGER NOT NULL, started_at REAL NOT NULL,
              ended_at REAL NOT NULL, environment TEXT NOT NULL, activity TEXT NOT NULL,
              line_label TEXT, origin_station_label TEXT, destination_station_label TEXT,
              is_transfer INTEGER NOT NULL,
              PRIMARY KEY (trip_id, segment_revision, id),
              UNIQUE (trip_id, segment_revision, ordinal),
              FOREIGN KEY (trip_id, segment_revision)
                REFERENCES trip_segment_revisions(trip_id, segment_revision) ON DELETE CASCADE
            );
            CREATE INDEX trip_segment_annotations_timeline
              ON trip_segment_annotations (trip_id, segment_revision, started_at, ended_at, id);
            INSERT INTO trips VALUES
              ('legacy-trip', 1800000000, 1800001800, 'completed', 'Asia/Seoul', 3,
               'gps', 'gps', 1800001800, 'ui_test');
            INSERT INTO location_samples VALUES
              ('legacy-sample', 'legacy-trip', 1800000001, 1800000002, 37.5, 127, 5, 'ui_test');
            INSERT INTO session_events VALUES
              ('legacy-start', 'legacy-trip', 1800000000, 'started', 'user_started', NULL, NULL, NULL, NULL),
              ('legacy-complete', 'legacy-trip', 1800001800, 'completed', 'user_completed', NULL, NULL, NULL, NULL);
            INSERT INTO trip_segment_revisions VALUES
              ('legacy-trip', 1, 'legacy-edit', 1800001801, 'digest', 3);
            INSERT INTO trip_segment_annotations VALUES
              ('legacy-trip', 1, 'legacy-segment', 0, 1800000300, 1800000900,
               'subway_car', 'riding', '합성 노선', '합성 출발', '합성 도착', 1);
            PRAGMA user_version = 2;
            """
        )
    }

    func executeSQL(_ url: URL, _ sql: String) throws {
        var connection: OpaquePointer?
        guard sqlite3_open(url.path, &connection) == SQLITE_OK, let connection else {
            throw NSError(domain: "TripRouteTemplateStoreTests", code: 1)
        }
        defer { sqlite3_close(connection) }
        var message: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(connection, sql, nil, nil, &message)
        guard result == SQLITE_OK else {
            let text = message.map { String(cString: $0) }
                ?? String(cString: sqlite3_errmsg(connection))
            sqlite3_free(message)
            throw NSError(
                domain: "TripRouteTemplateStoreTests",
                code: Int(result),
                userInfo: [NSLocalizedDescriptionKey: text]
            )
        }
    }

    func scalarInt(_ url: URL, _ sql: String) throws -> Int {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let connection else { throw NSError(domain: "TripRouteTemplateStoreTests", code: 2) }
        defer { sqlite3_close(connection) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw NSError(domain: "TripRouteTemplateStoreTests", code: 3) }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw NSError(domain: "TripRouteTemplateStoreTests", code: 4)
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    func scalarText(_ url: URL, _ sql: String) throws -> String {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let connection else { throw NSError(domain: "TripRouteTemplateStoreTests", code: 5) }
        defer { sqlite3_close(connection) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw NSError(domain: "TripRouteTemplateStoreTests", code: 6) }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let value = sqlite3_column_text(statement, 0) else {
            throw NSError(domain: "TripRouteTemplateStoreTests", code: 7)
        }
        return String(cString: value)
    }
}

private final class RouteTemporaryDatabase {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TripRouteTemplateStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("trips.sqlite")
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

private func openRouteStore(at url: URL) async throws -> SQLiteTripStore {
    try SQLiteTripStore(databaseURL: url)
}
