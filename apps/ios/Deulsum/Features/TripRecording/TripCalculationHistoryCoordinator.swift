import ExposureCore
import Foundation
import TripCore

enum TripCalculationHistoryStatus: Equatable {
    case idle
    case loading
    case ready
    case pending
    case failure
}

struct TripCalculationHistoryItem: Equatable, Identifiable {
    let id: String
    let savedAtText: String
    let revisionText: String
    let sourceText: String
}

struct TripCalculationHistoryDetailItem: Equatable {
    let id: String
    let savedAtText: String
    let revisionText: String
    let stationText: String
    let inputText: String
    let assumptionText: String
    let result: TripOutdoorStationScenarioResultItem?
    let unreadableMessage: String?
}

struct TripCalculationHistoryViewState: Equatable {
    var isPresented = false
    var status: TripCalculationHistoryStatus = .idle
    var items: [TripCalculationHistoryItem] = []
    var detail: TripCalculationHistoryDetailItem?
    var message: String?
    var confirmDeleteID: String?
}

@MainActor
struct TripCalculationHistoryActions {
    let close: @MainActor () -> Void
    let select: @MainActor (String) -> Void
    let requestDelete: @MainActor (String) -> Void
    let cancelDelete: @MainActor () -> Void
    let confirmDelete: @MainActor () -> Void
    let retryPending: @MainActor () -> Void

    init(
        close: @escaping @MainActor () -> Void = {},
        select: @escaping @MainActor (String) -> Void = { _ in },
        requestDelete: @escaping @MainActor (String) -> Void = { _ in },
        cancelDelete: @escaping @MainActor () -> Void = {},
        confirmDelete: @escaping @MainActor () -> Void = {},
        retryPending: @escaping @MainActor () -> Void = {}
    ) {
        self.close = close
        self.select = select
        self.requestDelete = requestDelete
        self.cancelDelete = cancelDelete
        self.confirmDelete = confirmDelete
        self.retryPending = retryPending
    }
}

@MainActor
final class TripCalculationHistoryCoordinator: ObservableObject {
    @Published private(set) var viewState = TripCalculationHistoryViewState()
    private(set) var selectedReport: OutdoorStationScenarioReport?
    private(set) var isInteractionLocked = false

    private enum PendingOperation: Equatable {
        case save(SaveTripCalculationCommand)
        case delete(DeleteTripCalculationCommand)
    }

    private let codec: OutdoorStationScenarioArchiveCodec
    private let now: @MainActor () -> Date
    private var generation: UInt64 = 0
    private var tripID: String?
    private var store: (any TripStore)?
    private var snapshot: TripCalculationHistorySnapshot?
    private var pending: PendingOperation?
    private var selectionGeneration: UInt64 = 0
    private var mutationAttemptGeneration: UInt64 = 0
    private var deleteConfirmationGeneration: UInt64 = 0
    private var deleteConfirmationToken: UInt64?

    var actionContextGeneration: UInt64 { generation }

    init(
        codec: OutdoorStationScenarioArchiveCodec = OutdoorStationScenarioArchiveCodec(),
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.codec = codec
        self.now = now
    }

    var actions: TripCalculationHistoryActions {
        let expectedGeneration = generation
        let expectedTripID = tripID
        let expectedConfirmationID = viewState.confirmDeleteID
        let expectedConfirmationToken = deleteConfirmationToken
        let expectedPending = pending
        return TripCalculationHistoryActions(
            close: { [weak self] in
                self?.close(generation: expectedGeneration, tripID: expectedTripID)
            },
            select: { [weak self] inputID in
                self?.enqueue {
                    await $0.select(
                        inputID: inputID,
                        generation: expectedGeneration,
                        tripID: expectedTripID
                    )
                }
            },
            requestDelete: { [weak self] inputID in
                self?.requestDelete(
                    inputID: inputID,
                    generation: expectedGeneration,
                    tripID: expectedTripID
                )
            },
            cancelDelete: { [weak self] in
                self?.cancelDelete(
                    inputID: expectedConfirmationID,
                    confirmationToken: expectedConfirmationToken,
                    generation: expectedGeneration,
                    tripID: expectedTripID
                )
            },
            confirmDelete: { [weak self] in
                self?.enqueue {
                    await $0.confirmDelete(
                        inputID: expectedConfirmationID,
                        confirmationToken: expectedConfirmationToken,
                        generation: expectedGeneration,
                        tripID: expectedTripID
                    )
                }
            },
            retryPending: { [weak self] in
                self?.enqueue {
                    await $0.retryPending(
                        operation: expectedPending,
                        generation: expectedGeneration,
                        tripID: expectedTripID
                    )
                }
            }
        )
    }

    @discardableResult
    func open(tripID: String, store: any TripStore) async -> UInt64? {
        guard !isInteractionLocked else { return nil }
        generation &+= 1
        let expectedGeneration = generation
        invalidateDeleteConfirmation()
        self.tripID = tripID
        self.store = store
        snapshot = nil
        selectedReport = nil
        selectionGeneration &+= 1
        viewState = TripCalculationHistoryViewState(
            isPresented: true,
            status: .loading
        )
        await reload(generation: expectedGeneration, tripID: tripID, store: store)
        return isCurrent(generation: expectedGeneration, tripID: tripID)
            ? expectedGeneration
            : nil
    }

    func save(
        _ report: OutdoorStationScenarioReport,
        tripID: String,
        store: any TripStore
    ) async {
        guard !isInteractionLocked else { return }
        let expectedGeneration: UInt64
        if self.tripID != tripID || self.store == nil || snapshot == nil {
            guard let openedGeneration = await open(tripID: tripID, store: store) else { return }
            expectedGeneration = openedGeneration
        } else {
            expectedGeneration = generation
        }
        guard let snapshot,
              isCurrent(generation: expectedGeneration, tripID: tripID),
              viewState.status == .ready else { return }
        isInteractionLocked = true
        viewState.status = .pending
        viewState.message = "계산 결과의 저장 조건을 확인하고 있습니다."
        do {
            var existingArchive: Data?
            if snapshot.histories.contains(where: { $0.inputId == report.inputId }) {
                guard let existing = try await store.fetchTripCalculation(
                    tripId: tripID,
                    inputId: report.inputId
                ) else {
                    throw TripStoreError.conflictingCalculationHistory(report.inputId)
                }
                let existingReport = try codec.decode(existing.archive, header: existing.header)
                guard try codec.semanticallyMatches(existingReport, report) else {
                    throw TripStoreError.conflictingCalculationHistory(report.inputId)
                }
                existingArchive = existing.archive
            }
            let command = try codec.makeSaveCommand(
                report: report,
                history: snapshot,
                createdAt: now(),
                existingArchive: existingArchive
            )
            guard isCurrent(generation: expectedGeneration, tripID: tripID) else { return }
            pending = .save(command)
            publishPending("계산 결과 저장을 확인하고 있습니다.")
            mutationAttemptGeneration &+= 1
            let attempt = mutationAttemptGeneration
            await executeSave(
                command,
                generation: expectedGeneration,
                attempt: attempt,
                store: store
            )
        } catch {
            guard isCurrent(generation: expectedGeneration, tripID: tripID) else { return }
            pending = nil
            isInteractionLocked = false
            viewState.status = .failure
            viewState.message = userMessage(error)
        }
    }

    func reportForReuse(inputID: String, tripID: String) async -> OutdoorStationScenarioReport? {
        guard !isInteractionLocked,
              isCurrent(generation: generation, tripID: tripID),
              store != nil else { return nil }
        if viewState.detail?.id == inputID, let selectedReport { return selectedReport }
        await select(inputID: inputID, generation: generation, tripID: tripID)
        return viewState.detail?.id == inputID ? selectedReport : nil
    }

    func showReuseRequiresCurrentReference() {
        guard !isInteractionLocked, viewState.isPresented else { return }
        viewState.message = "현재 이동 리포트와 실외 관측 참고를 다시 조회한 뒤 이전 입력을 불러와 주세요."
    }

    func invalidate() {
        guard !isInteractionLocked else { return }
        generation &+= 1
        selectionGeneration &+= 1
        invalidateDeleteConfirmation()
        tripID = nil
        store = nil
        snapshot = nil
        selectedReport = nil
        isInteractionLocked = false
        viewState = TripCalculationHistoryViewState()
    }

    private func reload(generation: UInt64, tripID: String, store: any TripStore) async {
        do {
            guard let loaded = try await store.fetchTripCalculationHistory(tripId: tripID) else {
                throw TripStoreError.tripNotFound(tripID)
            }
            guard isCurrent(generation: generation, tripID: tripID) else { return }
            snapshot = loaded
            selectedReport = nil
            viewState = TripCalculationHistoryViewState(
                isPresented: true,
                status: .ready,
                items: loaded.histories.map { Self.item($0, current: loaded) },
                message: loaded.histories.isEmpty ? "저장한 계산 결과가 없습니다." : nil
            )
        } catch {
            guard isCurrent(generation: generation, tripID: tripID) else { return }
            snapshot = nil
            selectedReport = nil
            viewState = TripCalculationHistoryViewState(
                isPresented: true,
                status: .failure,
                message: userMessage(error)
            )
        }
    }

    private func select(inputID: String, generation: UInt64, tripID: String?) async {
        guard !isInteractionLocked,
              let tripID,
              isCurrent(generation: generation, tripID: tripID),
              let store,
              snapshot?.histories.contains(where: { $0.inputId == inputID }) == true else { return }
        invalidateDeleteConfirmation()
        selectionGeneration &+= 1
        let expectedSelectionGeneration = selectionGeneration
        selectedReport = nil
        viewState.detail = nil
        do {
            guard let record = try await store.fetchTripCalculation(
                tripId: tripID,
                inputId: inputID
            ) else {
                throw TripStoreError.conflictingCalculationHistory(inputID)
            }
            guard !isInteractionLocked,
                  isCurrent(generation: generation, tripID: tripID),
                  selectionGeneration == expectedSelectionGeneration else { return }
            do {
                let report = try codec.decode(record.archive, header: record.header)
                selectedReport = report
                viewState.detail = Self.detail(
                    header: record.header,
                    report: report,
                    current: snapshot
                )
                viewState.message = nil
            } catch {
                selectedReport = nil
                viewState.detail = Self.unreadableDetail(
                    record.header,
                    current: snapshot
                )
            }
        } catch {
            guard !isInteractionLocked,
                  isCurrent(generation: generation, tripID: tripID),
                  selectionGeneration == expectedSelectionGeneration else { return }
            selectedReport = nil
            if let header = snapshot?.histories.first(where: { $0.inputId == inputID }) {
                viewState.detail = Self.unreadableDetail(header, current: snapshot)
            } else {
                viewState.detail = nil
            }
            viewState.message = userMessage(error)
        }
    }

    private func requestDelete(inputID: String, generation: UInt64, tripID: String?) {
        guard !isInteractionLocked,
              let tripID,
              isCurrent(generation: generation, tripID: tripID),
              snapshot?.histories.contains(where: { $0.inputId == inputID }) == true else { return }
        deleteConfirmationGeneration &+= 1
        deleteConfirmationToken = deleteConfirmationGeneration
        viewState.confirmDeleteID = inputID
    }

    private func cancelDelete(
        inputID: String?,
        confirmationToken: UInt64?,
        generation: UInt64,
        tripID: String?
    ) {
        guard !isInteractionLocked,
              let tripID,
              let confirmationToken,
              isCurrent(generation: generation, tripID: tripID),
              viewState.confirmDeleteID == inputID,
              deleteConfirmationToken == confirmationToken else { return }
        invalidateDeleteConfirmation()
    }

    private func confirmDelete(
        inputID: String?,
        confirmationToken: UInt64?,
        generation: UInt64,
        tripID: String?
    ) async {
        guard !isInteractionLocked,
              let tripID,
              isCurrent(generation: generation, tripID: tripID),
              let snapshot,
              let store,
              let inputID,
              let confirmationToken,
              viewState.confirmDeleteID == inputID,
              deleteConfirmationToken == confirmationToken else { return }
        let command = DeleteTripCalculationCommand(
            tripId: tripID,
            inputId: inputID,
            expectedGeneration: snapshot.context.generation,
            expectedDeletionEpoch: snapshot.context.deletionEpoch
        )
        pending = .delete(command)
        invalidateDeleteConfirmation()
        publishPending("계산 이력 삭제를 확인하고 있습니다.")
        mutationAttemptGeneration &+= 1
        let attempt = mutationAttemptGeneration
        await executeDelete(command, generation: generation, attempt: attempt, store: store)
    }

    private func retryPending(
        operation: PendingOperation?,
        generation: UInt64,
        tripID: String?
    ) async {
        guard let tripID,
              isCurrent(generation: generation, tripID: tripID),
              let store,
              let operation,
              pending == operation else { return }
        mutationAttemptGeneration &+= 1
        let attempt = mutationAttemptGeneration
        switch operation {
        case let .save(command):
            await executeSave(command, generation: generation, attempt: attempt, store: store)
        case let .delete(command):
            await executeDelete(command, generation: generation, attempt: attempt, store: store)
        }
    }

    private func executeSave(
        _ command: SaveTripCalculationCommand,
        generation: UInt64,
        attempt: UInt64,
        store: any TripStore
    ) async {
        do {
            let record = try await store.saveTripCalculation(command)
            guard isCurrent(generation: generation, tripID: command.tripId),
                  mutationAttemptGeneration == attempt,
                  pending == .save(command) else { return }
            guard let loaded = try await store.fetchTripCalculationHistory(tripId: command.tripId) else {
                throw TripStoreError.tripNotFound(command.tripId)
            }
            guard isCurrent(generation: generation, tripID: command.tripId),
                  mutationAttemptGeneration == attempt,
                  pending == .save(command) else { return }
            let report = try codec.decode(record.archive, header: record.header)
            pending = nil
            isInteractionLocked = false
            snapshot = loaded
            selectedReport = report
            viewState = TripCalculationHistoryViewState(
                isPresented: true,
                status: .ready,
                items: loaded.histories.map { Self.item($0, current: loaded) },
                detail: Self.detail(header: record.header, report: report, current: loaded),
                message: "계산 결과를 저장했습니다."
            )
        } catch {
            handleMutationFailure(
                error,
                generation: generation,
                attempt: attempt,
                operation: .save(command)
            )
        }
    }

    private func executeDelete(
        _ command: DeleteTripCalculationCommand,
        generation: UInt64,
        attempt: UInt64,
        store: any TripStore
    ) async {
        do {
            _ = try await store.deleteTripCalculation(command)
            guard isCurrent(generation: generation, tripID: command.tripId),
                  mutationAttemptGeneration == attempt,
                  pending == .delete(command) else { return }
            guard let loaded = try await store.fetchTripCalculationHistory(tripId: command.tripId) else {
                throw TripStoreError.tripNotFound(command.tripId)
            }
            guard isCurrent(generation: generation, tripID: command.tripId),
                  mutationAttemptGeneration == attempt,
                  pending == .delete(command) else { return }
            pending = nil
            isInteractionLocked = false
            snapshot = loaded
            selectedReport = nil
            viewState = TripCalculationHistoryViewState(
                isPresented: true,
                status: .ready,
                items: loaded.histories.map { Self.item($0, current: loaded) },
                message: loaded.histories.isEmpty
                    ? "저장한 계산 결과가 없습니다."
                    : "계산 이력을 삭제했습니다."
            )
        } catch {
            handleMutationFailure(
                error,
                generation: generation,
                attempt: attempt,
                operation: .delete(command)
            )
        }
    }

    private func handleMutationFailure(
        _ error: Error,
        generation: UInt64,
        attempt: UInt64,
        operation: PendingOperation
    ) {
        guard self.generation == generation,
              mutationAttemptGeneration == attempt,
              pending == operation else { return }
        if Self.isUncertain(error) {
            publishPending("저장 확인이 필요합니다. 같은 요청으로 다시 확인해 주세요.")
        } else {
            pending = nil
            isInteractionLocked = false
            viewState.status = .failure
            viewState.message = "저장 상태가 변경되었습니다. 계산 이력을 다시 열어 확인해 주세요."
        }
    }

    private func publishPending(_ message: String) {
        isInteractionLocked = true
        viewState.status = .pending
        viewState.message = message
        invalidateDeleteConfirmation()
    }

    private func invalidateDeleteConfirmation() {
        deleteConfirmationGeneration &+= 1
        deleteConfirmationToken = nil
        viewState.confirmDeleteID = nil
    }

    private func close(generation: UInt64, tripID: String?) {
        guard !isInteractionLocked,
              let tripID,
              isCurrent(generation: generation, tripID: tripID) else { return }
        invalidate()
    }

    private func isCurrent(generation: UInt64, tripID: String) -> Bool {
        self.generation == generation && self.tripID == tripID && viewState.isPresented
    }

    private func enqueue(_ operation: @escaping @MainActor (TripCalculationHistoryCoordinator) async -> Void) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await operation(self)
        }
    }
}

private extension TripCalculationHistoryCoordinator {
    static func item(
        _ header: TripCalculationHistoryHeader,
        current snapshot: TripCalculationHistorySnapshot
    ) -> TripCalculationHistoryItem {
        TripCalculationHistoryItem(
            id: header.inputId,
            savedAtText: dateText(header.createdAt, timeZoneID: header.timeZone),
            revisionText: revisionText(header, current: snapshot),
            sourceText: header.isSynthetic ? "합성 시험 입력" : "AirKorea 관측소 자료"
        )
    }

    static func detail(
        header: TripCalculationHistoryHeader,
        report: OutdoorStationScenarioReport,
        current snapshot: TripCalculationHistorySnapshot?
    ) -> TripCalculationHistoryDetailItem {
        TripCalculationHistoryDetailItem(
            id: header.inputId,
            savedAtText: dateText(header.createdAt, timeZoneID: header.timeZone),
            revisionText: snapshot.map { revisionText(header, current: $0) }
                ?? "저장 당시 계산",
            stationText: "참고 측정소: \(report.station.name)",
            inputText: "연령 \(ageText(report.ageYears)) · \(intensityText(report.intensity))",
            assumptionText: "저장 당시 사용자가 측정소 적용, Asia/Seoul 1시간 종료시각, EPA 집단 평균 사용을 확인했습니다.",
            result: TripOutdoorStationScenarioCoordinator.presentation(for: report),
            unreadableMessage: nil
        )
    }

    static func unreadableDetail(
        _ header: TripCalculationHistoryHeader,
        current snapshot: TripCalculationHistorySnapshot?
    ) -> TripCalculationHistoryDetailItem {
        TripCalculationHistoryDetailItem(
            id: header.inputId,
            savedAtText: dateText(header.createdAt, timeZoneID: header.timeZone),
            revisionText: snapshot.map { revisionText(header, current: $0) }
                ?? "저장 당시 계산",
            stationText: "저장한 계산 결과",
            inputText: "입력 내용을 읽을 수 없습니다.",
            assumptionText: "지원하지 않는 형식이거나 저장 자료가 손상되었습니다.",
            result: nil,
            unreadableMessage: "이 계산 이력은 읽을 수 없습니다. 다른 계산 이력은 그대로 유지됩니다."
        )
    }

    static func revisionText(
        _ header: TripCalculationHistoryHeader,
        current snapshot: TripCalculationHistorySnapshot
    ) -> String {
        header.tripRevision == snapshot.trip.revision
            && header.segmentRevision == snapshot.segmentRevision
            ? "현재 구간으로 저장한 계산"
            : "구간 수정 전 계산"
    }

    static func dateText(_ date: Date, timeZoneID: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: timeZoneID) ?? TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy.MM.dd HH:mm:ss"
        return formatter.string(from: date)
    }

    static func ageText(_ age: Double) -> String {
        age.rounded() == age ? String(Int(age)) : String(age)
    }

    static func intensityText(_ intensity: EPAIntensityClass) -> String {
        switch intensity {
        case .sedentaryPassive: "안정·수동"
        case .light: "가벼운 강도"
        case .moderate: "중간 강도"
        case .high: "높은 강도"
        }
    }

    static func isUncertain(_ error: Error) -> Bool {
        guard let error = error as? TripStoreError else { return false }
        return switch error {
        case .databaseFailure, .databaseOpenFailed: true
        default: false
        }
    }

    func userMessage(_ error: Error) -> String {
        if let codecError = error as? OutdoorStationScenarioArchiveCodecError {
            switch codecError {
            case .archiveTooLarge: return "계산 결과가 저장 가능한 크기를 넘었습니다."
            default: return "저장한 계산 결과를 확인할 수 없습니다."
            }
        }
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription {
            return description
        }
        return "계산 이력을 확인할 수 없습니다."
    }
}
