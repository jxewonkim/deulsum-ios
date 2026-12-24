import Foundation
import SwiftUI
import TripCore

@MainActor
final class TripRecordingCoordinator: ObservableObject {
    @Published private(set) var viewState = TripRecordingViewState(isLoading: true)
    let segmentEditor: TripSegmentEditorCoordinator
    let routeTemplates: TripRouteTemplateCoordinator
    let exposureReport: TripExposureReportCoordinator
    let publicObservationReference: TripPublicObservationReferenceCoordinator
    let outdoorStationScenario: TripOutdoorStationScenarioCoordinator
    let calculationHistory: TripCalculationHistoryCoordinator
    let dailyReport: TripDailyReportCoordinator

    private struct Session {
        let tripId: String
        let token: UUID
    }

    private struct PendingCompletion {
        let tripId: String
        let at: Date
        let eventId: String
    }

    private struct PendingGapClosure {
        let tripId: String
        let event: SessionEventInput
        let committedAt: Date
    }

    private struct PendingInterruption {
        let tripId: String
        let at: Date
        let eventId: String
        let reason: SessionEventReason
    }

    private enum PendingDeletionReconciliation: Equatable {
        case trip(command: DeleteTripCommand, wasActive: Bool)
        case all
    }

    private struct TripDeletionConfirmation: Equatable {
        let token: UInt64
        let command: DeleteTripCommand
    }

    private var store: (any TripStore)?
    private let reopenStore: @MainActor () -> Result<any TripStore, Error>
    private let locationRecorder: any LocationRecording
    private let captureOrigin: CaptureOrigin
    private let now: @MainActor () -> Date
    private let makeUUID: @MainActor () -> UUID
    private let shouldSeedSegmentFixture: Bool
    private let shouldSeedRouteTemplateFixture: Bool
    private let shouldSeedOutdoorScenarioFixture: Bool
    private let shouldSeedDailyReportFixture: Bool
    private var startupError: Error?

    private var tripDetails: [TripDetails] = []
    private var tripDeletionCommands: [Data: DeleteTripCommand] = [:]
    private var selectedTripId: String?
    private var session: Session?
    private var pausedAt: Date?
    private var collectionStoppedTripId: String?
    private var pendingCompletion: PendingCompletion?
    private var pendingGapClosure: PendingGapClosure?
    private var pendingInterruption: PendingInterruption?
    private var pendingDeletionReconciliation: PendingDeletionReconciliation?
    private var gpsStatusText = "위치 상태를 확인하고 있습니다."
    private var errorMessage: String?
    private var isLoading = true
    private var tripDeletionConfirmation: TripDeletionConfirmation?
    private var deleteAllConfirmationID: UInt64?
    private var didLoad = false
    private var isLoadInFlight = false
    private var publicReferenceLinkGeneration: UInt64 = 0
    private var dailyReportLinkGeneration: UInt64 = 0
    private var destructiveActionGeneration: UInt64 = 0
    private var displayTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?

    init(
        store: Result<any TripStore, Error>,
        reopenStore: (@MainActor () -> Result<any TripStore, Error>)? = nil,
        locationRecorder: any LocationRecording,
        captureOrigin: CaptureOrigin,
        shouldSeedSegmentFixture: Bool = false,
        shouldSeedRouteTemplateFixture: Bool = false,
        shouldSeedOutdoorScenarioFixture: Bool = false,
        shouldSeedDailyReportFixture: Bool = false,
        publicObservationReference: TripPublicObservationReferenceCoordinator = TripPublicObservationReferenceCoordinator(),
        now: @escaping @MainActor () -> Date = Date.init,
        makeUUID: @escaping @MainActor () -> UUID = UUID.init
    ) {
        switch store {
        case let .success(value):
            self.store = value
            startupError = nil
        case let .failure(error):
            self.store = nil
            startupError = error
        }
        self.locationRecorder = locationRecorder
        self.reopenStore = reopenStore ?? { store }
        self.captureOrigin = captureOrigin
        self.shouldSeedSegmentFixture = shouldSeedSegmentFixture
        self.shouldSeedRouteTemplateFixture = shouldSeedRouteTemplateFixture
        self.shouldSeedOutdoorScenarioFixture = shouldSeedOutdoorScenarioFixture
        self.shouldSeedDailyReportFixture = shouldSeedDailyReportFixture
        self.publicObservationReference = publicObservationReference
        let calculationHistory = TripCalculationHistoryCoordinator(now: now)
        self.calculationHistory = calculationHistory
        dailyReport = TripDailyReportCoordinator(
            now: now,
            interactionAllowed: { [weak calculationHistory] in
                calculationHistory?.isInteractionLocked == false
            }
        )
        outdoorStationScenario = TripOutdoorStationScenarioCoordinator(
            mutationAllowed: { [weak calculationHistory] in
                calculationHistory?.isInteractionLocked == false
            }
        )
        self.now = now
        self.makeUUID = makeUUID
        let routeTemplates = TripRouteTemplateCoordinator(now: now, makeUUID: makeUUID)
        self.routeTemplates = routeTemplates
        exposureReport = TripExposureReportCoordinator()
        segmentEditor = TripSegmentEditorCoordinator(
            routeTemplates: routeTemplates,
            now: now,
            makeUUID: makeUUID
        )

        locationRecorder.onLocations = { [weak self] token, locations in
            self?.enqueueLocations(locations, token: token)
        }
        locationRecorder.onSignal = { [weak self] token, signal in
            self?.enqueueSignal(signal, token: token)
        }
    }

    deinit {
        displayTask?.cancel()
        heartbeatTask?.cancel()
    }

    var actions: TripRecordingActions {
        let expectedLinkGeneration = publicReferenceLinkGeneration
        let expectedTripID = selectedTripId
        let expectedScenarioInputID = outdoorStationScenario.acceptedReport?.inputId
        let expectedHistoryGeneration = calculationHistory.actionContextGeneration
        let expectedDailyReportGeneration = dailyReportLinkGeneration
        let expectedDestructiveGeneration = destructiveActionGeneration
        let expectedSelectedTripID = selectedTripId
        let expectedDeleteCommand = expectedSelectedTripID.flatMap {
            tripDeletionCommands[Data($0.utf8)]
        }
        let expectedTripDeletionConfirmation = tripDeletionConfirmation
        return TripRecordingActions(
            startGPS: { [weak self] in self?.enqueue { await $0.start(wantsGPS: true) } },
            startManual: { [weak self] in self?.enqueue { await $0.start(wantsGPS: false) } },
            end: { [weak self] in self?.enqueue { await $0.endActiveTrip() } },
            resumeGPS: { [weak self] in self?.enqueue { await $0.resume(wantsGPS: true) } },
            resumeManual: { [weak self] in self?.enqueue { await $0.resume(wantsGPS: false) } },
            selectTrip: { [weak self] id in self?.selectTrip(id) },
            closeDetail: { [weak self] in self?.closeDetail() },
            openReport: { [weak self] id in
                self?.enqueue { await $0.openExposureReport(tripId: id) }
            },
            retryReport: { [weak self] in
                self?.enqueue { await $0.retryExposureReport() }
            },
            loadPublicReference: { [weak self] id in
                self?.enqueue { await $0.loadPublicObservationReference(tripId: id) }
            },
            retryPublicReference: { [weak self] in
                self?.enqueue { await $0.retryPublicObservationReference() }
            },
            openDailyReport: { [weak self] in
                self?.openDailyReport(expectedLinkGeneration: expectedDailyReportGeneration)
            },
            openCalculationHistory: { [weak self] id in
                self?.enqueue {
                    await $0.openCalculationHistory(
                        tripId: id,
                        expectedLinkGeneration: expectedLinkGeneration,
                        expectedTripID: expectedTripID,
                        expectedHistoryGeneration: expectedHistoryGeneration
                    )
                }
            },
            saveOutdoorScenario: { [weak self] id in
                self?.enqueue {
                    await $0.saveOutdoorScenario(
                        tripId: id,
                        expectedLinkGeneration: expectedLinkGeneration,
                        expectedTripID: expectedTripID,
                        expectedInputID: expectedScenarioInputID,
                        expectedHistoryGeneration: expectedHistoryGeneration
                    )
                }
            },
            reuseCalculationHistory: { [weak self] inputID in
                self?.enqueue {
                    await $0.reuseCalculationHistory(
                        inputID: inputID,
                        expectedLinkGeneration: expectedLinkGeneration,
                        expectedTripID: expectedTripID,
                        expectedHistoryGeneration: expectedHistoryGeneration
                    )
                }
            },
            openSegments: { [weak self] id in
                self?.enqueue { await $0.openSegmentEditor(tripId: id) }
            },
            openRouteTemplates: { [weak self] in
                self?.enqueue { await $0.openRouteTemplateManagement() }
            },
            requestDeleteTrip: { [weak self] id in
                self?.requestTripDeletion(
                    id: id,
                    expectedGeneration: expectedDestructiveGeneration,
                    expectedSelectedTripID: expectedSelectedTripID,
                    expectedCommand: expectedDeleteCommand
                )
            },
            cancelDeleteTrip: { [weak self] in
                self?.cancelTripDeletion(expectedTripDeletionConfirmation)
            },
            confirmDeleteTrip: { [weak self] in
                self?.confirmTripDeletion(expectedTripDeletionConfirmation)
            },
            requestDeleteAll: { [weak self] in
                self?.requestDeleteAll(expectedGeneration: expectedDestructiveGeneration)
            },
            cancelDeleteAll: { [weak self] in
                self?.cancelDeleteAll(confirmationID: $0)
            },
            confirmDeleteAll: { [weak self] in
                self?.confirmDeleteAll(confirmationID: $0)
            },
            dismissError: { [weak self] in self?.enqueue { await $0.dismissErrorAndRetryIfNeeded() } }
        )
    }

    private func openSegmentEditor(tripId: String) async {
        guard !isLoading,
              !calculationHistory.isInteractionLocked,
              selectedTripId == tripId else { return }
        destructiveActionGeneration &+= 1
        tripDeletionConfirmation = nil
        dailyReport.invalidateForParentChange()
        invalidateReportContext()
        guard let store else {
            errorMessage = userMessage(for: startupError)
            publish()
            return
        }
        selectedTripId = nil
        publish()
        await segmentEditor.open(tripId: tripId, store: store)
    }

    private func openRouteTemplateManagement() async {
        guard let store else {
            errorMessage = userMessage(for: startupError)
            publish()
            return
        }
        await routeTemplates.openManagement(store: store)
    }

    func load() async {
        guard !didLoad, !isLoadInFlight else { return }
        isLoadInFlight = true
        defer { isLoadInFlight = false }
        guard let store else {
            didLoad = false
            isLoading = false
            errorMessage = userMessage(for: startupError)
            gpsStatusText = "기록 저장소를 사용할 수 없습니다."
            publish()
            return
        }

        isLoading = true
        publish()
        do {
#if DEBUG
            if shouldSeedSegmentFixture {
                try await UITestSegmentFixture.seed(in: store)
            }
            if shouldSeedRouteTemplateFixture {
                try await UITestSegmentFixture.seedRouteTarget(in: store)
            }
            if shouldSeedOutdoorScenarioFixture {
                try await UITestSegmentFixture.seedOutdoorScenario(in: store)
            }
            if shouldSeedDailyReportFixture {
                try await UITestSegmentFixture.seedDailyReport(in: store, now: now())
            }
#endif
            try await resolvePendingCommands(using: store)
            if session == nil,
               collectionStoppedTripId == nil,
               let active = try await store.fetchActiveTrip(),
               active.state == .recording {
                _ = try await store.recoverRecordingTrip(
                    at: now(),
                    eventId: "recovery-\(active.id)-\(active.revision)"
                )
            }
            try await reloadFromStore()
            if activeTrip?.state == .interrupted {
                gpsStatusText = "이전 기록이 중단되었습니다. 이어 기록하거나 종료해 주세요."
            } else {
                gpsStatusText = idleLocationStatus
            }
            errorMessage = nil
            didLoad = true
        } catch {
            dailyReport.invalidateForParentChange()
            didLoad = false
            errorMessage = userMessage(for: error)
            gpsStatusText = "저장된 기록을 확인할 수 없습니다."
        }
        isLoading = false
        syncDisplayTask()
        publish()
    }

    func retryStoreAccess() async {
        if let pendingDeletionReconciliation, let store {
            await reconcileDeletion(pendingDeletionReconciliation, using: store)
            return
        }
        guard store == nil || !didLoad || pendingGapClosure != nil || pendingInterruption != nil else {
            return
        }
        if pendingGapClosure != nil || pendingInterruption != nil {
            didLoad = false
        }
        if store == nil {
            dailyReport.invalidateForParentChange()
            switch reopenStore() {
            case let .success(reopened):
                store = reopened
                dailyReport.replaceStore(reopened)
                startupError = nil
            case let .failure(error):
                dailyReport.replaceStore(nil)
                startupError = error
                didLoad = false
                errorMessage = userMessage(for: error)
                gpsStatusText = "기록 저장소를 사용할 수 없습니다."
                isLoading = false
                publish()
                return
            }
        }
        await load()
    }

    private func reconcileDeletion(
        _ pending: PendingDeletionReconciliation,
        using store: any TripStore
    ) async {
        isLoading = true
        publish()
        do {
            switch pending {
            case let .trip(command, wasActive):
                let current = try await store.fetchTripDeletionCommand(id: command.tripId)
                if current == nil || current != command {
                    if wasActive {
                        pausedAt = nil
                        pendingGapClosure = nil
                        pendingInterruption = nil
                        pendingCompletion = nil
                        collectionStoppedTripId = nil
                    }
                    if selectedTripId == command.tripId { selectedTripId = nil }
                }
            case .all:
                _ = try await store.storageCounts()
            }
            try await reloadFromStore()
            pendingDeletionReconciliation = nil
            errorMessage = nil
            gpsStatusText = activeTrip?.state == .interrupted
                ? "삭제를 확인하지 못해 기록을 중단했습니다. 이어 기록하거나 종료해 주세요."
                : idleLocationStatus
            didLoad = true
            isLoading = false
        } catch {
            errorMessage = userMessage(for: error)
            gpsStatusText = "삭제 결과를 확인할 수 없습니다. 잠금 해제 후 다시 확인해 주세요."
            isLoading = true
        }
        syncDisplayTask()
        publish()
    }

    func start(wantsGPS: Bool) async {
        guard let store else {
            showUnavailableStore()
            return
        }
        guard await prepareForOperation(using: store) else { return }
        guard activeTrip == nil, !isLoading else { return }

        isLoading = true
        errorMessage = nil
        publish()
        let startedAt = now()
        let tripId = "trip-\(makeUUID().uuidString.lowercased())"
        let token = makeUUID()
        let authorization = locationRecorder.authorization
        let initialMode: RecordingMode = wantsGPS && authorization == .authorized ? .gps : .manual

        do {
            _ = try await store.startTrip(
                StartTripCommand(
                    id: tripId,
                    startedAt: startedAt,
                    recordingMode: initialMode,
                    captureOrigin: captureOrigin,
                    eventId: "start-\(tripId)"
                )
            )
            collectionStoppedTripId = nil
            session = Session(tripId: tripId, token: token)
            startHeartbeat(for: session)
            if wantsGPS {
                locationRecorder.prepare(sessionToken: token)
                try await beginRequestedLocation(
                    tripId: tripId,
                    token: token,
                    authorization: authorization
                )
            } else {
                gpsStatusText = "수동 기록 중입니다. 위치 표본은 수집하지 않습니다."
            }
            try await reloadFromStore()
        } catch {
            stopCollection()
            await handleStoppedFailure(
                error,
                tripId: tripId,
                store: store,
                reason: .storageFailure
            )
            errorMessage = userMessage(for: error)
            gpsStatusText = "기록 저장 오류로 위치 수집을 중지했습니다."
            try? await reloadFromStore()
        }
        isLoading = false
        syncDisplayTask()
        publish()
    }

    func resume(wantsGPS: Bool) async {
        guard let store else {
            showUnavailableStore()
            return
        }
        guard await prepareForOperation(using: store) else { return }
        guard let active = activeTrip, !isLoading else { return }
        let canResumePersistedInterruption = active.state == .interrupted
        let canResumeStoppedRecording = active.state == .recording
            && collectionStoppedTripId == active.id
        guard canResumePersistedInterruption || canResumeStoppedRecording else { return }

        isLoading = true
        errorMessage = nil
        publish()
        let resumedAt = now()
        let token = makeUUID()
        do {
            if canResumeStoppedRecording {
                try await closePausedGap(
                    tripId: active.id,
                    at: resumedAt,
                    kind: .interruption,
                    reason: .osPaused,
                    using: store
                )
                pendingInterruption = PendingInterruption(
                    tripId: active.id,
                    at: resumedAt,
                    eventId: "stopped-interrupt-\(makeUUID().uuidString.lowercased())",
                    reason: .awaitingUserResume
                )
                try await resolvePendingCommands(using: store)
            }
            _ = try await store.resumeInterruptedTrip(
                tripId: active.id,
                at: resumedAt,
                eventId: "resume-\(makeUUID().uuidString.lowercased())"
            )
            collectionStoppedTripId = nil
            pausedAt = nil
            session = Session(tripId: active.id, token: token)
            startHeartbeat(for: session)
            if wantsGPS {
                locationRecorder.prepare(sessionToken: token)
                try await beginRequestedLocation(
                    tripId: active.id,
                    token: token,
                    authorization: locationRecorder.authorization
                )
            } else {
                try await switchToManual(tripId: active.id, reason: .userResumed)
                gpsStatusText = "수동 기록을 이어가고 있습니다. 위치 표본은 수집하지 않습니다."
            }
            try await reloadFromStore()
        } catch {
            stopCollection()
            await handleStoppedFailure(
                error,
                tripId: active.id,
                store: store,
                reason: .storageFailure
            )
            errorMessage = userMessage(for: error)
            gpsStatusText = "기록 저장 오류로 위치 수집을 중지했습니다."
            try? await reloadFromStore()
        }
        isLoading = false
        syncDisplayTask()
        publish()
    }

    func endActiveTrip() async {
        guard let store else {
            showUnavailableStore()
            return
        }
        guard await prepareForOperation(using: store) else { return }
        guard let active = activeTrip, !isLoading else { return }

        isLoading = true
        errorMessage = nil
        publish()
        let completion: PendingCompletion
        if let pendingCompletion, pendingCompletion.tripId == active.id {
            completion = pendingCompletion
        } else {
            completion = PendingCompletion(
                tripId: active.id,
                at: now(),
                eventId: "complete-\(makeUUID().uuidString.lowercased())"
            )
            pendingCompletion = completion
        }
        stopCollection()
        do {
            try await closePausedGap(
                tripId: completion.tripId,
                at: completion.at,
                kind: .interruption,
                reason: .osPaused,
                using: store
            )
            _ = try await store.completeTrip(
                tripId: completion.tripId,
                at: completion.at,
                eventId: completion.eventId
            )
            pendingCompletion = nil
            collectionStoppedTripId = nil
            pausedAt = nil
            gpsStatusText = idleLocationStatus
            try await reloadFromStore()
        } catch {
            let isUncertainStorageFailure = await handleStoppedFailure(
                error,
                tripId: active.id,
                store: store,
                at: completion.at,
                reason: .storageFailure
            )
            if !isUncertainStorageFailure {
                pendingCompletion = nil
            }
            errorMessage = userMessage(for: error)
            gpsStatusText = isUncertainStorageFailure
                ? "종료를 저장하지 못해 위치 수집을 중지했습니다. 다시 시도해 주세요."
                : "종료 시각을 저장할 수 없습니다. 기기 시각을 확인한 뒤 다시 시도해 주세요."
        }
        isLoading = false
        syncDisplayTask()
        publish()
    }

    private func requestTripDeletion(
        id: String,
        expectedGeneration: UInt64,
        expectedSelectedTripID: String?,
        expectedCommand: DeleteTripCommand?
    ) {
        guard destructiveActionGeneration == expectedGeneration,
              !isLoading,
              pendingDeletionReconciliation == nil,
              tripDeletionConfirmation == nil,
              !calculationHistory.isInteractionLocked,
              deleteAllConfirmationID == nil,
              expectedSelectedTripID == id,
              selectedTripId == expectedSelectedTripID,
              let expectedCommand,
              expectedCommand.tripId == id,
              tripDeletionCommands[Data(id.utf8)] == expectedCommand else { return }
        destructiveActionGeneration &+= 1
        tripDeletionConfirmation = TripDeletionConfirmation(
            token: destructiveActionGeneration,
            command: expectedCommand
        )
        publish()
    }

    private func cancelTripDeletion(_ expected: TripDeletionConfirmation?) {
        guard let expected,
              tripDeletionConfirmation == expected,
              pendingDeletionReconciliation == nil else { return }
        destructiveActionGeneration &+= 1
        tripDeletionConfirmation = nil
        publish()
    }

    private func confirmTripDeletion(_ expected: TripDeletionConfirmation?) {
        guard let expected,
              tripDeletionConfirmation == expected,
              pendingDeletionReconciliation == nil,
              tripDeletionCommands[Data(expected.command.tripId.utf8)] == expected.command else { return }
        destructiveActionGeneration &+= 1
        let confirmedGeneration = destructiveActionGeneration
        tripDeletionConfirmation = nil
        if selectedTripId == expected.command.tripId { selectedTripId = nil }
        dailyReportLinkGeneration &+= 1
        dailyReport.invalidateForTripDeletion(expected.command.tripId)
        invalidateReportContext()
        publish()
        enqueue {
            await $0.deleteTripIfConfirmed(
                expected.command,
                expectedGeneration: confirmedGeneration
            )
        }
    }

    private func deleteTripIfConfirmed(
        _ command: DeleteTripCommand,
        expectedGeneration: UInt64
    ) async {
        guard destructiveActionGeneration == expectedGeneration,
              tripDeletionConfirmation == nil,
              tripDeletionCommands[Data(command.tripId.utf8)] == command else { return }
        await deleteTrip(command)
    }

    func deleteTrip(id: String) async {
        guard let command = tripDeletionCommands[Data(id.utf8)] else { return }
        await deleteTrip(command)
    }

    private func deleteTrip(_ command: DeleteTripCommand) async {
        guard !calculationHistory.isInteractionLocked,
              pendingDeletionReconciliation == nil else { return }
        let id = command.tripId
        let tripKey = Data(id.utf8)
        guard tripDeletionCommands[tripKey] == command else { return }
        let isActiveDelete = activeTrip?.id == id
        destructiveActionGeneration &+= 1
        dailyReportLinkGeneration &+= 1
        tripDeletionConfirmation = nil
        if selectedTripId == id { selectedTripId = nil }
        dailyReport.invalidateForTripDeletion(id)
        invalidateReportContext()
        tripDetails.removeAll { Data($0.trip.id.utf8) == tripKey }
        tripDeletionCommands[tripKey] = nil
        publish()
        guard let store else {
            showUnavailableStore()
            return
        }
        guard await prepareForOperation(using: store) else { return }
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        publish()
        if isActiveDelete { stopCollection() }

        do {
            if isActiveDelete {
                try await closePausedGap(
                    tripId: id,
                    at: now(),
                    kind: .interruption,
                    reason: .osPaused,
                    using: store
                )
            }
            do {
                try await store.deleteTrip(command)
            } catch {
                if isUncertainStoreFailure(error) {
                    pendingDeletionReconciliation = .trip(
                        command: command,
                        wasActive: isActiveDelete
                    )
                    if selectedTripId == id { selectedTripId = nil }
                }
                throw error
            }
            if isActiveDelete {
                pausedAt = nil
                pendingGapClosure = nil
                pendingInterruption = nil
                pendingCompletion = nil
                collectionStoppedTripId = nil
            }
            if selectedTripId == id { selectedTripId = nil }
            gpsStatusText = idleLocationStatus
            try await reloadFromStore()
        } catch {
            if isActiveDelete {
                await handleStoppedFailure(
                    error,
                    tripId: id,
                    store: store,
                    reason: .deleteFailure
                )
                gpsStatusText = "삭제 저장 오류로 위치 수집을 중지했습니다. 기록을 복구한 뒤 다시 시도해 주세요."
            }
            if pendingDeletionReconciliation == nil {
                try? await reloadFromStore()
            }
            errorMessage = userMessage(for: error)
        }
        isLoading = pendingDeletionReconciliation != nil
        syncDisplayTask()
        publish()
    }

    private func requestDeleteAll(expectedGeneration: UInt64) {
        guard destructiveActionGeneration == expectedGeneration,
              !isLoading,
              pendingDeletionReconciliation == nil,
              tripDeletionConfirmation == nil,
              !calculationHistory.isInteractionLocked,
              !segmentEditor.isPresented,
              !routeTemplates.isPresented,
              !dailyReport.viewState.isPresented else { return }
        destructiveActionGeneration &+= 1
        deleteAllConfirmationID = destructiveActionGeneration
        publish()
    }

    private func cancelDeleteAll(confirmationID: UInt64) {
        guard deleteAllConfirmationID == confirmationID,
              pendingDeletionReconciliation == nil else { return }
        destructiveActionGeneration &+= 1
        deleteAllConfirmationID = nil
        publish()
    }

    private func confirmDeleteAll(confirmationID: UInt64) {
        guard deleteAllConfirmationID == confirmationID,
              pendingDeletionReconciliation == nil else { return }
        destructiveActionGeneration &+= 1
        let confirmedGeneration = destructiveActionGeneration
        deleteAllConfirmationID = nil
        publish()
        enqueue {
            await $0.deleteAllIfConfirmed(expectedGeneration: confirmedGeneration)
        }
    }

    private func deleteAllIfConfirmed(expectedGeneration: UInt64) async {
        guard destructiveActionGeneration == expectedGeneration,
              deleteAllConfirmationID == nil,
              tripDeletionConfirmation == nil else { return }
        await deleteAll()
    }

    func deleteAll() async {
        guard !calculationHistory.isInteractionLocked,
              pendingDeletionReconciliation == nil,
              !isLoading else { return }
        let activeTripId = activeTrip?.id
        destructiveActionGeneration &+= 1
        dailyReportLinkGeneration &+= 1
        selectedTripId = nil
        tripDeletionConfirmation = nil
        deleteAllConfirmationID = nil
        dailyReport.purgeForAllDeletion()
        invalidateReportContext()
        routeTemplates.purgeForAllDeletion()
        tripDetails = []
        tripDeletionCommands = [:]
        publish()
        guard let store else {
            showUnavailableStore()
            return
        }
        isLoading = true
        errorMessage = nil
        publish()
        if activeTripId != nil { stopCollection() }

        do {
            if let activeTripId {
                try await closePausedGap(
                    tripId: activeTripId,
                    at: now(),
                    kind: .interruption,
                    reason: .osPaused,
                    using: store
                )
            }
            do {
                try await store.deleteAll()
            } catch {
                if isUncertainStoreFailure(error) {
                    pendingDeletionReconciliation = .all
                }
                throw error
            }
            pausedAt = nil
            pendingGapClosure = nil
            pendingInterruption = nil
            pendingCompletion = nil
            collectionStoppedTripId = nil
            selectedTripId = nil
            gpsStatusText = idleLocationStatus
            try await reloadFromStore()
        } catch {
            if let activeTripId {
                await handleStoppedFailure(
                    error,
                    tripId: activeTripId,
                    store: store,
                    reason: .deleteFailure
                )
                gpsStatusText = "삭제 저장 오류로 위치 수집을 중지했습니다. 기록을 복구한 뒤 다시 시도해 주세요."
            }
            if pendingDeletionReconciliation == nil {
                try? await reloadFromStore()
            }
            errorMessage = userMessage(for: error)
        }
        isLoading = pendingDeletionReconciliation != nil
        syncDisplayTask()
        publish()
    }

    private var activeTrip: TripRecord? {
        tripDetails.lazy.map(\.trip).first { $0.state != .completed }
    }

    private func beginRequestedLocation(
        tripId: String,
        token: UUID,
        authorization: LocationAuthorization
    ) async throws {
        guard session?.token == token else { return }
        guard let store else { throw TripStoreError.databaseOpenFailed("unavailable") }
        switch authorization {
        case .authorized:
            _ = try await store.changeRecordingMode(
                tripId: tripId,
                to: .gps,
                at: now(),
                eventId: "authorization-granted-\(makeUUID().uuidString.lowercased())",
                reason: .authorizationGranted
            )
            guard session?.token == token else { return }
            gpsStatusText = "GPS 위치를 수집 중입니다."
            locationRecorder.startUpdatingLocation()
        case .notDetermined:
            _ = try await store.changeRecordingMode(
                tripId: tripId,
                to: .manual,
                at: now(),
                eventId: "authorization-waiting-\(makeUUID().uuidString.lowercased())",
                reason: .authorizationWaiting
            )
            guard session?.token == token else { return }
            gpsStatusText = "위치 권한 응답을 기다리는 동안 이동 시간은 계속 기록됩니다."
            locationRecorder.requestWhenInUseAuthorization()
        case .denied, .restricted:
            _ = invalidateLocationAndContinueManual(tripId: tripId)
            try await switchToManual(
                tripId: tripId,
                reason: authorization == .denied ? .authorizationDenied : .authorizationRestricted
            )
            startHeartbeat(for: session)
            gpsStatusText = "위치 권한 없이 수동으로 시간을 기록 중입니다."
        }
    }

    private func switchToManual(tripId: String, reason: SessionEventReason) async throws {
        guard let store else { throw TripStoreError.databaseOpenFailed("unavailable") }
        _ = try await store.changeRecordingMode(
            tripId: tripId,
            to: .manual,
            at: now(),
            eventId: "manual-\(reason.rawValue)-\(makeUUID().uuidString.lowercased())",
            reason: reason
        )
    }

    private func enqueueLocations(_ locations: [CapturedLocation], token: UUID) {
        guard !locations.isEmpty, session?.token == token else { return }
        let tripId = session?.tripId
        let operationId = "locations-\(makeUUID().uuidString.lowercased())"
        let inputs = locations.map {
            LocationSampleInput(
                id: "sample-\(makeUUID().uuidString.lowercased())",
                observedAt: $0.observedAt,
                receivedAt: $0.receivedAt,
                latitude: $0.latitude,
                longitude: $0.longitude,
                horizontalAccuracy: $0.horizontalAccuracy,
                source: $0.source
            )
        }
        let committedAt = locations.map(\.receivedAt).max() ?? now()
        enqueue { coordinator in
            guard let tripId else { return }
            await coordinator.persistLocations(
                tripId: tripId,
                token: token,
                inputs: inputs,
                committedAt: committedAt,
                operationId: operationId
            )
        }
    }

    private func persistLocations(
        tripId: String,
        token: UUID,
        inputs: [LocationSampleInput],
        committedAt: Date,
        operationId: String
    ) async {
        guard session?.token == token, let store else { return }
        do {
            _ = try await store.appendLocationSamples(
                tripId: tripId,
                samples: inputs,
                committedAt: committedAt,
                operationId: operationId
            )
            guard session?.token == token else { return }
            try await reloadFromStore()
            let count = tripDetails.first(where: { $0.trip.id == tripId })?.locationSamples.count ?? 0
            gpsStatusText = "GPS 위치 수신됨 · 표본 \(count)개"
            publish()
        } catch {
            guard session?.token == token else { return }
            stopCollection()
            await handleStoppedFailure(
                error,
                tripId: tripId,
                store: store,
                reason: .storageFailure
            )
            errorMessage = userMessage(for: error)
            gpsStatusText = "위치 저장 오류로 수집을 중지했습니다."
            try? await reloadFromStore()
            syncDisplayTask()
            publish()
        }
    }

    private func enqueueSignal(_ signal: LocationRecorderSignal, token: UUID) {
        guard session?.token == token else { return }
        enqueue { await $0.handleSignal(signal, token: token) }
    }

    private func handleSignal(_ signal: LocationRecorderSignal, token: UUID) async {
        guard let activeSession = session, activeSession.token == token, let store else { return }
        var expectedToken = token
        do {
            switch signal {
            case let .authorizationChanged(authorization, at):
                switch authorization {
                case .authorized:
                    _ = try await store.changeRecordingMode(
                        tripId: activeSession.tripId,
                        to: .gps,
                        at: now(),
                        eventId: "authorization-granted-\(makeUUID().uuidString.lowercased())",
                        reason: .authorizationGranted
                    )
                    guard session?.token == token else { return }
                    gpsStatusText = "GPS 위치를 수집 중입니다."
                    locationRecorder.startUpdatingLocation()
                case .notDetermined:
                    gpsStatusText = "위치 권한 응답을 기다리는 동안 이동 시간은 계속 기록됩니다."
                case .denied, .restricted:
                    expectedToken = invalidateLocationAndContinueManual(tripId: activeSession.tripId)
                    try await closePausedGap(
                        tripId: activeSession.tripId,
                        at: at,
                        kind: .interruption,
                        reason: .osPaused,
                        using: store
                    )
                    try await switchToManual(
                        tripId: activeSession.tripId,
                        reason: authorization == .denied ? .authorizationDenied : .authorizationRestricted
                    )
                    startHeartbeat(for: session)
                    gpsStatusText = "위치 권한 없이 수동으로 시간을 기록 중입니다."
                }
            case let .servicesDisabled(at):
                expectedToken = invalidateLocationAndContinueManual(tripId: activeSession.tripId)
                try await closePausedGap(
                    tripId: activeSession.tripId,
                    at: at,
                    kind: .interruption,
                    reason: .osPaused,
                    using: store
                )
                try await switchToManual(tripId: activeSession.tripId, reason: .locationServicesDisabled)
                startHeartbeat(for: session)
                gpsStatusText = "위치 서비스가 꺼져 있어 수동으로 시간을 기록 중입니다."
            case let .paused(at):
                if pausedAt == nil { pausedAt = at }
                try await store.recordSessionEvent(
                    tripId: activeSession.tripId,
                    event: SessionEventInput(
                        id: "pause-\(makeUUID().uuidString.lowercased())",
                        occurredAt: at,
                        kind: .interruption,
                        reason: .osPaused
                    ),
                    committedAt: now()
                )
                gpsStatusText = "운영체제가 위치 업데이트를 일시 중단했습니다. 이동 시간은 계속 기록됩니다."
            case let .resumed(at):
                if pausedAt != nil || pendingGapClosure != nil {
                    try await closePausedGap(
                        tripId: activeSession.tripId,
                        at: at,
                        kind: .resumed,
                        reason: .osResumed,
                        using: store
                    )
                } else {
                    try await store.recordSessionEvent(
                    tripId: activeSession.tripId,
                    event: SessionEventInput(
                        id: "location-resume-\(makeUUID().uuidString.lowercased())",
                        occurredAt: at,
                        kind: .resumed,
                        reason: .osResumed
                    ),
                    committedAt: now()
                )
                }
                gpsStatusText = "GPS 위치 수집을 다시 시작했습니다."
            case let .temporarilyUnavailable(at):
                try await recordUnavailable(
                    tripId: activeSession.tripId,
                    at: at,
                    reason: .locationFailure
                )
                gpsStatusText = "현재 위치 신호가 없습니다. 시간 기록은 계속됩니다."
            case let .failed(at):
                try await recordUnavailable(
                    tripId: activeSession.tripId,
                    at: at,
                    reason: .locationFailure
                )
                gpsStatusText = "위치 업데이트 오류가 발생했습니다. 시간 기록은 계속됩니다."
            }
            guard session?.token == expectedToken else { return }
            try await reloadFromStore()
            publish()
        } catch {
            guard session?.token == expectedToken else { return }
            stopCollection()
            await handleStoppedFailure(
                error,
                tripId: activeSession.tripId,
                store: store,
                reason: .storageFailure
            )
            errorMessage = userMessage(for: error)
            gpsStatusText = "위치 상태 저장 오류로 수집을 중지했습니다."
            try? await reloadFromStore()
            syncDisplayTask()
            publish()
        }
    }

    private func recordUnavailable(
        tripId: String,
        at: Date,
        reason: SessionEventReason
    ) async throws {
        guard let store else { throw TripStoreError.databaseOpenFailed("unavailable") }
        try await store.recordSessionEvent(
            tripId: tripId,
            event: SessionEventInput(
                id: "location-unavailable-\(makeUUID().uuidString.lowercased())",
                occurredAt: at,
                kind: .locationUnavailable,
                reason: reason
            ),
            committedAt: now()
        )
    }

    @discardableResult
    private func handleStoppedFailure(
        _ error: Error,
        tripId: String,
        store: any TripStore,
        at: Date? = nil,
        reason: SessionEventReason
    ) async -> Bool {
        collectionStoppedTripId = tripId
        if isDefinitiveCommandRejection(error) {
            if pendingGapClosure?.tripId == tripId {
                pendingGapClosure = nil
            }
            if pendingInterruption?.tripId == tripId {
                pendingInterruption = nil
            }
            return false
        }
        await scheduleStoppedInterruption(
            tripId: tripId,
            store: store,
            at: at,
            reason: reason
        )
        return true
    }

    private func isDefinitiveCommandRejection(_ error: Error) -> Bool {
        guard let storeError = error as? TripStoreError else { return false }
        switch storeError {
        case .databaseFailure:
            return false
        case .databaseOpenFailed,
             .unsupportedSchemaVersion,
             .invalidIdentifier,
             .conflictingIdentifier,
             .activeTripExists,
             .tripNotFound,
             .invalidState,
             .invalidTime,
             .timeMovedBackward,
             .invalidCoordinate,
             .invalidHorizontalAccuracy,
             .sampleBeforeTripStart,
             .sampleAfterTripEnd,
             .observationAfterReceipt,
             .conflictingLocationSample,
             .conflictingSessionEvent,
             .segmentEditingRequiresCompletedTrip,
             .segmentEditingRequiresPositiveDuration,
             .tooManyTripSegments,
             .duplicateTripSegmentIdentifier,
             .invalidTripSegmentRange,
             .tripSegmentOutsideTrip,
             .overlappingTripSegments,
             .invalidTripSegmentLabel,
             .staleSegmentRevision,
             .conflictingSegmentOperation,
             .invalidRouteTemplateName,
             .duplicateRouteTemplateName,
             .tooManyRouteTemplates,
             .routeTemplateRequiresSegments,
             .routeTemplateNotFound,
             .routeTemplateDeleted,
             .conflictingRouteTemplateOperation,
             .staleSourceSegmentRevision,
             .staleTargetSegmentRevision,
             .invalidRouteTemplateSegmentIdentifiers,
             .routeTemplateDoesNotFit,
             .calculationHistoryRequiresCompletedTrip,
             .calculationHistoryRequiresPositiveDuration,
             .staleCalculationGeneration,
             .staleCalculationDeletionEpoch,
             .staleCalculationTripRevision,
             .staleCalculationSegmentRevision,
             .calculationTripSnapshotMismatch,
             .conflictingCalculationHistory,
             .calculationArchiveTooLarge,
             .tooManyTripCalculations,
             .calculationStorageLimitExceeded,
             .calculationDeletionEpochOverflow,
             .invalidDailyTripReportRange,
             .tooManyDailyTripReportTrips,
             .tooManyDailyTripReportHeaders,
             .tooManyDailyTripReportSelections,
             .duplicateDailyTripReportSelection,
             .dailyTripReportArchiveLimitExceeded,
             .corruptStoredValue:
            return true
        }
    }

    private func scheduleStoppedInterruption(
        tripId: String,
        store: any TripStore,
        at: Date? = nil,
        reason: SessionEventReason
    ) async {
        didLoad = false
        let interruptedAt = at ?? now()
        schedulePausedGapClosure(
            tripId: tripId,
            at: interruptedAt,
            kind: .interruption,
            reason: .osPaused
        )
        if pendingInterruption == nil {
            pendingInterruption = PendingInterruption(
                tripId: tripId,
                at: interruptedAt,
                eventId: "failure-interrupt-\(makeUUID().uuidString.lowercased())",
                reason: reason
            )
        }
        try? await resolvePendingCommands(using: store)
    }

    private func schedulePausedGapClosure(
        tripId: String,
        at: Date,
        kind: SessionEventKind,
        reason: SessionEventReason
    ) {
        guard pendingGapClosure == nil, let pausedAt else { return }
        pendingGapClosure = PendingGapClosure(
            tripId: tripId,
            event: SessionEventInput(
                id: "pause-gap-\(makeUUID().uuidString.lowercased())",
                occurredAt: at,
                kind: kind,
                reason: reason,
                gapStartedAt: pausedAt,
                gapEndedAt: at
            ),
            committedAt: at
        )
    }

    private func closePausedGap(
        tripId: String,
        at: Date,
        kind: SessionEventKind,
        reason: SessionEventReason,
        using store: any TripStore
    ) async throws {
        schedulePausedGapClosure(tripId: tripId, at: at, kind: kind, reason: reason)
        guard let pendingGapClosure else { return }
        guard let latest = try await store.fetchActiveTrip(), latest.id == tripId else {
            throw TripStoreError.tripNotFound(tripId)
        }
        guard latest.state == .recording else {
            throw TripStoreError.invalidState(
                expected: TripState.recording.rawValue,
                actual: latest.state
            )
        }
        guard at.timeIntervalSince1970 >= latest.lastCheckpointAt.timeIntervalSince1970 else {
            throw TripStoreError.timeMovedBackward
        }
        try await store.recordSessionEvent(
            tripId: pendingGapClosure.tripId,
            event: pendingGapClosure.event,
            committedAt: pendingGapClosure.committedAt
        )
        self.pendingGapClosure = nil
        pausedAt = nil
    }

    private func resolvePendingCommands(using store: any TripStore) async throws {
        if let gap = pendingGapClosure {
            do {
                guard let latest = try await store.fetchActiveTrip(), latest.id == gap.tripId else {
                    throw TripStoreError.tripNotFound(gap.tripId)
                }
                guard latest.state == .recording else {
                    throw TripStoreError.invalidState(
                        expected: TripState.recording.rawValue,
                        actual: latest.state
                    )
                }
                guard gap.committedAt.timeIntervalSince1970
                        >= latest.lastCheckpointAt.timeIntervalSince1970 else {
                    throw TripStoreError.timeMovedBackward
                }
                try await store.recordSessionEvent(
                    tripId: gap.tripId,
                    event: gap.event,
                    committedAt: gap.committedAt
                )
                pendingGapClosure = nil
                pausedAt = nil
            } catch {
                if isDefinitiveCommandRejection(error) {
                    discardPendingBoundaryCommands(tripId: gap.tripId)
                    return
                }
                throw error
            }
        }

        guard let interruption = pendingInterruption else { return }
        do {
            if try await store.fetchActiveTrip() != nil {
                _ = try await store.interruptTrip(
                    tripId: interruption.tripId,
                    at: interruption.at,
                    eventId: interruption.eventId,
                    reason: interruption.reason
                )
            } else {
                // A pending completion or deletion can commit before artifact verification fails.
                // With no unfinished trip, there is no collection state left to interrupt.
            }
            pendingInterruption = nil
        } catch {
            if isDefinitiveCommandRejection(error) {
                discardPendingBoundaryCommands(tripId: interruption.tripId)
                return
            }
            throw error
        }
    }

    private func discardPendingBoundaryCommands(tripId: String) {
        if pendingGapClosure?.tripId == tripId { pendingGapClosure = nil }
        if pendingInterruption?.tripId == tripId { pendingInterruption = nil }
        if pendingCompletion?.tripId == tripId { pendingCompletion = nil }
    }

    private func prepareForOperation(using store: any TripStore) async -> Bool {
        if !didLoad {
            let wasRecoveringFailure = pendingGapClosure != nil
                || pendingInterruption != nil
                || errorMessage != nil
            await load()
            return didLoad && !wasRecoveringFailure
        }
        let hadPendingCommand = pendingGapClosure != nil || pendingInterruption != nil
        guard hadPendingCommand else { return true }
        isLoading = true
        publish()
        do {
            try await resolvePendingCommands(using: store)
            try await reloadFromStore()
            errorMessage = nil
            isLoading = false
            syncDisplayTask()
            publish()
            return false
        } catch {
            errorMessage = userMessage(for: error)
            gpsStatusText = "기록 중단을 저장하지 못했습니다. 다시 시도해 주세요."
            isLoading = false
            syncDisplayTask()
            publish()
            return false
        }
    }

    private func reloadFromStore() async throws {
        guard let store else { throw TripStoreError.databaseOpenFailed("unavailable") }
        let trips = try await store.fetchTrips()
        var loaded: [TripDetails] = []
        var loadedCommands: [Data: DeleteTripCommand] = [:]
        for trip in trips {
            guard let details = try await store.fetchTripDetails(id: trip.id),
                  let deletionCommand = try await store.fetchTripDeletionCommand(id: trip.id),
                  details.trip == trip,
                  deletionCommand.tripId == trip.id else {
                throw TripStoreError.calculationTripSnapshotMismatch
            }
            loaded.append(details)
            loadedCommands[Data(trip.id.utf8)] = deletionCommand
        }
        tripDetails = loaded
        tripDeletionCommands = loadedCommands
        if let collectionStoppedTripId,
           loaded.first(where: { $0.trip.id == collectionStoppedTripId })?.trip.state != .recording {
            self.collectionStoppedTripId = nil
        }
        if let selectedTripId,
           !loaded.contains(where: { $0.trip.id == selectedTripId }) {
            destructiveActionGeneration &+= 1
            tripDeletionConfirmation = nil
            self.selectedTripId = nil
            invalidateReportContext()
        }
    }

    private func selectTrip(_ id: String) {
        guard !calculationHistory.isInteractionLocked,
              tripDetails.contains(where: { $0.trip.id == id }) else { return }
        destructiveActionGeneration &+= 1
        tripDeletionConfirmation = nil
        invalidateReportContext()
        selectedTripId = id
        publish()
    }

    private func closeDetail() {
        guard !calculationHistory.isInteractionLocked,
              pendingDeletionReconciliation == nil else { return }
        destructiveActionGeneration &+= 1
        tripDeletionConfirmation = nil
        invalidateReportContext()
        selectedTripId = nil
        publish()
    }

    private func openExposureReport(tripId: String) async {
        guard !isLoading,
              !calculationHistory.isInteractionLocked,
              selectedTripId == tripId else { return }
        guard let store else {
            invalidateReportContext()
            return
        }
        publicReferenceLinkGeneration &+= 1
        publicObservationReference.invalidate()
        outdoorStationScenario.invalidate()
        await exposureReport.open(tripId: tripId, store: store)
    }

    private func retryExposureReport() async {
        guard let selectedTripId else { return }
        await openExposureReport(tripId: selectedTripId)
    }

    private func loadPublicObservationReference(tripId: String) async {
        guard !isLoading,
              !calculationHistory.isInteractionLocked,
              selectedTripId == tripId,
              exposureReport.viewState.status == .ready,
              let report = exposureReport.viewState.report,
              report.tripId == tripId,
              let recordedTrip = exposureReport.acceptedRequest,
              recordedTrip.trip.id == tripId,
              let captureOrigin = exposureReport.acceptedCaptureOrigin
        else { return }
        publicReferenceLinkGeneration &+= 1
        let expectedLinkGeneration = publicReferenceLinkGeneration
        calculationHistory.invalidate()
        outdoorStationScenario.invalidate()
        await publicObservationReference.load(
            tripID: tripId,
            startedAt: report.startedAt,
            endedAt: report.endedAt
        )
        guard publicReferenceLinkGeneration == expectedLinkGeneration,
              !isLoading,
              selectedTripId == tripId,
              exposureReport.viewState.status == .ready,
              exposureReport.viewState.report == report,
              exposureReport.acceptedRequest == recordedTrip,
              exposureReport.acceptedCaptureOrigin == captureOrigin,
              let reference = publicObservationReference.acceptedResult
        else { return }
        outdoorStationScenario.configure(
            tripID: tripId,
            recordedTrip: recordedTrip,
            captureOrigin: captureOrigin,
            reference: reference
        )
    }

    private func retryPublicObservationReference() async {
        guard let selectedTripId else {
            publicObservationReference.invalidate()
            return
        }
        await loadPublicObservationReference(tripId: selectedTripId)
    }

    private func openCalculationHistory(
        tripId: String,
        expectedLinkGeneration: UInt64,
        expectedTripID: String?,
        expectedHistoryGeneration: UInt64
    ) async {
        guard !isLoading,
              !calculationHistory.isInteractionLocked,
              expectedTripID == tripId,
              selectedTripId == expectedTripID,
              publicReferenceLinkGeneration == expectedLinkGeneration,
              calculationHistory.actionContextGeneration == expectedHistoryGeneration,
              let store else { return }
        await calculationHistory.open(tripID: tripId, store: store)
    }

    private func saveOutdoorScenario(
        tripId: String,
        expectedLinkGeneration: UInt64,
        expectedTripID: String?,
        expectedInputID: String?,
        expectedHistoryGeneration: UInt64
    ) async {
        guard !isLoading,
              !calculationHistory.isInteractionLocked,
              expectedTripID == tripId,
              selectedTripId == expectedTripID,
              publicReferenceLinkGeneration == expectedLinkGeneration,
              calculationHistory.actionContextGeneration == expectedHistoryGeneration,
              let store,
              let report = outdoorStationScenario.acceptedReport,
              report.inputId == expectedInputID,
              report.inputReference.tripId == tripId else { return }
        dailyReport.invalidateForParentChange()
        await calculationHistory.save(report, tripID: tripId, store: store)
    }

    private func reuseCalculationHistory(
        inputID: String,
        expectedLinkGeneration: UInt64,
        expectedTripID: String?,
        expectedHistoryGeneration: UInt64
    ) async {
        guard !isLoading,
              !calculationHistory.isInteractionLocked,
              let tripId = expectedTripID,
              selectedTripId == expectedTripID,
              publicReferenceLinkGeneration == expectedLinkGeneration,
              calculationHistory.actionContextGeneration == expectedHistoryGeneration,
              let acceptedRequest = exposureReport.acceptedRequest,
              let acceptedCaptureOrigin = exposureReport.acceptedCaptureOrigin,
              let acceptedReference = publicObservationReference.acceptedResult else { return }
        guard exposureReport.viewState.status == .ready,
              acceptedRequest.trip.id == tripId,
              outdoorStationScenario.viewState.status != .idle else {
            calculationHistory.showReuseRequiresCurrentReference()
            return
        }
        guard let report = await calculationHistory.reportForReuse(
            inputID: inputID,
            tripID: tripId
        ) else { return }
        guard !isLoading,
              !calculationHistory.isInteractionLocked,
              selectedTripId == tripId,
              publicReferenceLinkGeneration == expectedLinkGeneration,
              calculationHistory.actionContextGeneration == expectedHistoryGeneration,
              exposureReport.acceptedRequest == acceptedRequest,
              exposureReport.acceptedCaptureOrigin == acceptedCaptureOrigin,
              publicObservationReference.acceptedResult == acceptedReference,
              outdoorStationScenario.viewState.status != .idle else { return }
        outdoorStationScenario.reuseInputs(from: report)
        calculationHistory.actions.close()
    }

    private func invalidateReportContext() {
        publicReferenceLinkGeneration &+= 1
        exposureReport.invalidate()
        publicObservationReference.invalidate()
        outdoorStationScenario.invalidate()
        calculationHistory.invalidate()
    }

    private func openDailyReport(expectedLinkGeneration: UInt64) {
        guard dailyReportLinkGeneration == expectedLinkGeneration,
              !dailyReport.viewState.isPresented,
              !isLoading,
              !calculationHistory.isInteractionLocked,
              let store else { return }
        dailyReportLinkGeneration &+= 1
        dailyReport.open(store: store, origin: captureOrigin)
    }

    func sceneDidBecomeInactive() {
        if tripDeletionConfirmation != nil {
            destructiveActionGeneration &+= 1
            tripDeletionConfirmation = nil
            publish()
        }
        dailyReport.invalidateForInactiveScene()
    }

    private func stopCollection(preservingPausedGap: Bool = true) {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        locationRecorder.stopUpdatingLocation()
        session = nil
        if !preservingPausedGap { pausedAt = nil }
    }

    @discardableResult
    private func invalidateLocationAndContinueManual(tripId: String) -> UUID {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        locationRecorder.stopUpdatingLocation()
        let manualSession = Session(tripId: tripId, token: makeUUID())
        session = manualSession
        return manualSession.token
    }

    private func startHeartbeat(for session: Session?) {
        heartbeatTask?.cancel()
        guard let session else { return }
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self else { return }
                await self.persistHeartbeat(for: session)
            }
        }
    }

    private func persistHeartbeat(for expectedSession: Session) async {
        guard session?.token == expectedSession.token, let store else { return }
        do {
            _ = try await store.checkpoint(tripId: expectedSession.tripId, at: now())
        } catch {
            guard session?.token == expectedSession.token else { return }
            stopCollection()
            await handleStoppedFailure(
                error,
                tripId: expectedSession.tripId,
                store: store,
                reason: .storageFailure
            )
            errorMessage = userMessage(for: error)
            gpsStatusText = "기록 저장 오류로 위치 수집을 중지했습니다."
            try? await reloadFromStore()
            syncDisplayTask()
            publish()
        }
    }

    private func syncDisplayTask() {
        displayTask?.cancel()
        guard activeTrip != nil else {
            displayTask = nil
            return
        }
        displayTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.publish()
            }
        }
    }

    private func publish() {
        let items = tripDetails.map(makeItem)
        let active = tripDetails.first(where: { $0.trip.state != .completed }).map(makeItem)
        let detail = selectedTripId.flatMap { selected in
            tripDetails.first(where: { $0.trip.id == selected }).map(makeItem)
        }
        viewState = TripRecordingViewState(
            isLoading: isLoading,
            active: active,
            trips: items,
            detail: detail,
            gpsStatusText: gpsStatusText,
            errorMessage: errorMessage,
            deleteTripConfirmationID: tripDeletionConfirmation?.command.tripId,
            deleteAllConfirmationID: deleteAllConfirmationID
        )
    }

    private func makeItem(_ details: TripDetails) -> TripRecordingItem {
        let trip = details.trip
        let end = trip.endedAt ?? now()
        let presentedState: TripState = pendingInterruption?.tripId == trip.id
            || collectionStoppedTripId == trip.id
            ? .interrupted
            : trip.state
        let gaps = details.sessionEvents.filter {
            $0.gapStartedAt != nil && $0.gapEndedAt != nil
        }.count
        return TripRecordingItem(
            id: trip.id,
            startedAtText: Self.dateText(trip.startedAt),
            endedAtText: trip.endedAt.map(Self.dateText),
            durationText: Self.durationText(end.timeIntervalSince(trip.startedAt)),
            state: presentedState,
            recordingMode: trip.recordingMode == .gps ? "GPS 위치" : "수동",
            sampleCount: details.locationSamples.count,
            gapCount: gaps,
            captureOriginText: Self.originText(trip.captureOrigin),
            canEditSegments: trip.state == .completed
                && trip.endedAt.map { $0 > trip.startedAt } == true
        )
    }

    private var idleLocationStatus: String {
        switch locationRecorder.authorization {
        case .notDetermined: "이동을 시작할 때 위치 권한을 요청합니다."
        case .authorized: "위치 기록을 선택하면 GPS 수집을 시작합니다."
        case .denied: "위치 권한이 꺼져 있습니다. 수동 기록을 사용할 수 있습니다."
        case .restricted: "이 기기에서는 위치 권한이 제한되어 있습니다. 수동 기록을 사용할 수 있습니다."
        }
    }

    private func enqueue(_ operation: @escaping @MainActor (TripRecordingCoordinator) async -> Void) {
        Task { [weak self] in
            guard let self else { return }
            await operation(self)
        }
    }

    private func showUnavailableStore() {
        errorMessage = userMessage(for: startupError)
        gpsStatusText = "기록 저장소를 사용할 수 없습니다."
        isLoading = false
        publish()
    }

    private func dismissErrorAndRetryIfNeeded() async {
        invalidateReportContext()
        errorMessage = nil
        publish()
        await retryStoreAccess()
    }

    private func userMessage(for error: Error?) -> String {
        error?.localizedDescription ?? "기록 저장소를 사용할 수 없습니다. 잠금 해제 후 다시 시도해 주세요."
    }

    private func isUncertainStoreFailure(_ error: Error) -> Bool {
        guard let error = error as? TripStoreError else { return true }
        switch error {
        case .databaseFailure, .databaseOpenFailed:
            return true
        default:
            return false
        }
    }

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: SQLiteTripStore.supportedTimeZone)
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private static func durationText(_ rawSeconds: TimeInterval) -> String {
        let seconds = max(0, Int(rawSeconds.rounded(.down)))
        let hours = seconds / 3_600
        let minutes = (seconds % 3_600) / 60
        let remainder = seconds % 60
        if hours > 0 { return "\(hours)시간 \(minutes)분" }
        if minutes > 0 { return "\(minutes)분 \(remainder)초" }
        return "\(remainder)초"
    }

    private static func originText(_ origin: CaptureOrigin) -> String {
        switch origin {
        case .device: "실제 기기"
        case .simulator: "시뮬레이터"
        case .uiTest: "UI 시험"
        }
    }
}
