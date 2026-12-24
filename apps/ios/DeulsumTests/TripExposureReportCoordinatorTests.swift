import SQLite3
import XCTest
import TripCore
@testable import Deulsum

@MainActor
final class TripExposureReportCoordinatorTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_789_051_800)

    func testStoredCompletedTripAndLatestSegmentsProduceReadyMissingDataReport() async throws {
        let database = try ReportTestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        try await seedTrip(in: store)
        let coordinator = TripExposureReportCoordinator()

        await coordinator.open(tripId: "report-trip", store: store)

        XCTAssertEqual(coordinator.viewState.status, .ready)
        let report = try XCTUnwrap(coordinator.viewState.report)
        XCTAssertEqual(report.captureOriginText, "UI 시험 기록")
        XCTAssertEqual(report.coverage.totalText, "30분 0초")
        XCTAssertEqual(report.coverage.inputText, "10분 0초")
        XCTAssertEqual(report.coverage.knownEnvironmentText, "10분 0초")
        XCTAssertEqual(report.coverage.knownActivityText, "0초")
        XCTAssertEqual(report.coverage.unassignedText, "20분 0초")
        XCTAssertEqual(report.pm25.doseText, "미산정")
        XCTAssertEqual(report.pm25.rangeText, "산정 0초 / 전체 30분 0초")
        XCTAssertEqual(report.pm10.rangeText, "산정 0초 / 전체 30분 0초")
        XCTAssertEqual(report.days.map(\.rangeText), [
            "2026.09.10 23:50:00 – 2026.09.11 00:00:00",
            "2026.09.11 00:00:00 – 2026.09.11 00:20:00",
        ])
        XCTAssertEqual(report.intervals.count, 3)
        XCTAssertEqual(report.intervals.filter { $0.sourceText == "구간 미입력 시간" }.count, 2)
    }

    func testRetryReadsNewestCommittedSegmentRevision() async throws {
        let database = try ReportTestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        try await seedTrip(in: store)
        let coordinator = TripExposureReportCoordinator()
        await coordinator.open(tripId: "report-trip", store: store)
        XCTAssertEqual(coordinator.viewState.report?.coverage.inputText, "10분 0초")

        let loadedSnapshot = try await store.fetchTripSegmentSnapshot(tripId: "report-trip")
        let snapshot = try XCTUnwrap(loadedSnapshot)
        _ = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: "report-trip",
                operationId: "report-edit-2",
                expectedSegmentRevision: snapshot.revision,
                editedAt: start.addingTimeInterval(1_802),
                segments: [
                    TripSegmentInput(
                        id: "confirmed",
                        startedAt: start.addingTimeInterval(300),
                        endedAt: start.addingTimeInterval(1_500),
                        environment: .subwayCar,
                        activity: .unknown
                    ),
                ]
            )
        )

        await coordinator.retry()

        XCTAssertEqual(coordinator.viewState.status, .ready)
        XCTAssertEqual(coordinator.viewState.report?.coverage.inputText, "20분 0초")
        XCTAssertEqual(coordinator.viewState.report?.coverage.unassignedText, "10분 0초")
    }

    func testRepeatedChangingSourceStopsAfterOneBoundedRetry() async throws {
        let database = try ReportTestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let script = ReportReadScript(
            details: [details(revision: 2), details(revision: 3), details(revision: 4), details(revision: 5)],
            snapshots: [snapshot(tripRevision: 2), snapshot(tripRevision: 4)]
        )
        let coordinator = TripExposureReportCoordinator(
            loadDetails: { _, _ in try await script.nextDetails() },
            loadSnapshot: { _, _ in try await script.nextSnapshot() }
        )

        await coordinator.open(tripId: "report-trip", store: store)

        XCTAssertEqual(coordinator.viewState.status, .unavailable)
        XCTAssertTrue(coordinator.viewState.message?.contains("변경") == true)
        let counts = await script.counts()
        XCTAssertEqual(counts.details, 4)
        XCTAssertEqual(counts.snapshots, 2)
    }

    func testInvalidationPreventsLateReadFromRepopulatingClosedReport() async throws {
        let database = try ReportTestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let gate = ReportDetailsGate(value: details(revision: 2))
        let coordinator = TripExposureReportCoordinator(
            loadDetails: { _, _ in await gate.load() },
            loadSnapshot: { _, _ in self.snapshot(tripRevision: 2) }
        )

        let task = Task { await coordinator.open(tripId: "report-trip", store: store) }
        await gate.waitUntilBlocked()
        coordinator.invalidate()
        await gate.release()
        await task.value

        XCTAssertEqual(coordinator.viewState.status, .idle)
        XCTAssertNil(coordinator.viewState.report)
    }

    func testReadFailureIsRetryableAndDoesNotExposeUnderlyingMessage() async throws {
        let database = try ReportTestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let script = ReportFailOnceScript(
            details: details(revision: 2),
            snapshot: snapshot(tripRevision: 2)
        )
        let coordinator = TripExposureReportCoordinator(
            loadDetails: { _, _ in try await script.loadDetails() },
            loadSnapshot: { _, _ in await script.loadSnapshot() }
        )

        await coordinator.open(tripId: "report-trip", store: store)
        XCTAssertEqual(coordinator.viewState.status, .failure)
        XCTAssertFalse(coordinator.viewState.message?.contains("canary-coordinate") == true)

        await coordinator.retry()
        XCTAssertEqual(coordinator.viewState.status, .ready)
    }

    func testActualRecordingStoreIsUnavailableWithoutCallingCompletedSnapshotPath() async throws {
        let database = try ReportTestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        _ = try await store.startTrip(
            StartTripCommand(
                id: "report-trip",
                startedAt: start,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "unfinished-start"
            )
        )
        let coordinator = TripExposureReportCoordinator()

        await coordinator.open(tripId: "report-trip", store: store)

        XCTAssertEqual(coordinator.viewState.status, .unavailable)
        XCTAssertTrue(coordinator.viewState.message?.contains("완료 이동") == true)
    }

    func testSnapshotEligibilityRaceRetriesWholeBundleThenUsesConsistentSource() async throws {
        let database = try ReportTestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let details = details(revision: 2)
        let race = ReportSnapshotEligibilityRace(snapshot: snapshot(tripRevision: 2))
        let coordinator = TripExposureReportCoordinator(
            loadDetails: { _, _ in details },
            loadSnapshot: { _, _ in try await race.loadSnapshot() }
        )

        await coordinator.open(tripId: "report-trip", store: store)

        XCTAssertEqual(coordinator.viewState.status, .ready)
        let reads = await race.readCount()
        XCTAssertEqual(reads, 2)
    }

    func testConsistentDifferentTripReturnedByBrokenLoadersIsRejected() async throws {
        let database = try ReportTestDatabase()
        let store = try SQLiteTripStore(databaseURL: database.url)
        let wrongDetails = details(id: "different-trip", revision: 2)
        let wrongSnapshot = snapshot(id: "different-trip", tripRevision: 2)
        let coordinator = TripExposureReportCoordinator(
            loadDetails: { _, _ in wrongDetails },
            loadSnapshot: { _, _ in wrongSnapshot }
        )

        await coordinator.open(tripId: "report-trip", store: store)

        XCTAssertEqual(coordinator.viewState.status, .unavailable)
        XCTAssertTrue(coordinator.viewState.message?.contains("변경") == true)
        XCTAssertNil(coordinator.viewState.report)
    }
}

private extension TripExposureReportCoordinatorTests {
    func seedTrip(in store: SQLiteTripStore) async throws {
        _ = try await store.startTrip(
            StartTripCommand(
                id: "report-trip",
                startedAt: start,
                recordingMode: .manual,
                captureOrigin: .uiTest,
                eventId: "report-start"
            )
        )
        _ = try await store.completeTrip(
            tripId: "report-trip",
            at: start.addingTimeInterval(1_800),
            eventId: "report-complete"
        )
        let loadedBaseline = try await store.fetchTripSegmentSnapshot(tripId: "report-trip")
        let baseline = try XCTUnwrap(loadedBaseline)
        _ = try await store.replaceTripSegments(
            ReplaceTripSegmentsCommand(
                tripId: "report-trip",
                operationId: "report-edit-1",
                expectedSegmentRevision: baseline.revision,
                editedAt: start.addingTimeInterval(1_801),
                segments: [
                    TripSegmentInput(
                        id: "confirmed",
                        startedAt: start.addingTimeInterval(300),
                        endedAt: start.addingTimeInterval(900),
                        environment: .subwayCar,
                        activity: .unknown
                    ),
                ]
            )
        )
    }

    func details(id: String = "report-trip", revision: Int) -> TripDetails {
        TripDetails(
            trip: TripRecord(
                id: id,
                startedAt: start,
                endedAt: start.addingTimeInterval(1_800),
                state: .completed,
                timeZone: SQLiteTripStore.supportedTimeZone,
                revision: revision,
                recordingMode: .manual,
                lastCheckpointAt: start.addingTimeInterval(1_800),
                captureOrigin: .uiTest
            ),
            locationSamples: [],
            sessionEvents: []
        )
    }

    func snapshot(id: String = "report-trip", tripRevision: Int) -> TripSegmentSnapshot {
        TripSegmentSnapshot(
            tripId: id,
            revision: 1,
            tripRevision: tripRevision,
            tripStartedAt: start,
            tripEndedAt: start.addingTimeInterval(1_800),
            editedAt: start.addingTimeInterval(1_801),
            segments: [],
            timeline: []
        )
    }
}

private actor ReportReadScript {
    private var detailsValues: [TripDetails]
    private var snapshotValues: [TripSegmentSnapshot]
    private var detailsReads = 0
    private var snapshotReads = 0

    init(details: [TripDetails], snapshots: [TripSegmentSnapshot]) {
        detailsValues = details
        snapshotValues = snapshots
    }

    func nextDetails() throws -> TripDetails? {
        detailsReads += 1
        guard !detailsValues.isEmpty else { throw TripStoreError.databaseFailure("exhausted") }
        return detailsValues.removeFirst()
    }

    func nextSnapshot() throws -> TripSegmentSnapshot? {
        snapshotReads += 1
        guard !snapshotValues.isEmpty else { throw TripStoreError.databaseFailure("exhausted") }
        return snapshotValues.removeFirst()
    }

    func counts() -> (details: Int, snapshots: Int) {
        (detailsReads, snapshotReads)
    }
}

private actor ReportDetailsGate {
    private let value: TripDetails
    private var isBlocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    init(value: TripDetails) {
        self.value = value
    }

    func load() async -> TripDetails? {
        isBlocked = true
        let waiters = waiters
        self.waiters.removeAll()
        waiters.forEach { $0.resume() }
        await withCheckedContinuation { releaseContinuation = $0 }
        return value
    }

    func waitUntilBlocked() async {
        if isBlocked { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private actor ReportFailOnceScript {
    private let details: TripDetails
    private let snapshot: TripSegmentSnapshot
    private var shouldFail = true

    init(details: TripDetails, snapshot: TripSegmentSnapshot) {
        self.details = details
        self.snapshot = snapshot
    }

    func loadDetails() throws -> TripDetails? {
        if shouldFail {
            shouldFail = false
            throw TripStoreError.databaseFailure("canary-coordinate-37.5-127.0")
        }
        return details
    }

    func loadSnapshot() -> TripSegmentSnapshot? { snapshot }
}

private actor ReportSnapshotEligibilityRace {
    private let snapshot: TripSegmentSnapshot
    private var reads = 0

    init(snapshot: TripSegmentSnapshot) {
        self.snapshot = snapshot
    }

    func loadSnapshot() throws -> TripSegmentSnapshot? {
        reads += 1
        if reads == 1 {
            throw TripStoreError.segmentEditingRequiresCompletedTrip(actual: .recording)
        }
        return snapshot
    }

    func readCount() -> Int { reads }
}

private final class ReportTestDatabase {
    let url: URL

    init() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeulsumReportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("trips.sqlite3")
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
