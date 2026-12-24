import Foundation
import XCTest
import TripCore
@testable import Deulsum

@MainActor
final class TripRouteTemplateCoordinatorTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_100_000)

    func testCreateApplyExplicitSaveAndDeleteKeepTargetSegments() async throws {
        let database = try RouteTemplateTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let source = try await seedSource(in: store)
        let target = try await completedTrip(
            in: store,
            id: "target",
            startedAt: start.addingTimeInterval(3_600),
            duration: 20 * 60
        )
        let coordinator = makeRouteCoordinator(now: start.addingTimeInterval(10_000))

        await coordinator.openForEditor(
            snapshot: source,
            canCreateFromStoredSegments: true,
            store: store,
            applyResult: { _ in false }
        )
        coordinator.actions.setTemplateName(
            "  평일 합성 경로  ".decomposedStringWithCanonicalMapping
        )
        coordinator.actions.create()
        await waitUntil { coordinator.viewState.templates.count == 1 }

        let item = try XCTUnwrap(coordinator.viewState.templates.first)
        XCTAssertEqual(item.name, "평일 합성 경로")
        coordinator.actions.close()
        XCTAssertFalse(coordinator.isPresented)

        let loadedTargetSnapshot = try await store.fetchTripSegmentSnapshot(tripId: target.id)
        let targetSnapshot = try XCTUnwrap(loadedTargetSnapshot)
        var imported: MaterializedTripRouteTemplate?
        await coordinator.openForEditor(
            snapshot: targetSnapshot,
            canCreateFromStoredSegments: true,
            store: store,
            applyResult: {
                imported = $0
                return true
            }
        )
        coordinator.actions.requestApply(item.id)
        XCTAssertEqual(coordinator.viewState.pendingApply?.id, item.id)
        coordinator.actions.cancelApply()
        XCTAssertNil(imported)
        coordinator.actions.requestApply(item.id)
        coordinator.actions.confirmApply()
        await waitUntil { !coordinator.isPresented }

        let materialized = try XCTUnwrap(imported)
        XCTAssertEqual(materialized.targetSegmentRevision, 0)
        XCTAssertEqual(materialized.segments.count, 1)
        XCTAssertEqual(
            materialized.segments[0].startedAt,
            target.startedAt.addingTimeInterval(5 * 60)
        )
        XCTAssertEqual(
            materialized.segments[0].endedAt,
            target.startedAt.addingTimeInterval(15 * 60)
        )
        XCTAssertEqual(materialized.segments[0].lineLabel, "합성 노선")
        XCTAssertEqual(materialized.segments[0].originStationLabel, "합성 출발")
        XCTAssertEqual(materialized.segments[0].destinationStationLabel, "합성 도착")
        XCTAssertTrue(materialized.segments[0].isTransfer)
        let unchangedTarget = try await store.fetchTripSegmentSnapshot(tripId: target.id)
        XCTAssertEqual(unchangedTarget?.revision, 0, "Materializing a template must stay read-only")

        _ = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: target.id,
                operationId: "save-imported",
                expectedSegmentRevision: materialized.targetSegmentRevision,
                editedAt: start.addingTimeInterval(10_001),
                segments: materialized.segments
            )
        )
        await coordinator.openManagement(store: store)
        coordinator.actions.requestDelete(item.id)
        let deleteConfirmationID = try XCTUnwrap(coordinator.viewState.pendingDeleteConfirmationID)
        coordinator.actions.confirmDelete(deleteConfirmationID, item.id)
        await waitUntil { coordinator.viewState.templates.isEmpty && coordinator.viewState.errorMessage == nil }
        let deletedTemplate = try await store.fetchTripRouteTemplate(id: item.id)
        XCTAssertNil(deletedTemplate)
        let savedTarget = try await store.fetchTripSegmentSnapshot(tripId: target.id)
        XCTAssertEqual(
            savedTarget?.segments,
            materialized.segments.map(TripSegmentRecord.init),
            "Deleting a template must not remove segments already saved to a trip"
        )
    }

    func testProtectionAmbiguityLocksCreateAndDeleteToExactRetry() async throws {
        let database = try RouteTemplateTemporaryDatabase()
        let base = try SQLiteTripStore(databaseURL: database.url)
        let source = try await seedSource(in: base)
        let protector = RouteTemplateFailingProtector(failingCalls: [2, 5])
        let store = try ProtectedTripStore(store: base, protector: protector)
        let coordinator = makeRouteCoordinator(now: start.addingTimeInterval(20_000))

        await coordinator.openForEditor(
            snapshot: source,
            canCreateFromStoredSegments: true,
            store: store,
            applyResult: { _ in false }
        )
        coordinator.actions.setTemplateName("보호 경로")
        coordinator.actions.create()
        await waitUntil { coordinator.viewState.isAwaitingExactRetry }
        let committedTemplates = try await base.fetchTripRouteTemplates()
        XCTAssertEqual(committedTemplates.count, 1)

        let lockedCreateState = coordinator.viewState
        coordinator.actions.setTemplateName("바꿔치기 시도")
        coordinator.actions.close()
        XCTAssertEqual(coordinator.viewState, lockedCreateState)
        coordinator.actions.retryPendingOperation()
        await waitUntil {
            !coordinator.viewState.isAwaitingExactRetry
                && coordinator.viewState.templates.count == 1
                && coordinator.viewState.errorMessage == nil
        }

        let templateId = try XCTUnwrap(coordinator.viewState.templates.first?.id)
        coordinator.actions.requestDelete(templateId)
        let deleteConfirmationID = try XCTUnwrap(coordinator.viewState.pendingDeleteConfirmationID)
        coordinator.actions.confirmDelete(deleteConfirmationID, templateId)
        await waitUntil { coordinator.viewState.isAwaitingExactRetry }
        let deletedTemplates = try await base.fetchTripRouteTemplates()
        XCTAssertTrue(deletedTemplates.isEmpty)

        let lockedDeleteState = coordinator.viewState
        coordinator.actions.close()
        coordinator.actions.setTemplateName("다른 경로")
        XCTAssertEqual(coordinator.viewState, lockedDeleteState)
        coordinator.actions.retryPendingOperation()
        await waitUntil {
            !coordinator.viewState.isAwaitingExactRetry
                && coordinator.viewState.templates.isEmpty
                && coordinator.viewState.errorMessage == nil
        }
        let counts = try await base.storageCounts()
        XCTAssertEqual(counts.routeTemplates, 0)
        XCTAssertEqual(counts.routeTemplateTombstones, 1)
        XCTAssertEqual(counts.routeTemplateOperations, 2)
    }

    func testRetainedDeleteConfirmationCannotDeleteNewlySelectedTemplate() async throws {
        let database = try RouteTemplateTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let source = try await seedSource(in: store)
        for (id, operation, name, offset) in [
            ("template-a", "template-a-create", "합성 경로 A", 1.0),
            ("template-b", "template-b-create", "합성 경로 B", 2.0),
        ] {
            _ = try await store.createTripRouteTemplate(
                CreateTripRouteTemplateCommand(
                    templateId: id,
                    operationId: operation,
                    name: name,
                    createdAt: start.addingTimeInterval(10_000 + offset),
                    sourceTripId: source.tripId,
                    expectedSourceSegmentRevision: source.revision
                )
            )
        }
        let coordinator = makeRouteCoordinator(now: start.addingTimeInterval(20_000))
        await coordinator.openManagement(store: store)

        coordinator.actions.requestDelete("template-a")
        let staleConfirmationID = try XCTUnwrap(coordinator.viewState.pendingDeleteConfirmationID)
        let staleConfirmation = coordinator.actions
        staleConfirmation.cancelDelete(staleConfirmationID, "template-a")
        coordinator.actions.requestDelete("template-b")
        XCTAssertEqual(coordinator.viewState.pendingDelete?.id, "template-b")
        let currentConfirmationID = try XCTUnwrap(coordinator.viewState.pendingDeleteConfirmationID)

        staleConfirmation.confirmDelete(staleConfirmationID, "template-a")
        for _ in 0..<20 { await Task.yield() }
        let templatesAfterStaleConfirmation = try await store.fetchTripRouteTemplates()
        XCTAssertEqual(Set(templatesAfterStaleConfirmation.map(\.id)), ["template-a", "template-b"])
        XCTAssertEqual(coordinator.viewState.pendingDelete?.id, "template-b")

        coordinator.actions.confirmDelete(currentConfirmationID, "template-b")
        await waitUntil { coordinator.viewState.templates.map(\.id) == ["template-a"] }
        let templatesAfterCurrentConfirmation = try await store.fetchTripRouteTemplates()
        XCTAssertEqual(templatesAfterCurrentConfirmation.map(\.id), ["template-a"])

        coordinator.actions.requestDelete("template-a")
        let oldSameTargetID = try XCTUnwrap(coordinator.viewState.pendingDeleteConfirmationID)
        let oldSameTargetActions = coordinator.actions
        coordinator.actions.cancelDelete(oldSameTargetID, "template-a")
        coordinator.actions.requestDelete("template-a")
        let newSameTargetID = try XCTUnwrap(coordinator.viewState.pendingDeleteConfirmationID)

        oldSameTargetActions.confirmDelete(oldSameTargetID, "template-a")
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(coordinator.viewState.templates.map(\.id), ["template-a"])
        XCTAssertEqual(coordinator.viewState.pendingDelete?.id, "template-a")

        coordinator.actions.confirmDelete(newSameTargetID, "template-a")
        await waitUntil { coordinator.viewState.templates.isEmpty }
    }

    func testPurgeClearsClosedEditorContextAndRetainedActionsCannotRestoreIt() async throws {
        let database = try RouteTemplateTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let source = try await seedSource(in: store)
        let template = try await store.createTripRouteTemplate(
            CreateTripRouteTemplateCommand(
                templateId: "purge-template",
                operationId: "purge-template-create",
                name: "삭제 후 보존할 합성 경로",
                createdAt: start.addingTimeInterval(4_000),
                sourceTripId: source.tripId,
                expectedSourceSegmentRevision: source.revision
            )
        )
        let coordinator = makeRouteCoordinator(now: start.addingTimeInterval(20_000))
        await coordinator.openForEditor(
            snapshot: source,
            canCreateFromStoredSegments: true,
            store: store,
            applyResult: { _ in false }
        )
        coordinator.actions.setTemplateName("남아서는 안 되는 편집 이름")
        let retainedEditorActions = coordinator.actions

        coordinator.actions.close()
        coordinator.purgeForAllDeletion()

        XCTAssertFalse(coordinator.isPresented)
        XCTAssertEqual(coordinator.viewState, TripRouteTemplateViewState())
        retainedEditorActions.create()
        retainedEditorActions.requestApply(template.id)
        retainedEditorActions.requestDelete(template.id)
        for _ in 0..<20 { await Task.yield() }

        XCTAssertFalse(coordinator.isPresented)
        XCTAssertEqual(coordinator.viewState, TripRouteTemplateViewState())
        let preservedTemplate = try await store.fetchTripRouteTemplate(id: template.id)
        XCTAssertNotNil(preservedTemplate)
    }

    func testSegmentEditorReplacesDraftOnlyAfterConfirmationAndClearsNoticeOnSave() async throws {
        let database = try RouteTemplateTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let source = try await seedSource(in: store)
        let template = try await store.createTripRouteTemplate(
            CreateTripRouteTemplateCommand(
                templateId: "template",
                operationId: "template-create",
                name: "평요일 경로",
                createdAt: start.addingTimeInterval(4_000),
                sourceTripId: source.tripId,
                expectedSourceSegmentRevision: source.revision
            )
        )
        let target = try await completedTrip(
            in: store,
            id: "editor-target",
            startedAt: start.addingTimeInterval(7_200),
            duration: 30 * 60
        )
        _ = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: target.id,
                operationId: "target-baseline",
                expectedSegmentRevision: 0,
                editedAt: try XCTUnwrap(target.endedAt).addingTimeInterval(1),
                segments: [
                    TripSegmentInput(
                        id: "target-original",
                        startedAt: target.startedAt,
                        endedAt: target.startedAt.addingTimeInterval(60),
                        environment: .outdoor,
                        activity: .walking
                    )
                ]
            )
        )

        let routeCoordinator = makeRouteCoordinator(now: start.addingTimeInterval(20_000))
        let editor = makeEditorCoordinator(routeTemplates: routeCoordinator)
        await editor.open(tripId: target.id, store: store)
        XCTAssertEqual(editor.viewState.confirmedSegments.map(\.id), ["target-original"])

        editor.actions.openRouteTemplates()
        await waitUntil { routeCoordinator.isPresented && !routeCoordinator.viewState.isLoading }
        routeCoordinator.actions.requestApply(template.id)
        XCTAssertEqual(editor.viewState.confirmedSegments.map(\.id), ["target-original"])
        routeCoordinator.actions.cancelApply()
        XCTAssertEqual(editor.viewState.confirmedSegments.map(\.id), ["target-original"])

        routeCoordinator.actions.requestApply(template.id)
        routeCoordinator.actions.confirmApply()
        await waitUntil { editor.viewState.importedTemplateNotice != nil }
        XCTAssertFalse(routeCoordinator.isPresented)
        XCTAssertEqual(editor.viewState.confirmedSegments.count, 1)
        XCTAssertNotEqual(editor.viewState.confirmedSegments.first?.id, "target-original")
        XCTAssertEqual(editor.viewState.confirmedSegments.first?.sourceText, "반복 경로 초안 · 저장 전")
        XCTAssertTrue(editor.viewState.isImportedTemplateDraft)
        XCTAssertEqual(editor.viewState.confirmedSegments.first?.routeText, "합성 노선 · 합성 출발 → 합성 도착")
        XCTAssertTrue(editor.viewState.hasUnsavedChanges)
        let unchangedTarget = try await store.fetchTripSegmentSnapshot(tripId: target.id)
        XCTAssertEqual(unchangedTarget?.revision, 1)

        editor.actions.saveSnapshot()
        await waitUntil {
            editor.viewState.revisionText == "저장한 수정 2회"
                && editor.viewState.importedTemplateNotice == nil
        }
        let loadedSaved = try await store.fetchTripSegmentSnapshot(tripId: target.id)
        let saved = try XCTUnwrap(loadedSaved)
        XCTAssertEqual(saved.revision, 2)
        XCTAssertEqual(saved.segments.first?.lineLabel, "합성 노선")
        XCTAssertEqual(saved.segments.first?.environment, .subwayCar)
        XCTAssertEqual(saved.segments.first?.activity, .riding)
        XCTAssertTrue(saved.segments.first?.isTransfer == true)
        XCTAssertEqual(editor.viewState.confirmedSegments.first?.sourceText, "사용자 확인")
        XCTAssertFalse(editor.viewState.isImportedTemplateDraft)
    }

#if DEBUG
    func testRouteTemplateUITestFixtureIsIdempotentAndLeavesTargetAtBaseline() async throws {
        let database = try RouteTemplateTemporaryDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)

        for _ in 0..<2 {
            try await UITestSegmentFixture.seed(in: store)
            try await UITestSegmentFixture.seedRouteTarget(in: store)
        }

        let trips = try await store.fetchTrips()
        XCTAssertEqual(Set(trips.map(\.id)), [
            UITestSegmentFixture.tripId,
            UITestSegmentFixture.routeTargetTripId,
        ])
        let loadedSource = try await store.fetchTripSegmentSnapshot(
            tripId: UITestSegmentFixture.tripId
        )
        let loadedTarget = try await store.fetchTripSegmentSnapshot(
            tripId: UITestSegmentFixture.routeTargetTripId
        )
        let source = try XCTUnwrap(loadedSource)
        let target = try XCTUnwrap(loadedTarget)
        XCTAssertEqual(source.revision, 1)
        XCTAssertEqual(source.segments.map(\.id), [UITestSegmentFixture.segmentId])
        XCTAssertEqual(target.revision, 0)
        XCTAssertTrue(target.segments.isEmpty)
        XCTAssertEqual(target.totalDuration, 30 * 60)
        let templates = try await store.fetchTripRouteTemplates()
        XCTAssertTrue(templates.isEmpty)
    }
#endif
}

private extension TripRouteTemplateCoordinatorTests {
    func makeRouteCoordinator(now: Date) -> TripRouteTemplateCoordinator {
        var counter = 0
        return TripRouteTemplateCoordinator(
            now: { now },
            makeUUID: {
                counter += 1
                return UUID(
                    uuidString: String(format: "00000000-0000-0000-0000-%012d", counter)
                )!
            }
        )
    }

    func makeEditorCoordinator(
        routeTemplates: TripRouteTemplateCoordinator
    ) -> TripSegmentEditorCoordinator {
        var counter = 100
        return TripSegmentEditorCoordinator(
            routeTemplates: routeTemplates,
            now: { self.start.addingTimeInterval(30_000) },
            makeUUID: {
                counter += 1
                return UUID(
                    uuidString: String(format: "00000000-0000-0000-0000-%012d", counter)
                )!
            }
        )
    }

    func completedTrip(
        in store: SQLiteTripStore,
        id: String,
        startedAt: Date,
        duration: TimeInterval
    ) async throws -> TripRecord {
        _ = try await store.startTrip(
            StartTripCommand(
                id: id,
                startedAt: startedAt,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "\(id)-start"
            )
        )
        return try await store.completeTrip(
            tripId: id,
            at: startedAt.addingTimeInterval(duration),
            eventId: "\(id)-complete"
        )
    }

    func seedSource(in store: SQLiteTripStore) async throws -> TripSegmentSnapshot {
        let trip = try await completedTrip(
            in: store,
            id: "source",
            startedAt: start,
            duration: 30 * 60
        )
        return try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: trip.id,
                operationId: "source-segments",
                expectedSegmentRevision: 0,
                editedAt: try XCTUnwrap(trip.endedAt).addingTimeInterval(1),
                segments: [
                    TripSegmentInput(
                        id: "source-segment",
                        startedAt: trip.startedAt.addingTimeInterval(5 * 60),
                        endedAt: trip.startedAt.addingTimeInterval(15 * 60),
                        environment: .subwayCar,
                        activity: .riding,
                        lineLabel: "합성 노선",
                        originStationLabel: "합성 출발",
                        destinationStationLabel: "합성 도착",
                        isTransfer: true
                    )
                ]
            )
        )
    }

    func waitUntil(
        attempts: Int = 300,
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        for _ in 0..<attempts {
            if condition() { return }
            await Task.yield()
        }
        XCTFail("Timed out waiting for coordinator state")
    }
}

private final class RouteTemplateTemporaryDatabase {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TripRouteTemplateCoordinatorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("trips.sqlite")
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class RouteTemplateFailingProtector: DatabaseArtifactProtecting, @unchecked Sendable {
    private let failingCalls: Set<Int>
    private let lock = NSLock()
    private var callCount = 0

    init(failingCalls: Set<Int>) {
        self.failingCalls = failingCalls
    }

    func prepareDirectory() throws {}

    func protectExistingArtifacts() throws {
        let shouldFail = lock.withLock {
            callCount += 1
            return failingCalls.contains(callCount)
        }
        if shouldFail {
            throw TripStoreError.databaseFailure("synthetic route template protection failure")
        }
    }
}

private extension TripSegmentRecord {
    init(_ input: TripSegmentInput) {
        self.init(
            id: input.id,
            startedAt: input.startedAt,
            endedAt: input.endedAt,
            environment: input.environment,
            activity: input.activity,
            lineLabel: input.lineLabel,
            originStationLabel: input.originStationLabel,
            destinationStationLabel: input.destinationStationLabel,
            isTransfer: input.isTransfer
        )
    }
}
