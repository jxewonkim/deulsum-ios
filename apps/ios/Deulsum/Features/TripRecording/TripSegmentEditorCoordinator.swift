import Foundation
import SwiftUI
import TripCore

@MainActor
final class TripSegmentEditorCoordinator: ObservableObject {
    @Published private(set) var isPresented = false
    @Published private(set) var viewState = TripSegmentEditorViewState.empty
    let routeTemplates: TripRouteTemplateCoordinator

    private let now: @MainActor () -> Date
    private let makeUUID: @MainActor () -> UUID
    private var store: (any TripStore)?
    private var persistedSnapshot: TripSegmentSnapshot?
    private var workingSegments: [TripSegmentInput] = []
    private var draft: TripSegmentDraftState?
    private var pendingCommand: ReplaceTripSegmentsCommand?
    private var validationMessage: String?
    private var errorMessage: String?
    private var importedTemplateNotice: String?
    private var isSaving = false
    private var openGeneration: UInt64 = 0
    private var openedTripId: String?

    init(
        routeTemplates: TripRouteTemplateCoordinator? = nil,
        now: @escaping @MainActor () -> Date = Date.init,
        makeUUID: @escaping @MainActor () -> UUID = UUID.init
    ) {
        self.routeTemplates = routeTemplates
            ?? TripRouteTemplateCoordinator(now: now, makeUUID: makeUUID)
        self.now = now
        self.makeUUID = makeUUID
    }

    var actions: TripSegmentEditorActions {
        TripSegmentEditorActions(
            close: { [weak self] in self?.close() },
            beginAdd: { [weak self] in self?.beginAdd() },
            beginEdit: { [weak self] id in self?.beginEdit(id: id) },
            deleteDraftSegment: { [weak self] id in self?.deleteDraftSegment(id: id) },
            cancelSegmentDraft: { [weak self] in self?.cancelSegmentDraft() },
            setDraftStartedAt: { [weak self] value in self?.updateDraft { $0.startedAt = value } },
            setDraftEndedAt: { [weak self] value in self?.updateDraft { $0.endedAt = value } },
            setDraftEnvironment: { [weak self] value in self?.updateDraft { $0.environment = value } },
            setDraftActivity: { [weak self] value in self?.updateDraft { $0.activity = value } },
            setDraftLineLabel: { [weak self] value in self?.updateDraft { $0.lineLabel = value } },
            setDraftOriginStationLabel: { [weak self] value in self?.updateDraft { $0.originStationLabel = value } },
            setDraftDestinationStationLabel: { [weak self] value in self?.updateDraft { $0.destinationStationLabel = value } },
            setDraftIsTransfer: { [weak self] value in self?.updateDraft { $0.isTransfer = value } },
            applySegmentDraft: { [weak self] in self?.applySegmentDraft() },
            saveSnapshot: { [weak self] in self?.enqueueNewSave() },
            openRouteTemplates: { [weak self] in self?.enqueueOpenRouteTemplates() },
            retryPendingSave: { [weak self] in self?.enqueuePendingSaveRetry() },
            discardChanges: { [weak self] in self?.discardChanges() },
            dismissError: { [weak self] in self?.dismissError() }
        )
    }

    func open(tripId: String, store: any TripStore) async {
        guard !isSaving, pendingCommand == nil else { return }
        openGeneration &+= 1
        let generation = openGeneration
        openedTripId = tripId
        self.store = store
        persistedSnapshot = nil
        workingSegments = []
        draft = nil
        pendingCommand = nil
        validationMessage = nil
        errorMessage = nil
        importedTemplateNotice = nil
        isPresented = true
        publish()
        do {
            guard let snapshot = try await store.fetchTripSegmentSnapshot(tripId: tripId) else {
                throw TripStoreError.tripNotFound(tripId)
            }
            guard isCurrentOpen(generation: generation, tripId: tripId) else { return }
            setPersistedSnapshot(snapshot)
        } catch {
            guard isCurrentOpen(generation: generation, tripId: tripId) else { return }
            errorMessage = userMessage(for: error)
            publish(fallbackTripId: tripId)
        }
    }

    private func close() {
        guard !isSaving else { return }
        guard pendingCommand == nil else { return }
        guard !hasUnsavedChanges else { return }
        openGeneration &+= 1
        openedTripId = nil
        isPresented = false
        store = nil
        persistedSnapshot = nil
        workingSegments = []
        draft = nil
        validationMessage = nil
        errorMessage = nil
        importedTemplateNotice = nil
        publish()
    }

    private func isCurrentOpen(generation: UInt64, tripId: String) -> Bool {
        isPresented && generation == openGeneration && tripId == openedTripId
    }

    private func beginAdd() {
        guard let snapshot = persistedSnapshot, draft == nil, !isSaving,
              pendingCommand == nil else { return }
        let timeline = makeTimeline(
            startedAt: snapshot.tripStartedAt,
            endedAt: snapshot.tripEndedAt,
            segments: workingSegments
        )
        guard let openRange = timeline.first(where: { $0.source == .unknownComplement }) else {
            validationMessage = "미지정 시간이 없습니다. 기존 구간의 시간을 먼저 줄여 주세요."
            publish()
            return
        }
        draft = TripSegmentDraftState(
            id: makeUUID().uuidString.lowercased(),
            isNew: true,
            startedAt: openRange.startedAt,
            endedAt: openRange.endedAt,
            tripStartedAt: snapshot.tripStartedAt,
            tripEndedAt: snapshot.tripEndedAt,
            environment: .unknown,
            activity: .unknown
        )
        validationMessage = nil
        publish()
    }

    private func beginEdit(id: String) {
        guard let snapshot = persistedSnapshot,
              let segment = workingSegments.first(where: { $0.id == id }),
              draft == nil,
              !isSaving,
              pendingCommand == nil else { return }
        draft = TripSegmentDraftState(
            id: segment.id,
            isNew: false,
            startedAt: segment.startedAt,
            endedAt: segment.endedAt,
            tripStartedAt: snapshot.tripStartedAt,
            tripEndedAt: snapshot.tripEndedAt,
            environment: segment.environment,
            activity: segment.activity,
            lineLabel: segment.lineLabel ?? "",
            originStationLabel: segment.originStationLabel ?? "",
            destinationStationLabel: segment.destinationStationLabel ?? "",
            isTransfer: segment.isTransfer
        )
        validationMessage = nil
        publish()
    }

    private func deleteDraftSegment(id: String) {
        guard !isSaving, draft == nil, pendingCommand == nil else { return }
        workingSegments.removeAll { $0.id == id }
        validationMessage = nil
        publish()
    }

    private struct MutableDraft {
        var id: String
        var isNew: Bool
        var startedAt: Date
        var endedAt: Date
        var tripStartedAt: Date
        var tripEndedAt: Date
        var environment: TripSegmentEnvironment
        var activity: TripSegmentActivity
        var lineLabel: String
        var originStationLabel: String
        var destinationStationLabel: String
        var isTransfer: Bool

        init(_ value: TripSegmentDraftState) {
            id = value.id
            isNew = value.isNew
            startedAt = value.startedAt
            endedAt = value.endedAt
            tripStartedAt = value.tripStartedAt
            tripEndedAt = value.tripEndedAt
            environment = value.environment
            activity = value.activity
            lineLabel = value.lineLabel
            originStationLabel = value.originStationLabel
            destinationStationLabel = value.destinationStationLabel
            isTransfer = value.isTransfer
        }

        var immutable: TripSegmentDraftState {
            TripSegmentDraftState(
                id: id,
                isNew: isNew,
                startedAt: startedAt,
                endedAt: endedAt,
                tripStartedAt: tripStartedAt,
                tripEndedAt: tripEndedAt,
                environment: environment,
                activity: activity,
                lineLabel: lineLabel,
                originStationLabel: originStationLabel,
                destinationStationLabel: destinationStationLabel,
                isTransfer: isTransfer
            )
        }
    }

    private func updateDraft(_ mutation: (inout MutableDraft) -> Void) {
        guard let draft, !isSaving, pendingCommand == nil else { return }
        var mutable = MutableDraft(draft)
        mutation(&mutable)
        self.draft = mutable.immutable
        validationMessage = nil
        publish()
    }

    private func applySegmentDraft() {
        guard let draft, let snapshot = persistedSnapshot, !isSaving,
              pendingCommand == nil else { return }
        do {
            let segment = try validatedSegment(from: draft, snapshot: snapshot)
            var candidate = workingSegments.filter { $0.id != segment.id }
            candidate.append(segment)
            candidate.sort(by: segmentOrder)
            try validateNoOverlap(candidate)
            workingSegments = candidate
            self.draft = nil
            validationMessage = nil
        } catch {
            validationMessage = userMessage(for: error)
        }
        publish()
    }

    private func discardChanges() {
        guard !isSaving, pendingCommand == nil else { return }
        workingSegments = persistedSnapshot?.segments.map(TripSegmentInput.init) ?? []
        draft = nil
        validationMessage = nil
        errorMessage = nil
        importedTemplateNotice = nil
        publish()
    }

    private func dismissError() {
        guard pendingCommand == nil else { return }
        errorMessage = nil
        publish()
    }

    private func cancelSegmentDraft() {
        guard !isSaving, pendingCommand == nil else { return }
        draft = nil
        validationMessage = nil
        publish()
    }

    private func enqueueNewSave() {
        guard pendingCommand == nil else { return }
        Task { [weak self] in await self?.saveSnapshot() }
    }

    private func enqueueOpenRouteTemplates() {
        Task { [weak self] in await self?.openRouteTemplates() }
    }

    private func openRouteTemplates() async {
        guard !isSaving, pendingCommand == nil,
              let store, let snapshot = persistedSnapshot else { return }
        let generation = openGeneration
        let tripId = snapshot.tripId
        await routeTemplates.openForEditor(
            snapshot: snapshot,
            canCreateFromStoredSegments: draft == nil && !hasUnsavedChanges,
            store: store
        ) { [weak self] materialized in
            guard let self,
                  self.isCurrentOpen(generation: generation, tripId: tripId),
                  !self.isSaving,
                  self.pendingCommand == nil,
                  materialized.targetTripId == tripId,
                  materialized.targetSegmentRevision == self.persistedSnapshot?.revision else {
                return false
            }
            self.workingSegments = materialized.segments.sorted(by: self.segmentOrder)
            self.draft = nil
            self.validationMessage = nil
            self.errorMessage = nil
            self.importedTemplateNotice =
                "반복 경로에서 불러온 초안 · 시간을 확인한 뒤 저장해 주세요."
            self.publish()
            return true
        }
    }

    private func enqueuePendingSaveRetry() {
        guard pendingCommand != nil else { return }
        Task { [weak self] in await self?.saveSnapshot() }
    }

    private func saveSnapshot() async {
        guard !isSaving, draft == nil,
              let store, let snapshot = persistedSnapshot,
              hasUnsavedChanges || pendingCommand != nil else { return }
        isSaving = true
        errorMessage = nil
        publish()
        let command = pendingCommand ?? ReplaceTripSegmentsCommand(
            tripId: snapshot.tripId,
            operationId: makeUUID().uuidString.lowercased(),
            expectedSegmentRevision: snapshot.revision,
            editedAt: now(),
            segments: workingSegments
        )
        pendingCommand = command

        do {
            _ = try await store.replaceTripSegments(command)
            guard let latest = try await store.fetchTripSegmentSnapshot(tripId: snapshot.tripId) else {
                throw TripStoreError.tripNotFound(snapshot.tripId)
            }
            pendingCommand = nil
            setPersistedSnapshot(latest)
            errorMessage = nil
        } catch {
            if isDefinitiveSegmentRejection(error) {
                pendingCommand = nil
                if case TripStoreError.staleSegmentRevision = error {
                    await reloadLatestPreservingDraft(store: store, tripId: snapshot.tripId)
                }
            }
            errorMessage = userMessage(for: error)
        }
        isSaving = false
        publish()
    }

    private func reloadLatestPreservingDraft(store: any TripStore, tripId: String) async {
        do {
            guard let latest = try await store.fetchTripSegmentSnapshot(tripId: tripId) else { return }
            persistedSnapshot = latest
        } catch {
            // Keep the conflict and local draft visible; a later explicit retry reloads safely.
        }
    }

    private func setPersistedSnapshot(_ snapshot: TripSegmentSnapshot) {
        persistedSnapshot = snapshot
        workingSegments = snapshot.segments.map(TripSegmentInput.init)
        draft = nil
        validationMessage = nil
        errorMessage = nil
        importedTemplateNotice = nil
        publish()
    }

    private var hasUnsavedChanges: Bool {
        guard let persistedSnapshot else { return false }
        return workingSegments != persistedSnapshot.segments.map(TripSegmentInput.init)
            || pendingCommand != nil
    }

    private func publish(fallbackTripId: String = "") {
        guard let snapshot = persistedSnapshot else {
            viewState = TripSegmentEditorViewState(
                tripId: fallbackTripId,
                tripRangeText: "이동 구간을 불러오지 못했습니다.",
                totalDurationText: "—",
                confirmedDurationText: "—",
                unknownDurationText: "—",
                revisionText: "저장 이력 확인 불가",
                draft: draft,
                hasUnsavedChanges: pendingCommand != nil,
                isSaving: isSaving,
                isAwaitingSaveConfirmation: pendingCommand != nil,
                importedTemplateNotice: importedTemplateNotice,
                isImportedTemplateDraft: importedTemplateNotice != nil,
                validationMessage: validationMessage,
                errorMessage: errorMessage
            )
            return
        }
        let timeline = makeTimeline(
            startedAt: snapshot.tripStartedAt,
            endedAt: snapshot.tripEndedAt,
            segments: workingSegments
        )
        let confirmedDuration = timeline
            .filter { $0.source == .userConfirmed }
            .reduce(0) { $0 + $1.endedAt.timeIntervalSince($1.startedAt) }
        let unknownDuration = timeline
            .filter { $0.source == .unknownComplement }
            .reduce(0) { $0 + $1.endedAt.timeIntervalSince($1.startedAt) }
        let knownEnvironmentDuration = timeline
            .filter { $0.source == .userConfirmed && $0.environment != .unknown }
            .reduce(0) { $0 + $1.endedAt.timeIntervalSince($1.startedAt) }
        let knownActivityDuration = timeline
            .filter { $0.source == .userConfirmed && $0.activity != .unknown }
            .reduce(0) { $0 + $1.endedAt.timeIntervalSince($1.startedAt) }
        viewState = TripSegmentEditorViewState(
            tripId: snapshot.tripId,
            tripRangeText: tripRange(startedAt: snapshot.tripStartedAt, endedAt: snapshot.tripEndedAt),
            totalDurationText: duration(snapshot.totalDuration),
            confirmedDurationText: duration(confirmedDuration),
            unknownDurationText: duration(unknownDuration),
            knownEnvironmentDurationText: duration(knownEnvironmentDuration),
            knownActivityDurationText: duration(knownActivityDuration),
            revisionText: snapshot.revision == 0
                ? "아직 저장한 구간 없음"
                : "저장한 수정 \(snapshot.revision)회",
            confirmedSegments: workingSegments.map {
                makeEditorItem($0, isImportedTemplateDraft: importedTemplateNotice != nil)
            },
            timeline: timeline.map {
                makeTimelineItem($0, isImportedTemplateDraft: importedTemplateNotice != nil)
            },
            draft: draft,
            hasUnsavedChanges: hasUnsavedChanges,
            isSaving: isSaving,
            isAwaitingSaveConfirmation: pendingCommand != nil,
            importedTemplateNotice: importedTemplateNotice,
            isImportedTemplateDraft: importedTemplateNotice != nil,
            validationMessage: validationMessage,
            errorMessage: errorMessage
        )
    }

    private func validatedSegment(
        from draft: TripSegmentDraftState,
        snapshot: TripSegmentSnapshot
    ) throws -> TripSegmentInput {
        let startedAt = canonicalDate(draft.startedAt)
        let endedAt = canonicalDate(draft.endedAt)
        guard startedAt.timeIntervalSince1970.isFinite,
              endedAt.timeIntervalSince1970.isFinite,
              endedAt > startedAt else {
            throw TripStoreError.invalidTripSegmentRange(draft.id)
        }
        guard startedAt >= snapshot.tripStartedAt, endedAt <= snapshot.tripEndedAt else {
            throw TripStoreError.tripSegmentOutsideTrip(draft.id)
        }
        return TripSegmentInput(
            id: draft.id,
            startedAt: startedAt,
            endedAt: endedAt,
            environment: draft.environment,
            activity: draft.activity,
            lineLabel: try normalizedLabel(draft.lineLabel, field: "노선"),
            originStationLabel: try normalizedLabel(draft.originStationLabel, field: "출발역"),
            destinationStationLabel: try normalizedLabel(draft.destinationStationLabel, field: "도착역"),
            isTransfer: draft.isTransfer
        )
    }

    private func normalizedLabel(_ value: String, field: String) throws -> String? {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty { return nil }
        guard normalized.count <= SQLiteTripStore.maximumTripSegmentLabelLength,
              !normalized.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw TripStoreError.invalidTripSegmentLabel(field: field)
        }
        return normalized
    }

    private func validateNoOverlap(_ segments: [TripSegmentInput]) throws {
        guard segments.count <= SQLiteTripStore.maximumTripSegmentCount else {
            throw TripStoreError.tooManyTripSegments(
                maximum: SQLiteTripStore.maximumTripSegmentCount
            )
        }
        for (previous, current) in zip(segments, segments.dropFirst())
            where current.startedAt < previous.endedAt {
            throw TripStoreError.overlappingTripSegments(previous.id, current.id)
        }
    }

    private func segmentOrder(_ lhs: TripSegmentInput, _ rhs: TripSegmentInput) -> Bool {
        if lhs.startedAt != rhs.startedAt { return lhs.startedAt < rhs.startedAt }
        if lhs.endedAt != rhs.endedAt { return lhs.endedAt < rhs.endedAt }
        return lhs.id < rhs.id
    }

    private func makeTimeline(
        startedAt: Date,
        endedAt: Date,
        segments: [TripSegmentInput]
    ) -> [TripSegmentTimelineEntry] {
        var result: [TripSegmentTimelineEntry] = []
        var cursor = startedAt
        for segment in segments.sorted(by: segmentOrder) {
            if cursor < segment.startedAt {
                result.append(unknownEntry(startedAt: cursor, endedAt: segment.startedAt))
            }
            result.append(
                TripSegmentTimelineEntry(
                    id: "confirmed:\(segment.id)",
                    confirmedSegmentId: segment.id,
                    startedAt: segment.startedAt,
                    endedAt: segment.endedAt,
                    environment: segment.environment,
                    activity: segment.activity,
                    lineLabel: segment.lineLabel,
                    originStationLabel: segment.originStationLabel,
                    destinationStationLabel: segment.destinationStationLabel,
                    isTransfer: segment.isTransfer,
                    source: .userConfirmed
                )
            )
            cursor = segment.endedAt
        }
        if cursor < endedAt { result.append(unknownEntry(startedAt: cursor, endedAt: endedAt)) }
        return result
    }

    private func unknownEntry(startedAt: Date, endedAt: Date) -> TripSegmentTimelineEntry {
        TripSegmentTimelineEntry(
            id: "unknown:\(startedAt.timeIntervalSince1970.bitPattern):\(endedAt.timeIntervalSince1970.bitPattern)",
            confirmedSegmentId: nil,
            startedAt: startedAt,
            endedAt: endedAt,
            environment: .unknown,
            activity: .unknown,
            source: .unknownComplement
        )
    }

    private func makeEditorItem(
        _ segment: TripSegmentInput,
        isImportedTemplateDraft: Bool
    ) -> TripSegmentEditorItem {
        TripSegmentEditorItem(
            id: segment.id,
            startText: compactDateTime(segment.startedAt),
            endText: compactDateTime(segment.endedAt),
            durationText: duration(segment.endedAt.timeIntervalSince(segment.startedAt)),
            environmentText: environmentText(segment.environment),
            activityText: activityText(segment.activity),
            routeText: routeText(segment),
            sourceText: isImportedTemplateDraft ? "반복 경로 초안 · 저장 전" : "사용자 확인",
            isTransfer: segment.isTransfer
        )
    }

    private func makeTimelineItem(
        _ entry: TripSegmentTimelineEntry,
        isImportedTemplateDraft: Bool
    ) -> TripSegmentTimelineItem {
        TripSegmentTimelineItem(
            id: entry.id,
            startText: compactDateTime(entry.startedAt),
            endText: compactDateTime(entry.endedAt),
            durationText: duration(entry.endedAt.timeIntervalSince(entry.startedAt)),
            environmentText: environmentText(entry.environment),
            activityText: activityText(entry.activity),
            sourceText: entry.source == .userConfirmed
                ? (isImportedTemplateDraft ? "반복 경로 초안 · 저장 전" : "사용자 확인")
                : "미확인 시간"
        )
    }

    private func routeText(_ segment: TripSegmentInput) -> String {
        var parts: [String] = []
        if let line = segment.lineLabel { parts.append(line) }
        switch (segment.originStationLabel, segment.destinationStationLabel) {
        case let (origin?, destination?): parts.append("\(origin) → \(destination)")
        case let (origin?, nil): parts.append("출발 \(origin)")
        case let (nil, destination?): parts.append("도착 \(destination)")
        case (nil, nil): break
        }
        return parts.joined(separator: " · ")
    }

    private func environmentText(_ value: TripSegmentEnvironment) -> String {
        switch value {
        case .outdoor: "실외"
        case .subwayPlatform: "지하철 승강장"
        case .subwayCar: "지하철 객차"
        case .unknown: "미확인"
        }
    }

    private func activityText(_ value: TripSegmentActivity) -> String {
        switch value {
        case .walking: "걷기"
        case .running: "달리기"
        case .resting: "휴식"
        case .riding: "탑승"
        case .unknown: "미확인"
        }
    }

    private func tripRange(startedAt: Date, endedAt: Date) -> String {
        let calendar = Self.displayCalendar
        let started = Self.tripStartDateTimeFormatter.string(from: startedAt)
        if calendar.component(.year, from: startedAt) == calendar.component(.year, from: endedAt) {
            return "\(started) – \(Self.tripEndDateTimeFormatter.string(from: endedAt))"
        }
        return "\(started) – \(Self.tripStartDateTimeFormatter.string(from: endedAt))"
    }

    private func compactDateTime(_ date: Date) -> String {
        Self.compactDateTimeFormatter.string(from: date)
    }

    private func duration(_ interval: TimeInterval) -> String {
        let wholeSeconds = max(0, Int(interval.rounded(.down)))
        let hours = wholeSeconds / 3_600
        let minutes = wholeSeconds % 3_600 / 60
        let seconds = wholeSeconds % 60
        if hours > 0 { return "\(hours)시간 \(minutes)분 \(seconds)초" }
        return "\(minutes)분 \(seconds)초"
    }

    private func canonicalDate(_ value: Date) -> Date {
        Date(timeIntervalSince1970: value.timeIntervalSince1970)
    }

    private func isDefinitiveSegmentRejection(_ error: Error) -> Bool {
        guard let error = error as? TripStoreError else { return false }
        switch error {
        case .databaseFailure, .databaseOpenFailed:
            return false
        default:
            return true
        }
    }

    private func userMessage(for error: Error?) -> String {
        guard let error else { return "구간 저장소를 확인할 수 없습니다." }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private static let displayCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: SQLiteTripStore.supportedTimeZone)!
        return calendar
    }()

    private static let tripStartDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = displayCalendar
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: SQLiteTripStore.supportedTimeZone)
        formatter.dateFormat = "yyyy.MM.dd HH:mm:ss"
        return formatter
    }()

    private static let tripEndDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = displayCalendar
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: SQLiteTripStore.supportedTimeZone)
        formatter.dateFormat = "MM.dd HH:mm:ss"
        return formatter
    }()

    private static let compactDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = displayCalendar
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: SQLiteTripStore.supportedTimeZone)
        formatter.dateFormat = "M/d HH:mm:ss"
        return formatter
    }()
}

private extension TripSegmentInput {
    init(_ record: TripSegmentRecord) {
        self.init(
            id: record.id,
            startedAt: record.startedAt,
            endedAt: record.endedAt,
            environment: record.environment,
            activity: record.activity,
            lineLabel: record.lineLabel,
            originStationLabel: record.originStationLabel,
            destinationStationLabel: record.destinationStationLabel,
            isTransfer: record.isTransfer
        )
    }
}

private extension TripSegmentEditorViewState {
    static let empty = TripSegmentEditorViewState(
        tripId: "",
        tripRangeText: "이동 구간을 불러오는 중입니다.",
        totalDurationText: "—",
        confirmedDurationText: "—",
        unknownDurationText: "—",
        revisionText: "저장 이력 확인 불가"
    )
}
