import XCTest
import TripCore
@testable import Deulsum

@MainActor
final class TripSegmentEditorCoordinatorTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_799_596_200)

    func testDraftCancelValidationAndSuccessfulSavePreserveWholeTimeline() async throws {
        let database = try EditorTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store)
        let seeded = try await seedMiddleSegment(store: store, trip: trip)
        let coordinator = makeCoordinator(now: try XCTUnwrap(trip.endedAt).addingTimeInterval(100))

        await coordinator.open(tripId: trip.id, store: store)
        XCTAssertEqual(coordinator.viewState.confirmedDurationText, "10분 0초")
        XCTAssertEqual(coordinator.viewState.knownEnvironmentDurationText, "10분 0초")
        XCTAssertEqual(coordinator.viewState.knownActivityDurationText, "10분 0초")
        XCTAssertEqual(coordinator.viewState.unknownDurationText, "20분 0초")

        coordinator.actions.beginAdd()
        XCTAssertEqual(coordinator.viewState.draft?.startedAt, trip.startedAt)
        XCTAssertEqual(
            coordinator.viewState.draft?.endedAt,
            trip.startedAt.addingTimeInterval(5 * 60)
        )
        coordinator.actions.cancelSegmentDraft()
        XCTAssertNil(coordinator.viewState.draft)
        XCTAssertFalse(coordinator.viewState.hasUnsavedChanges)

        coordinator.actions.beginAdd()
        coordinator.actions.setDraftEndedAt(trip.startedAt.addingTimeInterval(10 * 60))
        coordinator.actions.applySegmentDraft()
        XCTAssertNotNil(coordinator.viewState.draft)
        XCTAssertTrue(coordinator.viewState.validationMessage?.contains("겹치는") == true)
        let unchanged = try await store.fetchTripSegmentSnapshot(tripId: trip.id)
        XCTAssertEqual(unchanged?.revision, seeded.revision)

        coordinator.actions.setDraftEndedAt(trip.startedAt.addingTimeInterval(5 * 60))
        coordinator.actions.setDraftEnvironment(.outdoor)
        coordinator.actions.setDraftActivity(.walking)
        coordinator.actions.applySegmentDraft()
        XCTAssertNil(coordinator.viewState.draft)
        XCTAssertTrue(coordinator.viewState.hasUnsavedChanges)
        coordinator.actions.saveSnapshot()
        await waitUntil { coordinator.viewState.revisionText == "저장한 수정 2회" }

        XCTAssertNil(coordinator.viewState.errorMessage)
        XCTAssertEqual(coordinator.viewState.unknownDurationText, "15분 0초")
        let loadedSaved = try await store.fetchTripSegmentSnapshot(tripId: trip.id)
        let saved = try XCTUnwrap(loadedSaved)
        XCTAssertEqual(saved.revision, 2)
        XCTAssertEqual(saved.segments.count, 2)
        XCTAssertEqual(saved.timeline.reduce(0) { partial, entry in
            partial + entry.endedAt.timeIntervalSince(entry.startedAt)
        }, 1_800)
    }

    func testEditingOnlyEnvironmentKeepsActivityRouteTransferAndStableID() async throws {
        let database = try EditorTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store)
        _ = try await seedMiddleSegment(store: store, trip: trip)
        let coordinator = makeCoordinator(now: try XCTUnwrap(trip.endedAt).addingTimeInterval(100))
        await coordinator.open(tripId: trip.id, store: store)

        coordinator.actions.beginEdit("seed-segment")
        coordinator.actions.setDraftEnvironment(.subwayPlatform)
        coordinator.actions.applySegmentDraft()
        coordinator.actions.saveSnapshot()
        await waitUntil { coordinator.viewState.revisionText == "저장한 수정 2회" }

        let loaded = try await store.fetchTripSegmentSnapshot(tripId: trip.id)
        let segment = try XCTUnwrap(loaded?.segments.first)
        XCTAssertEqual(segment.id, "seed-segment")
        XCTAssertEqual(segment.environment, .subwayPlatform)
        XCTAssertEqual(segment.activity, .riding)
        XCTAssertEqual(segment.lineLabel, "합성 노선")
        XCTAssertEqual(segment.originStationLabel, "합성 출발")
        XCTAssertEqual(segment.destinationStationLabel, "합성 도착")
        XCTAssertTrue(segment.isTransfer)
    }

    func testProtectionFailureKeepsExactDraftUntilReplayConfirmsCommit() async throws {
        let database = try EditorTemporaryDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: base)
        let protector = EditorFailOnceProtector(failingCall: 2)
        let protected = try ProtectedTripStore(store: base, protector: protector)
        let coordinator = makeCoordinator(now: try XCTUnwrap(trip.endedAt).addingTimeInterval(100))
        await coordinator.open(tripId: trip.id, store: protected)

        coordinator.actions.beginAdd()
        coordinator.actions.setDraftEnvironment(.outdoor)
        coordinator.actions.setDraftActivity(.walking)
        coordinator.actions.applySegmentDraft()
        coordinator.actions.saveSnapshot()
        await waitUntil { coordinator.viewState.errorMessage != nil }

        XCTAssertTrue(coordinator.viewState.hasUnsavedChanges)
        XCTAssertTrue(coordinator.viewState.isAwaitingSaveConfirmation)
        let committedWhileProtectionFailed = try await base.fetchTripSegmentSnapshot(tripId: trip.id)
        XCTAssertEqual(committedWhileProtectionFailed?.revision, 1)
        let lockedState = coordinator.viewState
        let lockedSegmentIDs = lockedState.confirmedSegments.map(\.id)
        let lockedSegmentID = try XCTUnwrap(lockedSegmentIDs.first)

        coordinator.actions.beginAdd()
        coordinator.actions.beginEdit(lockedSegmentID)
        coordinator.actions.deleteDraftSegment(lockedSegmentID)
        coordinator.actions.cancelSegmentDraft()
        coordinator.actions.setDraftEnvironment(.subwayCar)
        coordinator.actions.applySegmentDraft()
        coordinator.actions.discardChanges()
        coordinator.actions.saveSnapshot()
        coordinator.actions.dismissError()
        coordinator.actions.close()
        XCTAssertEqual(
            coordinator.viewState,
            lockedState,
            "An uncertain exact payload stays immutable until its result is explicitly confirmed"
        )
        XCTAssertTrue(coordinator.isPresented)

        coordinator.actions.retryPendingSave()
        await waitUntil {
            coordinator.viewState.revisionText == "저장한 수정 1회"
                && coordinator.viewState.errorMessage == nil
                && !coordinator.viewState.hasUnsavedChanges
        }
        XCTAssertFalse(coordinator.viewState.isAwaitingSaveConfirmation)
        XCTAssertEqual(coordinator.viewState.confirmedSegments.map(\.id), lockedSegmentIDs)
        let history = try await base.fetchTripSegmentHistory(tripId: trip.id)
        XCTAssertEqual(history.map(\.revision), [0, 1])
        XCTAssertGreaterThanOrEqual(protector.protectionCallCount, 4)
    }

    func testStaleRevisionReloadsLatestWithoutDroppingLocalDraft() async throws {
        let database = try EditorTemporaryDatabase()
        let appStore = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: appStore)
        let coordinator = makeCoordinator(now: try XCTUnwrap(trip.endedAt).addingTimeInterval(100))
        await coordinator.open(tripId: trip.id, store: appStore)
        coordinator.actions.beginAdd()
        coordinator.actions.setDraftEnvironment(.outdoor)
        coordinator.actions.applySegmentDraft()

        let concurrentStore = try SQLiteTripStore(databaseURL: database.url)
        _ = try await concurrentStore.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: "concurrent",
                expectedSegmentRevision: 0,
                editedAt: try XCTUnwrap(trip.endedAt).addingTimeInterval(10),
                segments: [
                    TripSegmentInput(
                        id: "concurrent-segment",
                        startedAt: trip.startedAt,
                        endedAt: trip.startedAt.addingTimeInterval(60),
                        environment: .outdoor,
                        activity: .running
                    )
                ]
            )
        )

        coordinator.actions.saveSnapshot()
        await waitUntil { coordinator.viewState.errorMessage?.contains("다른 곳에서 변경") == true }
        XCTAssertEqual(coordinator.viewState.revisionText, "저장한 수정 1회")
        XCTAssertTrue(coordinator.viewState.hasUnsavedChanges)
        XCTAssertFalse(coordinator.viewState.confirmedSegments.contains { $0.id == "concurrent-segment" })

        coordinator.actions.discardChanges()
        XCTAssertEqual(coordinator.viewState.confirmedSegments.map(\.id), ["concurrent-segment"])
        XCTAssertFalse(coordinator.viewState.hasUnsavedChanges)
    }

    func testDeletedTripRejectsLateSaveWithoutRecreatingIt() async throws {
        let database = try EditorTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let trip = try await completedTrip(store: store)
        let coordinator = makeCoordinator(now: try XCTUnwrap(trip.endedAt).addingTimeInterval(100))
        await coordinator.open(tripId: trip.id, store: store)
        coordinator.actions.beginAdd()
        coordinator.actions.applySegmentDraft()
        let loadedDeleteHistory = try await store.fetchTripCalculationHistory(tripId: trip.id)
        let deleteContext = try XCTUnwrap(loadedDeleteHistory).context
        try await store.deleteTrip(
            DeleteTripCommand(tripId: trip.id, expectedGeneration: deleteContext.generation)
        )

        coordinator.actions.saveSnapshot()
        await waitUntil { coordinator.viewState.errorMessage?.contains("찾을 수 없습니다") == true }
        let deletedDetails = try await store.fetchTripDetails(id: trip.id)
        XCTAssertNil(deletedDetails)
        coordinator.actions.dismissError()
        coordinator.actions.discardChanges()
        coordinator.actions.close()
        XCTAssertFalse(coordinator.isPresented)
    }

    func testLateOpenSuccessAndFailureCannotReplaceAReopenedEditorsState() async throws {
        let firstStart = Date(timeIntervalSince1970: 1_800_000_000)
        let secondStart = firstStart.addingTimeInterval(3_600)
        let firstSnapshot = segmentSnapshot(tripId: "trip-a", startedAt: firstStart)
        let secondSnapshot = segmentSnapshot(tripId: "trip-b", startedAt: secondStart)

        for delayedResult in [
            Result<TripSegmentSnapshot?, TripStoreError>.success(firstSnapshot),
            .failure(.databaseFailure("synthetic delayed failure")),
        ] {
            let store = DelayedSegmentSnapshotStore(
                delayedTripId: firstSnapshot.tripId,
                delayedResult: delayedResult,
                immediateSnapshots: [secondSnapshot.tripId: secondSnapshot]
            )
            let coordinator = makeCoordinator(now: secondSnapshot.tripEndedAt.addingTimeInterval(10))

            let firstOpen = Task {
                await coordinator.open(tripId: firstSnapshot.tripId, store: store)
            }
            await store.waitUntilDelayedFetchIsBlocked()
            coordinator.actions.close()
            XCTAssertFalse(coordinator.isPresented)

            await coordinator.open(tripId: secondSnapshot.tripId, store: store)
            XCTAssertTrue(coordinator.isPresented)
            XCTAssertEqual(coordinator.viewState.tripId, secondSnapshot.tripId)
            XCTAssertNil(coordinator.viewState.errorMessage)

            await store.releaseDelayedFetch()
            await firstOpen.value
            XCTAssertTrue(coordinator.isPresented)
            XCTAssertEqual(coordinator.viewState.tripId, secondSnapshot.tripId)
            XCTAssertEqual(coordinator.viewState.totalDurationText, "30분 0초")
            XCTAssertNil(coordinator.viewState.errorMessage)
        }
    }
}

private extension TripSegmentEditorCoordinatorTests {
    func makeCoordinator(now: Date) -> TripSegmentEditorCoordinator {
        var counter = 0
        return TripSegmentEditorCoordinator(
            now: { now },
            makeUUID: {
                counter += 1
                return UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", counter))!
            }
        )
    }

    func segmentSnapshot(tripId: String, startedAt: Date) -> TripSegmentSnapshot {
        TripSegmentSnapshot(
            tripId: tripId,
            revision: 0,
            tripRevision: 2,
            tripStartedAt: startedAt,
            tripEndedAt: startedAt.addingTimeInterval(1_800),
            editedAt: nil,
            segments: [],
            timeline: []
        )
    }

    func completedTrip(store: SQLiteTripStore) async throws -> TripRecord {
        _ = try await store.startTrip(
            StartTripCommand(
                id: "editor-trip",
                startedAt: start,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "editor-start"
            )
        )
        return try await store.completeTrip(
            tripId: "editor-trip",
            at: start.addingTimeInterval(1_800),
            eventId: "editor-complete"
        )
    }

    func seedMiddleSegment(
        store: SQLiteTripStore,
        trip: TripRecord
    ) async throws -> TripSegmentSnapshot {
        try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: "seed",
                expectedSegmentRevision: 0,
                editedAt: try XCTUnwrap(trip.endedAt),
                segments: [
                    TripSegmentInput(
                        id: "seed-segment",
                        startedAt: trip.startedAt.addingTimeInterval(5 * 60),
                        endedAt: trip.startedAt.addingTimeInterval(15 * 60),
                        environment: .subwayCar,
                        activity: .riding,
                        lineLabel: "합성 노선",
                        originStationLabel: "합성 출발",
                        destinationStationLabel: "합성 도착",
                        isTransfer: true
                    )
                ]
            )
        )
    }

    func waitUntil(
        attempts: Int = 200,
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        for _ in 0..<attempts {
            if condition() { return }
            await Task.yield()
        }
    }

}

private actor DelayedSegmentSnapshotStore: TripStore {
    private let delayedTripId: String
    private let delayedResult: Result<TripSegmentSnapshot?, TripStoreError>
    private let immediateSnapshots: [String: TripSegmentSnapshot]
    private var shouldDelay = true
    private var isBlocked = false
    private var blockedWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    init(
        delayedTripId: String,
        delayedResult: Result<TripSegmentSnapshot?, TripStoreError>,
        immediateSnapshots: [String: TripSegmentSnapshot]
    ) {
        self.delayedTripId = delayedTripId
        self.delayedResult = delayedResult
        self.immediateSnapshots = immediateSnapshots
    }

    func waitUntilDelayedFetchIsBlocked() async {
        if isBlocked { return }
        await withCheckedContinuation { blockedWaiters.append($0) }
    }

    func releaseDelayedFetch() {
        shouldDelay = false
        releaseContinuation?.resume()
        releaseContinuation = nil
    }

    func fetchTripSegmentSnapshot(tripId: String) async throws -> TripSegmentSnapshot? {
        if tripId == delayedTripId, shouldDelay {
            isBlocked = true
            let waiters = blockedWaiters
            blockedWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
            await withCheckedContinuation { releaseContinuation = $0 }
            return try delayedResult.get()
        }
        return immediateSnapshots[tripId]
    }

    func startTrip(_ command: StartTripCommand) async throws -> TripRecord { try unused() }
    func appendLocationSamples(
        tripId: String,
        samples: [LocationSampleInput],
        committedAt: Date,
        operationId: String
    ) async throws -> LocationAppendResult { try unused() }
    func checkpoint(tripId: String, at: Date) async throws -> TripRecord { try unused() }
    func recordSessionEvent(
        tripId: String,
        event: SessionEventInput,
        committedAt: Date
    ) async throws { throw TripStoreError.databaseFailure("unused test method") }
    func changeRecordingMode(
        tripId: String,
        to mode: RecordingMode,
        at: Date,
        eventId: String,
        reason: SessionEventReason
    ) async throws -> TripRecord { try unused() }
    func recoverRecordingTrip(at: Date, eventId: String) async throws -> RecoveryResult? { try unused() }
    func interruptTrip(
        tripId: String,
        at: Date,
        eventId: String,
        reason: SessionEventReason
    ) async throws -> TripRecord { try unused() }
    func resumeInterruptedTrip(tripId: String, at: Date, eventId: String) async throws -> TripRecord {
        try unused()
    }
    func completeTrip(tripId: String, at: Date, eventId: String) async throws -> TripRecord {
        try unused()
    }
    func fetchActiveTrip() async throws -> TripRecord? { try unused() }
    func fetchTrips() async throws -> [TripRecord] { try unused() }
    func fetchTripDetails(id: String) async throws -> TripDetails? { try unused() }
    func replaceTripSegments(_ command: ReplaceTripSegmentsCommand) async throws -> TripSegmentSnapshot {
        try unused()
    }
    func fetchTripSegmentHistory(tripId: String) async throws -> [TripSegmentSnapshot] { try unused() }
    func createTripRouteTemplate(
        _ command: CreateTripRouteTemplateCommand
    ) async throws -> TripRouteTemplate { try unused() }
    func fetchTripRouteTemplates() async throws -> [TripRouteTemplateSummary] { try unused() }
    func fetchTripRouteTemplate(id: String) async throws -> TripRouteTemplate? { try unused() }
    func deleteTripRouteTemplate(_ command: DeleteTripRouteTemplateCommand) async throws {
        throw TripStoreError.databaseFailure("unused test method")
    }
    func materializeTripRouteTemplate(
        _ command: MaterializeTripRouteTemplateCommand
    ) async throws -> MaterializedTripRouteTemplate { try unused() }
    func saveTripCalculation(
        _ command: SaveTripCalculationCommand
    ) async throws -> TripCalculationHistoryRecord { try unused() }
    func fetchTripCalculationHistory(
        tripId: String
    ) async throws -> TripCalculationHistorySnapshot? { try unused() }
    func fetchTripCalculation(
        tripId: String,
        inputId: String
    ) async throws -> TripCalculationHistoryRecord? { try unused() }
    func fetchTripDeletionCommand(id: String) async throws -> DeleteTripCommand? { try unused() }
    func fetchDailyTripCalculationSnapshot(
        _ request: DailyTripCalculationSnapshotRequest
    ) async throws -> DailyTripCalculationSnapshot { try unused() }
    func deleteTripCalculation(
        _ command: DeleteTripCalculationCommand
    ) async throws -> DeleteTripCalculationResult { try unused() }
    func deleteTrip(_ command: DeleteTripCommand) async throws {
        throw TripStoreError.databaseFailure("unused test method")
    }
    func deleteAll() async throws { throw TripStoreError.databaseFailure("unused test method") }
    func storageCounts() async throws -> StoreCounts { try unused() }

    private func unused<T>() throws -> T {
        throw TripStoreError.databaseFailure("unused test method")
    }
}

private final class EditorTemporaryDatabase {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TripSegmentEditorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("trips.sqlite")
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class EditorFailOnceProtector: DatabaseArtifactProtecting, @unchecked Sendable {
    private let failingCall: Int
    private let lock = NSLock()
    private var callCount = 0

    init(failingCall: Int) {
        self.failingCall = failingCall
    }

    var protectionCallCount: Int {
        lock.withLock { callCount }
    }

    func prepareDirectory() throws {}

    func protectExistingArtifacts() throws {
        let shouldFail = lock.withLock {
            callCount += 1
            return callCount == failingCall
        }
        if shouldFail {
            throw TripStoreError.databaseFailure("synthetic protection verification failure")
        }
    }
}
