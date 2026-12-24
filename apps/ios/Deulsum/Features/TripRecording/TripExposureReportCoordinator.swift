import ExposureCore
import Foundation
import TripCore

enum TripExposureReportStatus: Equatable {
    case idle
    case loading
    case ready
    case unavailable
    case failure
}

struct TripExposureReportViewState: Equatable {
    var status: TripExposureReportStatus = .idle
    var report: TripExposureReportPresentation?
    var message: String?
}

struct TripExposureReportPresentation: Equatable {
    let tripId: String
    let startedAt: Date
    let endedAt: Date
    let captureOriginText: String
    let coverage: TripExposureReportCoverageItem
    let pm25: TripExposureReportPollutantItem
    let pm10: TripExposureReportPollutantItem
    let days: [TripExposureReportDayItem]
    let intervals: [TripExposureReportIntervalItem]
}

struct TripExposureReportCoverageItem: Equatable {
    let totalText: String
    let inputText: String
    let knownEnvironmentText: String
    let knownActivityText: String
    let unassignedText: String
}

struct TripExposureReportPollutantItem: Equatable {
    let title: String
    let doseText: String
    let rangeText: String
    let reasonText: String
}

struct TripExposureReportDayItem: Equatable, Identifiable {
    let id: String
    let title: String
    let rangeText: String
    let pm25: TripExposureReportPollutantItem
    let pm10: TripExposureReportPollutantItem
}

struct TripExposureReportIntervalItem: Equatable, Identifiable {
    let id: String
    let rangeText: String
    let sourceText: String
    let environmentText: String
    let activityText: String
    let pm25Text: String
    let pm10Text: String
    let ventilationText: String
}

@MainActor
final class TripExposureReportCoordinator: ObservableObject {
    typealias DetailsLoader = (any TripStore, String) async throws -> TripDetails?
    typealias SnapshotLoader = (any TripStore, String) async throws -> TripSegmentSnapshot?

    @Published private(set) var viewState = TripExposureReportViewState()
    private(set) var acceptedReport: CompletedTripExposureReport?
    private(set) var acceptedRequest: CompletedTripExposureReportRequest?
    private(set) var acceptedCaptureOrigin: CaptureOrigin?

    private let builder: CompletedTripExposureReportBuilder
    private let loadDetails: DetailsLoader
    private let loadSnapshot: SnapshotLoader
    private var generation: UInt64 = 0
    private var request: (tripId: String, store: any TripStore)?

    init(
        builder: CompletedTripExposureReportBuilder = CompletedTripExposureReportBuilder(),
        loadDetails: @escaping DetailsLoader = { store, id in
            try await store.fetchTripDetails(id: id)
        },
        loadSnapshot: @escaping SnapshotLoader = { store, id in
            try await store.fetchTripSegmentSnapshot(tripId: id)
        }
    ) {
        self.builder = builder
        self.loadDetails = loadDetails
        self.loadSnapshot = loadSnapshot
    }

    func open(tripId: String, store: any TripStore) async {
        generation &+= 1
        let expectedGeneration = generation
        request = (tripId, store)
        acceptedReport = nil
        acceptedRequest = nil
        acceptedCaptureOrigin = nil
        viewState = TripExposureReportViewState(status: .loading)

        do {
            let bundle = try await readConsistentBundle(
                tripId: tripId,
                store: store,
                expectedGeneration: expectedGeneration
            )
            guard isCurrent(expectedGeneration, tripId: tripId) else { return }
            let sourceRequest = Self.makeRequest(trip: bundle.trip, snapshot: bundle.snapshot)
            let report = try builder.build(sourceRequest)
            guard isCurrent(expectedGeneration, tripId: tripId) else { return }
            acceptedReport = report
            acceptedRequest = sourceRequest
            acceptedCaptureOrigin = bundle.trip.captureOrigin
            viewState = TripExposureReportViewState(
                status: .ready,
                report: Self.present(report, captureOrigin: bundle.trip.captureOrigin)
            )
        } catch is CancellationError {
            return
        } catch let error as SourceError {
            guard isCurrent(expectedGeneration, tripId: tripId) else { return }
            viewState = TripExposureReportViewState(
                status: .unavailable,
                message: error.message
            )
        } catch let error where error is CompletedTripExposureReportError
            || error is ExposureAlignmentError
            || error is ExposureValidationError {
            guard isCurrent(expectedGeneration, tripId: tripId) else { return }
            viewState = TripExposureReportViewState(
                status: .unavailable,
                message: "이 이동의 시간과 구간을 리포트로 만들 수 없습니다. 구간을 확인한 뒤 다시 시도해 주세요."
            )
        } catch {
            guard isCurrent(expectedGeneration, tripId: tripId) else { return }
            viewState = TripExposureReportViewState(
                status: .failure,
                message: "이동 리포트를 불러오지 못했습니다. 저장소를 확인한 뒤 다시 시도해 주세요."
            )
        }
    }

    func retry() async {
        guard let request else { return }
        await open(tripId: request.tripId, store: request.store)
    }

    func invalidate() {
        generation &+= 1
        request = nil
        acceptedReport = nil
        acceptedRequest = nil
        acceptedCaptureOrigin = nil
        viewState = TripExposureReportViewState()
    }
}

private extension TripExposureReportCoordinator {
    struct AcceptedBundle {
        let trip: TripRecord
        let snapshot: TripSegmentSnapshot
    }

    enum SourceError: Error {
        case deleted
        case invalidInput
        case sourceChanged

        var message: String {
            switch self {
            case .deleted:
                "이동 기록을 찾을 수 없습니다. 목록으로 돌아가 다시 확인해 주세요."
            case .invalidInput:
                "길이가 있는 완료 이동에서만 리포트를 볼 수 있습니다."
            case .sourceChanged:
                "이동 또는 구간이 읽는 동안 변경되었습니다. 리포트를 다시 열어 주세요."
            }
        }
    }

    func readConsistentBundle(
        tripId: String,
        store: any TripStore,
        expectedGeneration: UInt64
    ) async throws -> AcceptedBundle {
        for attempt in 0..<2 {
            guard isCurrent(expectedGeneration, tripId: tripId) else { throw CancellationError() }
            guard let detailsA = try await loadDetails(store, tripId) else { throw SourceError.deleted }
            guard Self.isEligible(detailsA.trip) else { throw SourceError.invalidInput }
            guard isCurrent(expectedGeneration, tripId: tripId) else { throw CancellationError() }
            let loadedSnapshot: TripSegmentSnapshot?
            do {
                loadedSnapshot = try await loadSnapshot(store, tripId)
            } catch let error as TripStoreError where Self.isSnapshotEligibilityError(error) {
                if attempt == 0 { continue }
                throw SourceError.sourceChanged
            }
            guard let snapshot = loadedSnapshot else { throw SourceError.deleted }
            guard isCurrent(expectedGeneration, tripId: tripId) else { throw CancellationError() }
            guard let detailsB = try await loadDetails(store, tripId) else { throw SourceError.deleted }
            guard isCurrent(expectedGeneration, tripId: tripId) else { throw CancellationError() }

            if detailsA.trip.id == tripId,
               detailsB.trip.id == tripId,
               snapshot.tripId == tripId,
               Self.matches(detailsA.trip, detailsB.trip),
               Self.isEligible(detailsB.trip),
               Self.matches(snapshot, trip: detailsB.trip) {
                return AcceptedBundle(trip: detailsB.trip, snapshot: snapshot)
            }
            if attempt == 1 { throw SourceError.sourceChanged }
        }
        throw SourceError.sourceChanged
    }

    func isCurrent(_ expectedGeneration: UInt64, tripId: String) -> Bool {
        generation == expectedGeneration && request?.tripId == tripId
    }

    static func matches(_ first: TripRecord, _ second: TripRecord) -> Bool {
        first.id == second.id
            && first.revision == second.revision
            && first.state == second.state
            && first.startedAt == second.startedAt
            && first.endedAt == second.endedAt
            && first.timeZone == second.timeZone
            && first.captureOrigin == second.captureOrigin
    }

    static func isEligible(_ trip: TripRecord) -> Bool {
        trip.state == .completed
            && trip.endedAt.map { $0 > trip.startedAt } == true
    }

    static func isSnapshotEligibilityError(_ error: TripStoreError) -> Bool {
        switch error {
        case .segmentEditingRequiresCompletedTrip, .segmentEditingRequiresPositiveDuration:
            true
        default:
            false
        }
    }

    static func matches(_ snapshot: TripSegmentSnapshot, trip: TripRecord) -> Bool {
        guard let endedAt = trip.endedAt else { return false }
        return snapshot.tripId == trip.id
            && snapshot.tripRevision == trip.revision
            && snapshot.tripStartedAt == trip.startedAt
            && snapshot.tripEndedAt == endedAt
    }

    static func makeRequest(
        trip: TripRecord,
        snapshot: TripSegmentSnapshot
    ) -> CompletedTripExposureReportRequest {
        CompletedTripExposureReportRequest(
            trip: TripInput(
                id: trip.id,
                startedAt: trip.startedAt,
                endedAt: trip.endedAt ?? trip.startedAt,
                timeZone: trip.timeZone
            ),
            tripState: tripState(trip.state),
            tripRevision: trip.revision,
            segmentRevision: snapshot.revision,
            segments: snapshot.segments.map {
                CompletedTripReportSegment(
                    id: $0.id,
                    startedAt: $0.startedAt,
                    endedAt: $0.endedAt,
                    environment: environment($0.environment),
                    activity: activity($0.activity)
                )
            }
        )
    }

    static func tripState(_ state: TripState) -> CompletedTripReportTripState {
        switch state {
        case .recording: .recording
        case .interrupted: .interrupted
        case .completed: .completed
        }
    }

    static func environment(_ value: TripSegmentEnvironment) -> TravelEnvironment {
        switch value {
        case .outdoor: .outdoor
        case .subwayPlatform: .subwayPlatform
        case .subwayCar: .subwayCar
        case .unknown: .unknown
        }
    }

    static func activity(_ value: TripSegmentActivity) -> Activity {
        switch value {
        case .walking: .walking
        case .running: .running
        case .resting: .resting
        case .riding: .riding
        case .unknown: .unknown
        }
    }
}

private extension TripExposureReportCoordinator {
    static func present(
        _ report: CompletedTripExposureReport,
        captureOrigin: CaptureOrigin
    ) -> TripExposureReportPresentation {
        let timeZone = TimeZone(identifier: report.alignment.exposureInput.trip.timeZone)
            ?? TimeZone(secondsFromGMT: 0)!
        return TripExposureReportPresentation(
            tripId: report.inputReference.tripId,
            startedAt: report.alignment.exposureInput.trip.startedAt,
            endedAt: report.alignment.exposureInput.trip.endedAt,
            captureOriginText: originText(captureOrigin),
            coverage: TripExposureReportCoverageItem(
                totalText: durationText(report.coverage.totalSeconds),
                inputText: durationText(report.coverage.inputSeconds),
                knownEnvironmentText: durationText(report.coverage.knownEnvironmentSeconds),
                knownActivityText: durationText(report.coverage.knownActivitySeconds),
                unassignedText: durationText(report.coverage.unassignedSeconds)
            ),
            pm25: pollutantItem(
                title: "PM2.5",
                exposure: report.calculation.pollutants.pm25
            ),
            pm10: pollutantItem(
                title: "PM10",
                exposure: report.calculation.pollutants.pm10
            ),
            days: report.days.map { day in
                TripExposureReportDayItem(
                    id: day.id,
                    title: dayTitle(day.date),
                    rangeText: rangeText(day.scopeStartedAt, day.scopeEndedAt, timeZone: timeZone),
                    pm25: pollutantItem(title: "PM2.5", exposure: day.pollutants.pm25),
                    pm10: pollutantItem(title: "PM10", exposure: day.pollutants.pm10)
                )
            },
            intervals: report.intervals.map { interval in
                TripExposureReportIntervalItem(
                    id: interval.id,
                    rangeText: rangeText(interval.startedAt, interval.endedAt, timeZone: timeZone),
                    sourceText: interval.source == .userInput ? "사용자가 입력한 구간" : "구간 미입력 시간",
                    environmentText: environmentText(interval.environment),
                    activityText: activityText(interval.activity),
                    pm25Text: "PM2.5 · 이동에 적용할 농도 자료가 연결되지 않았습니다.",
                    pm10Text: "PM10 · 이동에 적용할 농도 자료가 연결되지 않았습니다.",
                    ventilationText: "호흡량 산정 자료가 없습니다."
                )
            }
        )
    }

    static func pollutantItem(
        title: String,
        exposure: PollutantExposure
    ) -> TripExposureReportPollutantItem {
        TripExposureReportPollutantItem(
            title: title,
            doseText: "미산정",
            rangeText: "산정 \(durationText(exposure.calculatedSeconds)) / 전체 \(durationText(exposure.scopeSeconds))",
            reasonText: "이동에 적용할 농도 자료가 연결되지 않았습니다. 호흡량 산정 자료가 없습니다."
        )
    }

    static func durationText(_ rawSeconds: TimeInterval) -> String {
        let seconds = max(0, Int(rawSeconds.rounded(.down)))
        let hours = seconds / 3_600
        let minutes = (seconds % 3_600) / 60
        let remainder = seconds % 60
        if hours > 0 { return "\(hours)시간 \(minutes)분 \(remainder)초" }
        if minutes > 0 { return "\(minutes)분 \(remainder)초" }
        return "\(remainder)초"
    }

    static func rangeText(_ start: Date, _ end: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy.MM.dd HH:mm:ss"
        return "\(formatter.string(from: start)) – \(formatter.string(from: end))"
    }

    static func dayTitle(_ raw: String) -> String {
        let parts = raw.split(separator: "-")
        guard parts.count == 3 else { return raw }
        return "\(parts[0])년 \(Int(parts[1]) ?? 0)월 \(Int(parts[2]) ?? 0)일"
    }

    static func originText(_ origin: CaptureOrigin) -> String {
        switch origin {
        case .device: "실제 기기 기록"
        case .simulator: "시뮬레이터 기록"
        case .uiTest: "UI 시험 기록"
        }
    }

    static func environmentText(_ environment: TravelEnvironment) -> String {
        switch environment {
        case .outdoor: "환경 · 실외"
        case .subwayPlatform: "환경 · 지하철 승강장"
        case .subwayCar: "환경 · 지하철 객차"
        case .unknown: "환경 · 미확인"
        }
    }

    static func activityText(_ activity: Activity) -> String {
        switch activity {
        case .walking: "활동 · 걷기"
        case .running: "활동 · 달리기"
        case .resting: "활동 · 휴식"
        case .riding: "활동 · 탑승"
        case .unknown: "활동 · 미확인"
        }
    }
}
