import Foundation
import SwiftUI
import TripCore

@MainActor
final class TripRouteTemplateCoordinator: ObservableObject {
    @Published private(set) var isPresented = false
    @Published private(set) var viewState = TripRouteTemplateViewState()

    private struct EditorContext {
        let tripId: String
        let segmentRevision: Int
        let tripDuration: TimeInterval
        let storedSegmentCount: Int
        let canCreateFromStoredSegments: Bool
    }

    private enum Mode {
        case management
        case editor(EditorContext)

        var tripId: String? {
            switch self {
            case .management: nil
            case let .editor(context): context.tripId
            }
        }
    }

    private enum PendingOperation {
        case create(CreateTripRouteTemplateCommand)
        case delete(DeleteTripRouteTemplateCommand)
        case materialize(MaterializeTripRouteTemplateCommand)
    }

    private let now: @MainActor () -> Date
    private let makeUUID: @MainActor () -> UUID
    private var store: (any TripStore)?
    private var mode: Mode = .management
    private var summaries: [TripRouteTemplateSummary] = []
    private var templateName = ""
    private var selectedApply: TripRouteTemplateSummary?
    private var selectedDelete: TripRouteTemplateSummary?
    private var deleteConfirmationID: UInt64?
    private var pendingOperation: PendingOperation?
    private var applyResult: (@MainActor (MaterializedTripRouteTemplate) -> Bool)?
    private var errorMessage: String?
    private var isLoading = false
    private var generation: UInt64 = 0
    private var contextTripId: String?

    init(
        now: @escaping @MainActor () -> Date = Date.init,
        makeUUID: @escaping @MainActor () -> UUID = UUID.init
    ) {
        self.now = now
        self.makeUUID = makeUUID
    }

    var actions: TripRouteTemplateActions {
        TripRouteTemplateActions(
            close: { [weak self] in self?.close() },
            setTemplateName: { [weak self] in self?.setTemplateName($0) },
            create: { [weak self] in self?.beginCreate() },
            requestApply: { [weak self] in self?.requestApply(id: $0) },
            confirmApply: { [weak self] in self?.beginMaterialize() },
            cancelApply: { [weak self] in self?.cancelApply() },
            requestDelete: { [weak self] in self?.requestDelete(id: $0) },
            confirmDelete: { [weak self] confirmationID, templateID in
                self?.beginDelete(confirmationID: confirmationID, templateID: templateID)
            },
            cancelDelete: { [weak self] confirmationID, templateID in
                self?.cancelDelete(confirmationID: confirmationID, templateID: templateID)
            },
            retryPendingOperation: { [weak self] in self?.enqueuePendingOperation() },
            dismissError: { [weak self] in self?.dismissError() }
        )
    }

    func openManagement(store: any TripStore) async {
        await open(mode: .management, store: store, applyResult: nil)
    }

    func openForEditor(
        snapshot: TripSegmentSnapshot,
        canCreateFromStoredSegments: Bool,
        store: any TripStore,
        applyResult: @escaping @MainActor (MaterializedTripRouteTemplate) -> Bool
    ) async {
        await open(
            mode: .editor(
                EditorContext(
                    tripId: snapshot.tripId,
                    segmentRevision: snapshot.revision,
                    tripDuration: snapshot.totalDuration,
                    storedSegmentCount: snapshot.segments.count,
                    canCreateFromStoredSegments: canCreateFromStoredSegments
                )
            ),
            store: store,
            applyResult: applyResult
        )
    }

    private func open(
        mode: Mode,
        store: any TripStore,
        applyResult: (@MainActor (MaterializedTripRouteTemplate) -> Bool)?
    ) async {
        guard !isLoading, pendingOperation == nil else { return }
        generation &+= 1
        let requestGeneration = generation
        self.mode = mode
        contextTripId = mode.tripId
        self.store = store
        self.applyResult = applyResult
        summaries = []
        templateName = ""
        selectedApply = nil
        selectedDelete = nil
        deleteConfirmationID = nil
        errorMessage = nil
        isLoading = true
        isPresented = true
        publish()
        do {
            let loaded = try await store.fetchTripRouteTemplates()
            guard isCurrent(generation: requestGeneration, tripId: mode.tripId) else { return }
            summaries = loaded
            errorMessage = nil
        } catch {
            guard isCurrent(generation: requestGeneration, tripId: mode.tripId) else { return }
            errorMessage = userMessage(for: error)
        }
        guard isCurrent(generation: requestGeneration, tripId: mode.tripId) else { return }
        isLoading = false
        publish()
    }

    private func close() {
        guard !isLoading, pendingOperation == nil else { return }
        generation &+= 1
        contextTripId = nil
        mode = .management
        isPresented = false
        store = nil
        applyResult = nil
        summaries = []
        templateName = ""
        selectedApply = nil
        selectedDelete = nil
        deleteConfirmationID = nil
        errorMessage = nil
        publish()
    }

    func purgeForAllDeletion() {
        guard pendingOperation == nil, !isLoading else { return }
        generation &+= 1
        contextTripId = nil
        mode = .management
        isPresented = false
        store = nil
        applyResult = nil
        summaries = []
        templateName = ""
        selectedApply = nil
        selectedDelete = nil
        deleteConfirmationID = nil
        errorMessage = nil
        publish()
    }

    private func setTemplateName(_ value: String) {
        guard !isLoading, pendingOperation == nil else { return }
        templateName = value
        errorMessage = nil
        publish()
    }

    private func beginCreate() {
        guard !isLoading, pendingOperation == nil,
              case let .editor(context) = mode,
              context.canCreateFromStoredSegments,
              context.storedSegmentCount > 0,
              !templateName.isEmpty else { return }
        pendingOperation = .create(
            CreateTripRouteTemplateCommand(
                templateId: makeUUID().uuidString.lowercased(),
                operationId: makeUUID().uuidString.lowercased(),
                name: templateName,
                createdAt: now(),
                sourceTripId: context.tripId,
                expectedSourceSegmentRevision: context.segmentRevision
            )
        )
        enqueuePendingOperation()
    }

    private func requestApply(id: String) {
        guard !isLoading, pendingOperation == nil,
              case .editor = mode,
              let template = summaries.first(where: { $0.id == id }) else { return }
        generation &+= 1
        selectedApply = template
        selectedDelete = nil
        deleteConfirmationID = nil
        publish()
    }

    private func cancelApply() {
        guard !isLoading, pendingOperation == nil else { return }
        selectedApply = nil
        publish()
    }

    private func beginMaterialize() {
        guard !isLoading, pendingOperation == nil,
              let template = selectedApply,
              case let .editor(context) = mode else { return }
        selectedApply = nil
        pendingOperation = .materialize(
            MaterializeTripRouteTemplateCommand(
                templateId: template.id,
                targetTripId: context.tripId,
                expectedTargetSegmentRevision: context.segmentRevision,
                segmentIds: (0..<template.segmentCount).map { _ in
                    makeUUID().uuidString.lowercased()
                }
            )
        )
        enqueuePendingOperation()
    }

    private func requestDelete(id: String) {
        guard !isLoading, pendingOperation == nil,
              let template = summaries.first(where: { $0.id == id }) else { return }
        generation &+= 1
        selectedDelete = template
        deleteConfirmationID = generation
        selectedApply = nil
        publish()
    }

    private func cancelDelete(confirmationID: UInt64, templateID: String) {
        guard !isLoading,
              pendingOperation == nil,
              deleteConfirmationID == confirmationID,
              selectedDelete?.id == templateID else { return }
        generation &+= 1
        selectedDelete = nil
        deleteConfirmationID = nil
        publish()
    }

    private func beginDelete(confirmationID: UInt64, templateID: String) {
        guard !isLoading,
              pendingOperation == nil,
              deleteConfirmationID == confirmationID,
              let template = selectedDelete,
              template.id == templateID else { return }
        generation &+= 1
        selectedDelete = nil
        deleteConfirmationID = nil
        pendingOperation = .delete(
            DeleteTripRouteTemplateCommand(
                templateId: template.id,
                operationId: makeUUID().uuidString.lowercased(),
                deletedAt: now()
            )
        )
        enqueuePendingOperation()
    }

    private func enqueuePendingOperation() {
        guard !isLoading, pendingOperation != nil else { return }
        Task { [weak self] in await self?.executePendingOperation() }
    }

    private func executePendingOperation() async {
        guard !isLoading, let pendingOperation, let store else { return }
        let requestGeneration = generation
        let requestTripId = contextTripId
        isLoading = true
        errorMessage = nil
        publish()
        do {
            switch pendingOperation {
            case let .create(command):
                _ = try await store.createTripRouteTemplate(command)
                let loaded = try await store.fetchTripRouteTemplates()
                guard isCurrent(generation: requestGeneration, tripId: requestTripId) else { return }
                summaries = loaded
                templateName = ""
                self.pendingOperation = nil
            case let .delete(command):
                try await store.deleteTripRouteTemplate(command)
                let loaded = try await store.fetchTripRouteTemplates()
                guard isCurrent(generation: requestGeneration, tripId: requestTripId) else { return }
                summaries = loaded
                self.pendingOperation = nil
            case let .materialize(command):
                let materialized = try await store.materializeTripRouteTemplate(command)
                guard isCurrent(generation: requestGeneration, tripId: requestTripId) else { return }
                guard applyResult?(materialized) == true else {
                    self.pendingOperation = nil
                    errorMessage = "편집 화면 상태가 바뀌었습니다. 반복 경로를 다시 열어 주세요."
                    isLoading = false
                    publish()
                    return
                }
                self.pendingOperation = nil
                finishAfterApply()
                return
            }
            errorMessage = nil
        } catch {
            guard isCurrent(generation: requestGeneration, tripId: requestTripId) else { return }
            if isDefinitive(error) { self.pendingOperation = nil }
            errorMessage = userMessage(for: error)
        }
        guard isCurrent(generation: requestGeneration, tripId: requestTripId) else { return }
        isLoading = false
        publish()
    }

    private func finishAfterApply() {
        generation &+= 1
        contextTripId = nil
        mode = .management
        isLoading = false
        isPresented = false
        store = nil
        applyResult = nil
        summaries = []
        templateName = ""
        selectedApply = nil
        selectedDelete = nil
        deleteConfirmationID = nil
        errorMessage = nil
        publish()
    }

    private func dismissError() {
        guard !isLoading, pendingOperation == nil else { return }
        errorMessage = nil
        publish()
    }

    private func isCurrent(generation: UInt64, tripId: String?) -> Bool {
        isPresented && self.generation == generation && contextTripId == tripId
    }

    private func isDefinitive(_ error: Error) -> Bool {
        guard let error = error as? TripStoreError else { return false }
        switch error {
        case .databaseFailure, .databaseOpenFailed:
            return false
        default:
            return true
        }
    }

    private func publish() {
        let editorContext: EditorContext?
        if case let .editor(context) = mode { editorContext = context } else { editorContext = nil }
        let unavailableText: String?
        if let editorContext, editorContext.storedSegmentCount == 0 {
            unavailableText = "저장된 입력 구간이 하나 이상 있어야 등록할 수 있습니다."
        } else if let editorContext, !editorContext.canCreateFromStoredSegments {
            unavailableText = "편집 중인 변경을 먼저 저장하거나 버린 뒤 등록해 주세요."
        } else {
            unavailableText = nil
        }
        viewState = TripRouteTemplateViewState(
            isManagementOnly: editorContext == nil,
            templateName: templateName,
            templates: summaries.map(makeItem),
            targetDurationText: editorContext.map { duration($0.tripDuration) },
            canCreateFromStoredSegments: editorContext.map {
                $0.canCreateFromStoredSegments && $0.storedSegmentCount > 0
            } ?? false,
            createUnavailableText: unavailableText,
            pendingApply: selectedApply.map(makeItem),
            pendingDelete: selectedDelete.map(makeItem),
            pendingDeleteConfirmationID: deleteConfirmationID,
            isLoading: isLoading,
            isAwaitingExactRetry: pendingOperation != nil && !isLoading,
            retryButtonText: retryButtonText,
            errorMessage: errorMessage
        )
    }

    private func makeItem(_ summary: TripRouteTemplateSummary) -> TripRouteTemplateItem {
        TripRouteTemplateItem(
            id: summary.id,
            name: summary.name,
            sourceDurationText: duration(summary.sourceDuration),
            segmentCountText: "입력 구간 \(summary.segmentCount)개",
            createdAtText: Self.dateTimeFormatter.string(from: summary.createdAt)
        )
    }

    private var retryButtonText: String {
        switch pendingOperation {
        case .create: "저장 다시 확인"
        case .delete: "삭제 다시 확인"
        case .materialize: "불러오기 다시 시도"
        case nil: "다시 시도"
        }
    }

    private func duration(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval.rounded(.down)))
        let hours = seconds / 3_600
        let minutes = seconds % 3_600 / 60
        let remainder = seconds % 60
        if hours > 0 { return "\(hours)시간 \(minutes)분 \(remainder)초" }
        return "\(minutes)분 \(remainder)초"
    }

    private func userMessage(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: SQLiteTripStore.supportedTimeZone)
        formatter.dateFormat = "yyyy.MM.dd HH:mm:ss"
        return formatter
    }()
}
