import Foundation

public protocol TripStore: Sendable {
    func startTrip(_ command: StartTripCommand) async throws -> TripRecord
    func appendLocationSamples(
        tripId: String,
        samples: [LocationSampleInput],
        committedAt: Date,
        operationId: String
    ) async throws -> LocationAppendResult
    func checkpoint(tripId: String, at: Date) async throws -> TripRecord
    func recordSessionEvent(
        tripId: String,
        event: SessionEventInput,
        committedAt: Date
    ) async throws
    func changeRecordingMode(
        tripId: String,
        to mode: RecordingMode,
        at: Date,
        eventId: String,
        reason: SessionEventReason
    ) async throws -> TripRecord
    func recoverRecordingTrip(at: Date, eventId: String) async throws -> RecoveryResult?
    func interruptTrip(
        tripId: String,
        at: Date,
        eventId: String,
        reason: SessionEventReason
    ) async throws -> TripRecord
    func resumeInterruptedTrip(tripId: String, at: Date, eventId: String) async throws -> TripRecord
    func completeTrip(tripId: String, at: Date, eventId: String) async throws -> TripRecord
    func fetchActiveTrip() async throws -> TripRecord?
    func fetchTrips() async throws -> [TripRecord]
    func fetchTripDetails(id: String) async throws -> TripDetails?
    func replaceTripSegments(_ command: ReplaceTripSegmentsCommand) async throws -> TripSegmentSnapshot
    func fetchTripSegmentSnapshot(tripId: String) async throws -> TripSegmentSnapshot?
    func fetchTripSegmentHistory(tripId: String) async throws -> [TripSegmentSnapshot]
    func createTripRouteTemplate(
        _ command: CreateTripRouteTemplateCommand
    ) async throws -> TripRouteTemplate
    func fetchTripRouteTemplates() async throws -> [TripRouteTemplateSummary]
    func fetchTripRouteTemplate(id: String) async throws -> TripRouteTemplate?
    func deleteTripRouteTemplate(_ command: DeleteTripRouteTemplateCommand) async throws
    func materializeTripRouteTemplate(
        _ command: MaterializeTripRouteTemplateCommand
    ) async throws -> MaterializedTripRouteTemplate
    func saveTripCalculation(
        _ command: SaveTripCalculationCommand
    ) async throws -> TripCalculationHistoryRecord
    func fetchTripCalculationHistory(
        tripId: String
    ) async throws -> TripCalculationHistorySnapshot?
    func fetchTripCalculation(
        tripId: String,
        inputId: String
    ) async throws -> TripCalculationHistoryRecord?
    func fetchTripDeletionCommand(id: String) async throws -> DeleteTripCommand?
    func fetchDailyTripCalculationSnapshot(
        _ request: DailyTripCalculationSnapshotRequest
    ) async throws -> DailyTripCalculationSnapshot
    func deleteTripCalculation(
        _ command: DeleteTripCalculationCommand
    ) async throws -> DeleteTripCalculationResult
    func deleteTrip(_ command: DeleteTripCommand) async throws
    func deleteAll() async throws
    func storageCounts() async throws -> StoreCounts
}

public enum TripStoreError: Error, Equatable, Sendable {
    case databaseOpenFailed(String)
    case databaseFailure(String)
    case unsupportedSchemaVersion(Int32)
    case invalidIdentifier
    case conflictingIdentifier(String)
    case activeTripExists(String)
    case tripNotFound(String)
    case invalidState(expected: String, actual: TripState)
    case invalidTime
    case timeMovedBackward
    case invalidCoordinate
    case invalidHorizontalAccuracy
    case sampleBeforeTripStart
    case sampleAfterTripEnd
    case observationAfterReceipt
    case conflictingLocationSample(String)
    case conflictingSessionEvent(String)
    case segmentEditingRequiresCompletedTrip(actual: TripState)
    case segmentEditingRequiresPositiveDuration
    case tooManyTripSegments(maximum: Int)
    case duplicateTripSegmentIdentifier(String)
    case invalidTripSegmentRange(String)
    case tripSegmentOutsideTrip(String)
    case overlappingTripSegments(String, String)
    case invalidTripSegmentLabel(field: String)
    case staleSegmentRevision(expected: Int, actual: Int)
    case conflictingSegmentOperation(String)
    case invalidRouteTemplateName
    case duplicateRouteTemplateName(String)
    case tooManyRouteTemplates(maximum: Int)
    case routeTemplateRequiresSegments
    case routeTemplateNotFound(String)
    case routeTemplateDeleted(String)
    case conflictingRouteTemplateOperation(String)
    case staleSourceSegmentRevision(expected: Int, actual: Int)
    case staleTargetSegmentRevision(expected: Int, actual: Int)
    case invalidRouteTemplateSegmentIdentifiers
    case routeTemplateDoesNotFit(String)
    case calculationHistoryRequiresCompletedTrip(actual: TripState)
    case calculationHistoryRequiresPositiveDuration
    case staleCalculationGeneration
    case staleCalculationDeletionEpoch(expected: Int, actual: Int)
    case staleCalculationTripRevision(expected: Int, actual: Int)
    case staleCalculationSegmentRevision(expected: Int, actual: Int)
    case calculationTripSnapshotMismatch
    case conflictingCalculationHistory(String)
    case calculationArchiveTooLarge(maximumBytes: Int)
    case tooManyTripCalculations(maximum: Int)
    case calculationStorageLimitExceeded(maximumBytes: Int)
    case calculationDeletionEpochOverflow
    case invalidDailyTripReportRange
    case tooManyDailyTripReportTrips(maximum: Int)
    case tooManyDailyTripReportHeaders(maximum: Int)
    case tooManyDailyTripReportSelections(maximum: Int)
    case duplicateDailyTripReportSelection(String)
    case dailyTripReportArchiveLimitExceeded(maximumBytes: Int)
    case corruptStoredValue(String)
}

extension TripStoreError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .databaseOpenFailed(message): "기록 저장소를 열 수 없습니다: \(message)"
        case let .databaseFailure(message): "기록 저장 작업에 실패했습니다: \(message)"
        case let .unsupportedSchemaVersion(version): "지원하지 않는 기록 DB 버전입니다: \(version)"
        case .invalidIdentifier: "기록 식별자가 비어 있습니다."
        case let .conflictingIdentifier(id): "같은 식별자에 다른 기록이 있습니다: \(id)"
        case let .activeTripExists(id): "종료되지 않은 이동이 이미 있습니다: \(id)"
        case let .tripNotFound(id): "이동 기록을 찾을 수 없습니다: \(id)"
        case let .invalidState(expected, actual): "상태 전이를 수행할 수 없습니다. 필요: \(expected), 현재: \(actual.rawValue)"
        case .invalidTime: "시각은 유한한 값이어야 합니다."
        case .timeMovedBackward: "기록 시각이 이전 checkpoint보다 뒤로 이동했습니다."
        case .invalidCoordinate: "위치 좌표가 유효 범위를 벗어났습니다."
        case .invalidHorizontalAccuracy: "수평 정확도는 유한한 0 이상의 값이어야 합니다."
        case .sampleBeforeTripStart: "이동 시작 전 위치 표본은 저장할 수 없습니다."
        case .sampleAfterTripEnd: "이동 종료 후 위치 표본은 저장할 수 없습니다."
        case .observationAfterReceipt: "수신시각보다 미래인 위치 관측은 저장할 수 없습니다."
        case let .conflictingLocationSample(id): "같은 위치 ID에 다른 원관측이 있습니다: \(id)"
        case let .conflictingSessionEvent(id): "같은 사건 ID에 다른 내용이 있습니다: \(id)"
        case let .segmentEditingRequiresCompletedTrip(actual):
            "완료된 이동만 구간을 편집할 수 있습니다. 현재: \(actual.rawValue)"
        case .segmentEditingRequiresPositiveDuration:
            "길이가 0보다 큰 이동만 구간을 편집할 수 있습니다."
        case let .tooManyTripSegments(maximum):
            "구간은 최대 \(maximum)개까지 저장할 수 있습니다."
        case let .duplicateTripSegmentIdentifier(id):
            "같은 구간 ID가 두 번 포함되어 있습니다: \(id)"
        case let .invalidTripSegmentRange(id):
            "구간 시작과 종료 시각을 확인해 주세요: \(id)"
        case let .tripSegmentOutsideTrip(id):
            "이동 시간 범위를 벗어난 구간입니다: \(id)"
        case let .overlappingTripSegments(first, second):
            "서로 겹치는 구간이 있습니다: \(first), \(second)"
        case let .invalidTripSegmentLabel(field):
            "\(field) 입력은 양끝 공백을 제외하고 80자 이내여야 하며 제어문자를 포함할 수 없습니다."
        case let .staleSegmentRevision(expected, actual):
            "구간 내용이 다른 곳에서 변경되었습니다. 기준 \(expected), 최신 \(actual)"
        case let .conflictingSegmentOperation(id):
            "같은 구간 수정 요청 ID에 다른 내용이 있습니다: \(id)"
        case .invalidRouteTemplateName:
            "반복 경로 이름은 양끝 공백을 제외한 1~60자이며 제어문자를 포함할 수 없습니다."
        case let .duplicateRouteTemplateName(name):
            "같은 이름의 반복 경로가 이미 있습니다: \(name)"
        case let .tooManyRouteTemplates(maximum):
            "반복 경로는 최대 \(maximum)개까지 저장할 수 있습니다."
        case .routeTemplateRequiresSegments:
            "저장된 입력 구간이 하나 이상 있어야 반복 경로를 만들 수 있습니다."
        case let .routeTemplateNotFound(id):
            "반복 경로를 찾을 수 없습니다: \(id)"
        case let .routeTemplateDeleted(id):
            "삭제된 반복 경로 ID는 다시 사용할 수 없습니다: \(id)"
        case let .conflictingRouteTemplateOperation(id):
            "같은 반복 경로 요청 ID에 다른 내용이 있습니다: \(id)"
        case let .staleSourceSegmentRevision(expected, actual):
            "반복 경로 원본 구간이 변경되었습니다. 기준 \(expected), 최신 \(actual)"
        case let .staleTargetSegmentRevision(expected, actual):
            "반복 경로를 불러올 대상 구간이 변경되었습니다. 기준 \(expected), 최신 \(actual)"
        case .invalidRouteTemplateSegmentIdentifiers:
            "불러올 구간의 새 식별자 수와 중복 여부를 확인해 주세요."
        case let .routeTemplateDoesNotFit(id):
            "반복 경로 구간이 대상 이동 시간을 벗어납니다: \(id)"
        case let .calculationHistoryRequiresCompletedTrip(actual):
            "완료된 이동의 계산만 저장할 수 있습니다. 현재: \(actual.rawValue)"
        case .calculationHistoryRequiresPositiveDuration:
            "길이가 0보다 큰 이동의 계산만 저장할 수 있습니다."
        case .staleCalculationGeneration:
            "계산 이력의 저장 세대가 달라졌습니다. 다시 읽어 주세요."
        case let .staleCalculationDeletionEpoch(expected, actual):
            "계산 이력 삭제 상태가 달라졌습니다. 기준 \(expected), 최신 \(actual)"
        case let .staleCalculationTripRevision(expected, actual):
            "이동 기록이 변경되었습니다. 기준 \(expected), 최신 \(actual)"
        case let .staleCalculationSegmentRevision(expected, actual):
            "이동 구간이 변경되었습니다. 기준 \(expected), 최신 \(actual)"
        case .calculationTripSnapshotMismatch:
            "계산에 사용한 이동 정보가 현재 기록과 다릅니다."
        case let .conflictingCalculationHistory(inputId):
            "같은 계산 ID에 다른 내용이 있습니다: \(inputId)"
        case let .calculationArchiveTooLarge(maximumBytes):
            "계산 결과가 저장 한도(\(maximumBytes) bytes)를 넘었습니다."
        case let .tooManyTripCalculations(maximum):
            "계산 이력은 최대 \(maximum)건까지 저장할 수 있습니다."
        case let .calculationStorageLimitExceeded(maximumBytes):
            "계산 이력 저장 용량 한도(\(maximumBytes) bytes)를 넘었습니다."
        case .calculationDeletionEpochOverflow:
            "계산 이력 삭제 상태를 더 증가시킬 수 없습니다."
        case .invalidDailyTripReportRange:
            "하루 이동 리포트의 조회 범위를 확인해 주세요."
        case let .tooManyDailyTripReportTrips(maximum):
            "하루 이동 리포트는 이동 \(maximum)건까지 조회할 수 있습니다."
        case let .tooManyDailyTripReportHeaders(maximum):
            "하루 이동 리포트는 계산 이력 \(maximum)건까지 조회할 수 있습니다."
        case let .tooManyDailyTripReportSelections(maximum):
            "하루 이동 리포트는 계산 이력 \(maximum)건까지 선택할 수 있습니다."
        case let .duplicateDailyTripReportSelection(tripId):
            "한 이동에는 계산 이력을 하나만 선택할 수 있습니다: \(tripId)"
        case let .dailyTripReportArchiveLimitExceeded(maximumBytes):
            "선택한 계산 이력의 합계가 조회 한도(\(maximumBytes) bytes)를 넘었습니다."
        case let .corruptStoredValue(field): "저장된 필드를 해석할 수 없습니다: \(field)"
        }
    }
}
