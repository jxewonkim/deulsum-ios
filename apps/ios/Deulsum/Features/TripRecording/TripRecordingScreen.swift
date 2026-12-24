import SwiftUI
import TripCore

struct TripRecordingViewState: Equatable {
    let isLoading: Bool
    let active: TripRecordingItem?
    let trips: [TripRecordingItem]
    let detail: TripRecordingItem?
    let gpsStatusText: String
    let errorMessage: String?
    let deleteTripConfirmationID: String?
    let deleteAllConfirmationID: UInt64?

    var confirmDeleteAll: Bool { deleteAllConfirmationID != nil }

    init(
        isLoading: Bool = false,
        active: TripRecordingItem? = nil,
        trips: [TripRecordingItem] = [],
        detail: TripRecordingItem? = nil,
        gpsStatusText: String = "위치 상태를 확인하고 있습니다.",
        errorMessage: String? = nil,
        deleteTripConfirmationID: String? = nil,
        deleteAllConfirmationID: UInt64? = nil
    ) {
        self.isLoading = isLoading
        self.active = active
        self.trips = trips
        self.detail = detail
        self.gpsStatusText = gpsStatusText
        self.errorMessage = errorMessage
        self.deleteTripConfirmationID = deleteTripConfirmationID
        self.deleteAllConfirmationID = deleteAllConfirmationID
    }
}

struct TripRecordingItem: Equatable, Identifiable {
    let id: String
    let startedAtText: String
    let endedAtText: String?
    let durationText: String
    let state: TripState
    let recordingMode: String
    let sampleCount: Int
    let gapCount: Int
    let captureOriginText: String
    let canEditSegments: Bool

    init(
        id: String,
        startedAtText: String,
        endedAtText: String? = nil,
        durationText: String,
        state: TripState,
        recordingMode: String,
        sampleCount: Int = 0,
        gapCount: Int = 0,
        captureOriginText: String,
        canEditSegments: Bool = false
    ) {
        self.id = id
        self.startedAtText = startedAtText
        self.endedAtText = endedAtText
        self.durationText = durationText
        self.state = state
        self.recordingMode = recordingMode
        self.sampleCount = sampleCount
        self.gapCount = gapCount
        self.captureOriginText = captureOriginText
        self.canEditSegments = canEditSegments
    }
}

@MainActor
struct TripRecordingActions {
    let startGPS: @MainActor () -> Void
    let startManual: @MainActor () -> Void
    let end: @MainActor () -> Void
    let resumeGPS: @MainActor () -> Void
    let resumeManual: @MainActor () -> Void
    let selectTrip: @MainActor (String) -> Void
    let closeDetail: @MainActor () -> Void
    let openReport: @MainActor (String) -> Void
    let retryReport: @MainActor () -> Void
    let loadPublicReference: @MainActor (String) -> Void
    let retryPublicReference: @MainActor () -> Void
    let openDailyReport: @MainActor () -> Void
    let openCalculationHistory: @MainActor (String) -> Void
    let saveOutdoorScenario: @MainActor (String) -> Void
    let reuseCalculationHistory: @MainActor (String) -> Void
    let openSegments: @MainActor (String) -> Void
    let openRouteTemplates: @MainActor () -> Void
    let requestDeleteTrip: @MainActor (String) -> Void
    let cancelDeleteTrip: @MainActor () -> Void
    let confirmDeleteTrip: @MainActor () -> Void
    let requestDeleteAll: @MainActor () -> Void
    let cancelDeleteAll: @MainActor (UInt64) -> Void
    let confirmDeleteAll: @MainActor (UInt64) -> Void
    let dismissError: @MainActor () -> Void

    init(
        startGPS: @escaping @MainActor () -> Void = {},
        startManual: @escaping @MainActor () -> Void = {},
        end: @escaping @MainActor () -> Void = {},
        resumeGPS: @escaping @MainActor () -> Void = {},
        resumeManual: @escaping @MainActor () -> Void = {},
        selectTrip: @escaping @MainActor (String) -> Void = { _ in },
        closeDetail: @escaping @MainActor () -> Void = {},
        openReport: @escaping @MainActor (String) -> Void = { _ in },
        retryReport: @escaping @MainActor () -> Void = {},
        loadPublicReference: @escaping @MainActor (String) -> Void = { _ in },
        retryPublicReference: @escaping @MainActor () -> Void = {},
        openDailyReport: @escaping @MainActor () -> Void = {},
        openCalculationHistory: @escaping @MainActor (String) -> Void = { _ in },
        saveOutdoorScenario: @escaping @MainActor (String) -> Void = { _ in },
        reuseCalculationHistory: @escaping @MainActor (String) -> Void = { _ in },
        openSegments: @escaping @MainActor (String) -> Void = { _ in },
        openRouteTemplates: @escaping @MainActor () -> Void = {},
        requestDeleteTrip: @escaping @MainActor (String) -> Void = { _ in },
        cancelDeleteTrip: @escaping @MainActor () -> Void = {},
        confirmDeleteTrip: @escaping @MainActor () -> Void = {},
        requestDeleteAll: @escaping @MainActor () -> Void = {},
        cancelDeleteAll: @escaping @MainActor (UInt64) -> Void = { _ in },
        confirmDeleteAll: @escaping @MainActor (UInt64) -> Void = { _ in },
        dismissError: @escaping @MainActor () -> Void = {}
    ) {
        self.startGPS = startGPS
        self.startManual = startManual
        self.end = end
        self.resumeGPS = resumeGPS
        self.resumeManual = resumeManual
        self.selectTrip = selectTrip
        self.closeDetail = closeDetail
        self.openReport = openReport
        self.retryReport = retryReport
        self.loadPublicReference = loadPublicReference
        self.retryPublicReference = retryPublicReference
        self.openDailyReport = openDailyReport
        self.openCalculationHistory = openCalculationHistory
        self.saveOutdoorScenario = saveOutdoorScenario
        self.reuseCalculationHistory = reuseCalculationHistory
        self.openSegments = openSegments
        self.openRouteTemplates = openRouteTemplates
        self.requestDeleteTrip = requestDeleteTrip
        self.cancelDeleteTrip = cancelDeleteTrip
        self.confirmDeleteTrip = confirmDeleteTrip
        self.requestDeleteAll = requestDeleteAll
        self.cancelDeleteAll = cancelDeleteAll
        self.confirmDeleteAll = confirmDeleteAll
        self.dismissError = dismissError
    }
}

@MainActor
struct TripRecordingScreen: View {
    let state: TripRecordingViewState
    let actionProvider: @MainActor () -> TripRecordingActions
    @ObservedObject var segmentEditor: TripSegmentEditorCoordinator
    @ObservedObject var routeTemplates: TripRouteTemplateCoordinator
    @ObservedObject var exposureReport: TripExposureReportCoordinator
    @ObservedObject var publicObservationReference: TripPublicObservationReferenceCoordinator
    @ObservedObject var outdoorStationScenario: TripOutdoorStationScenarioCoordinator
    @ObservedObject var calculationHistory: TripCalculationHistoryCoordinator
    @ObservedObject var dailyReport: TripDailyReportCoordinator

    init(
        state: TripRecordingViewState,
        actionProvider: @escaping @MainActor () -> TripRecordingActions,
        segmentEditor: TripSegmentEditorCoordinator,
        routeTemplates: TripRouteTemplateCoordinator,
        exposureReport: TripExposureReportCoordinator,
        publicObservationReference: TripPublicObservationReferenceCoordinator,
        outdoorStationScenario: TripOutdoorStationScenarioCoordinator,
        calculationHistory: TripCalculationHistoryCoordinator,
        dailyReport: TripDailyReportCoordinator
    ) {
        self.state = state
        self.actionProvider = actionProvider
        self.segmentEditor = segmentEditor
        self.routeTemplates = routeTemplates
        self.exposureReport = exposureReport
        self.publicObservationReference = publicObservationReference
        self.outdoorStationScenario = outdoorStationScenario
        self.calculationHistory = calculationHistory
        self.dailyReport = dailyReport
    }

    private var actions: TripRecordingActions { actionProvider() }

    var body: some View {
        let dailyEntryActions = actionProvider()
        let dailyActions = dailyReport.actions
        ScrollView {
            VStack(spacing: 20) {
                statusCard

                if let message = state.errorMessage {
                    errorCard(message: message)
                }

                recordingCard
                historySection(actions: dailyEntryActions)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("이동 기록")
        .tint(.mint)
        .overlay {
            if state.isLoading {
                ProgressView()
                    .controlSize(.large)
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                    .accessibilityLabel("처리 중")
            }
        }
        .sheet(item: detailBinding) { item in
            TripRecordingDetailSheet(
                item: item,
                isLoading: state.isLoading,
                close: actions.closeDetail,
                reportState: exposureReport.viewState,
                openReport: actions.openReport,
                retryReport: actions.retryReport,
                publicReferenceState: publicObservationReference.viewState,
                loadPublicReference: actions.loadPublicReference,
                retryPublicReference: actions.retryPublicReference,
                outdoorScenarioState: outdoorStationScenario.viewState,
                outdoorScenarioActions: outdoorStationScenario.actions,
                calculationHistory: calculationHistory,
                openCalculationHistory: actions.openCalculationHistory,
                saveOutdoorScenario: actions.saveOutdoorScenario,
                reuseCalculationHistory: actions.reuseCalculationHistory,
                openSegments: actions.openSegments,
                deleteConfirmationID: state.deleteTripConfirmationID,
                requestDelete: actions.requestDeleteTrip,
                cancelDelete: actions.cancelDeleteTrip,
                confirmDelete: actions.confirmDeleteTrip
            )
        }
        .sheet(isPresented: segmentEditorBinding) {
            TripSegmentEditorScreen(
                state: segmentEditor.viewState,
                actions: segmentEditor.actions,
                routeTemplates: routeTemplates
            )
        }
        .sheet(isPresented: routeTemplateManagementBinding) {
            TripRouteTemplateScreen(
                state: routeTemplates.viewState,
                actions: routeTemplates.actions
            )
        }
        .sheet(isPresented: dailyReportBinding(actions: dailyActions)) {
            TripDailyReportScreen(coordinator: dailyReport)
        }
        .sheet(item: deleteAllConfirmationBinding) { confirmation in
            TripDeleteAllConfirmationSheet(
                isLoading: state.isLoading,
                confirm: {
                    actionProvider().confirmDeleteAll(confirmation.id)
                },
                cancel: {
                    actionProvider().cancelDeleteAll(confirmation.id)
                }
            )
        }
    }

    private var detailBinding: Binding<TripRecordingItem?> {
        Binding(
            get: { state.detail },
            set: { newValue in
                if newValue == nil {
                    actions.closeDetail()
                }
            }
        )
    }

    private var deleteAllConfirmationBinding: Binding<TripDeleteAllConfirmationIdentity?> {
        Binding(
            get: {
                state.deleteAllConfirmationID.map(TripDeleteAllConfirmationIdentity.init)
            },
            set: { confirmation in
                guard confirmation == nil,
                      let confirmationID = state.deleteAllConfirmationID else { return }
                actionProvider().cancelDeleteAll(confirmationID)
            }
        )
    }

    private var segmentEditorBinding: Binding<Bool> {
        Binding(
            get: { segmentEditor.isPresented },
            set: { isPresented in
                if !isPresented { segmentEditor.actions.close() }
            }
        )
    }

    private var routeTemplateManagementBinding: Binding<Bool> {
        Binding(
            get: {
                routeTemplates.isPresented && routeTemplates.viewState.isManagementOnly
            },
            set: { isPresented in
                if !isPresented { routeTemplates.actions.close() }
            }
        )
    }

    private var statusCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "location.circle.fill")
                .font(.title2)
                .foregroundStyle(.mint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("위치 기록 상태")
                    .font(.headline)
                Text(state.gpsStatusText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("trip-gps-status")
            }

            Spacer(minLength: 0)
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private func errorCard(message: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
                .accessibilityHidden(true)

            Text(message)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            Button(state.isLoading ? "다시 확인" : "닫기", action: actions.dismissError)
                .font(.subheadline.weight(.semibold))
                .disabled(state.isLoading && state.errorMessage == nil)
                .accessibilityIdentifier("trip-error-dismiss")
        }
        .padding(16)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-error")
    }

    @ViewBuilder
    private var recordingCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let active = state.active {
                activeRecordingContent(active)
            } else {
                startRecordingContent
            }
        }
        .padding(20)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
    }

    private var startRecordingContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("새 이동 기록")
                    .font(.title3.weight(.bold))
                Text("위치 기록 또는 수동 기록 방식을 선택하세요.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            actionButton(
                title: "위치로 기록 시작",
                systemImage: "location.fill",
                identifier: "trip-start-gps",
                action: actions.startGPS
            )

            secondaryActionButton(
                title: "수동으로 기록 시작",
                systemImage: "hand.tap.fill",
                identifier: "trip-start-manual",
                action: actions.startManual
            )
        }
    }

    private func activeRecordingContent(_ item: TripRecordingItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.state.displayTitle)
                    .font(.title3.weight(.bold))
                Spacer()
                Text(item.recordingMode)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.mint)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.mint.opacity(0.12), in: Capsule())
            }

            VStack(alignment: .leading, spacing: 10) {
                metadataRow(label: "시작", value: item.startedAtText)
                metadataRow(label: "기록 시간", value: item.durationText)
                metadataRow(label: "기록 출처", value: item.captureOriginText)
                sampleSummary(item)
            }

            if item.state == .interrupted {
                actionButton(
                    title: "위치 기록 이어가기",
                    systemImage: "location.fill",
                    identifier: "trip-resume-gps",
                    action: actions.resumeGPS
                )
                secondaryActionButton(
                    title: "수동 기록 이어가기",
                    systemImage: "hand.tap.fill",
                    identifier: "trip-resume-manual",
                    action: actions.resumeManual
                )
            }

            Button(action: actions.end) {
                Label("기록 종료", systemImage: "stop.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .foregroundStyle(.red)
            .disabled(state.isLoading)
            .accessibilityIdentifier("trip-end")
        }
    }

    private func sampleSummary(_ item: TripRecordingItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.sampleCount == 0 ? "위치 표본 없음" : "위치 표본 \(item.sampleCount)개")
                .font(.subheadline.weight(.semibold))
            if item.gapCount > 0 {
                Text("기록 공백 \(item.gapCount)개")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("trip-sample-count")
    }

    private func historySection(actions: TripRecordingActions) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: actions.openDailyReport) {
                Label("하루 이동 리포트", systemImage: "calendar.badge.clock")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.isLoading || calculationHistory.isInteractionLocked)
            .accessibilityIdentifier("trip-daily-report-open")

            HStack {
                Text("지난 기록")
                    .font(.title3.weight(.bold))
                Spacer()
                Button("반복 경로", action: actions.openRouteTemplates)
                    .font(.subheadline.weight(.semibold))
                    .disabled(state.isLoading)
                    .accessibilityIdentifier("trip-route-templates-open")
                Button("모두 삭제", role: .destructive, action: actions.requestDeleteAll)
                    .font(.subheadline.weight(.semibold))
                    .disabled(state.isLoading)
                    .accessibilityIdentifier("trip-delete-all")
            }

            if state.trips.isEmpty {
                Text("아직 저장된 이동 기록이 없습니다.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(state.trips) { item in
                        Button {
                            actions.selectTrip(item.id)
                        } label: {
                            TripRecordingRow(item: item)
                        }
                        .buttonStyle(.plain)
                        .disabled(state.isLoading)
                        .accessibilityIdentifier("trip-row-\(item.id)")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-list")
    }

    private func dailyReportBinding(actions: TripDailyReportActions) -> Binding<Bool> {
        Binding(
            get: { dailyReport.viewState.isPresented },
            set: { presented in
                if !presented { actions.close() }
            }
        )
    }

    private func actionButton(
        title: String,
        systemImage: String,
        identifier: String,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(.mint)
        .disabled(state.isLoading)
        .accessibilityIdentifier(identifier)
    }

    private func secondaryActionButton(
        title: String,
        systemImage: String,
        identifier: String,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(state.isLoading)
        .accessibilityIdentifier(identifier)
    }

    private func metadataRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.trailing)
        }
    }
}

private struct TripDeleteAllConfirmationIdentity: Identifiable, Equatable {
    let id: UInt64
}

@MainActor
private struct TripDeleteAllConfirmationSheet: View {
    let isLoading: Bool
    let confirm: @MainActor () -> Void
    let cancel: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "trash.circle.fill")
                .font(.system(size: 38))
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text("모든 기록을 삭제할까요?")
                .font(.title2.bold())
            Text("이동 기록, 구간, 저장한 계산 이력과 반복 경로가 모두 삭제됩니다. 삭제한 내용은 되돌릴 수 없습니다.")
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("모든 기록 삭제", role: .destructive, action: confirm)
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .frame(maxWidth: .infinity)
                .disabled(isLoading)
                .accessibilityIdentifier("trip-delete-all-confirm")
            Button("취소", action: cancel)
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
                .disabled(isLoading)
                .accessibilityIdentifier("trip-delete-all-cancel")
        }
        .padding(24)
        .presentationDetents([.height(340)])
        .presentationDragIndicator(.visible)
    }
}

private struct TripRecordingRow: View {
    let item: TripRecordingItem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.startedAtText)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer(minLength: 12)
                Text(item.state.displayTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(item.state.displayColor)
            }

            HStack(spacing: 8) {
                Text(item.recordingMode)
                Text("·")
                    .accessibilityHidden(true)
                Text(item.durationText)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            Text("기록 출처: \(item.captureOriginText)")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(item.sampleCount == 0 ? "위치 표본 없음" : "위치 표본 \(item.sampleCount)개")
                .font(.caption.weight(.medium))
                .foregroundStyle(item.sampleCount == 0 ? Color.secondary : Color.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("기록 상세 보기")
    }
}

@MainActor
private struct TripRecordingDetailSheet: View {
    let item: TripRecordingItem
    let isLoading: Bool
    let close: @MainActor () -> Void
    let reportState: TripExposureReportViewState
    let openReport: @MainActor (String) -> Void
    let retryReport: @MainActor () -> Void
    let publicReferenceState: TripPublicObservationReferenceViewState
    let loadPublicReference: @MainActor (String) -> Void
    let retryPublicReference: @MainActor () -> Void
    let outdoorScenarioState: TripOutdoorStationScenarioViewState
    let outdoorScenarioActions: TripOutdoorStationScenarioActions
    @ObservedObject var calculationHistory: TripCalculationHistoryCoordinator
    let openCalculationHistory: @MainActor (String) -> Void
    let saveOutdoorScenario: @MainActor (String) -> Void
    let reuseCalculationHistory: @MainActor (String) -> Void
    let openSegments: @MainActor (String) -> Void
    let deleteConfirmationID: String?
    let requestDelete: @MainActor (String) -> Void
    let cancelDelete: @MainActor () -> Void
    let confirmDelete: @MainActor () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    detailCard
                    if item.canEditSegments {
                        segmentCard
                    }
                    reportCard
                    if reportState.status == .ready {
                        publicReferenceCard
                    }
                    if outdoorScenarioState.status != .idle {
                        outdoorScenarioCard
                    }
                    calculationHistoryCard
                    deleteCard
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("기록 상세")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기", action: close)
                        .disabled(isLoading)
                        .accessibilityIdentifier("trip-detail-close")
                }
            }
        }
        .tint(.mint)
        .interactiveDismissDisabled(isLoading || calculationHistory.isInteractionLocked)
        .accessibilityIdentifier("trip-detail")
        .sheet(isPresented: calculationHistoryBinding) {
            TripCalculationHistoryScreen(
                state: calculationHistory.viewState,
                actions: calculationHistory.actions,
                reuse: reuseCalculationHistory
            )
        }
    }

    private var segmentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("이동 구간")
                .font(.headline)
            Text("환경과 활동을 사용자가 확인한 시간만 입력하며, 나머지는 미확인으로 보존합니다.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("구간 확인 및 편집") {
                openSegments(item.id)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isLoading)
            .accessibilityIdentifier("trip-segments-open")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private var detailCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            detailRow(label: "상태", value: item.state.displayTitle)
            detailRow(label: "기록 방식", value: item.recordingMode)
            detailRow(label: "시작", value: item.startedAtText)
            if let endedAtText = item.endedAtText {
                detailRow(label: "종료", value: endedAtText)
            }
            detailRow(label: "기록 시간", value: item.durationText)
            detailRow(label: "기록 출처", value: item.captureOriginText)
            detailRow(
                label: "위치 표본",
                value: item.sampleCount == 0 ? "없음" : "\(item.sampleCount)개"
            )
            detailRow(label: "기록 공백", value: "\(item.gapCount)개")
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private var reportCard: some View {
        TripExposureReportScreen(
            state: reportState,
            isInteractionDisabled: isLoading,
            open: { openReport(item.id) },
            retry: retryReport
        )
    }

    private var publicReferenceCard: some View {
        TripPublicObservationReferenceScreen(
            state: publicReferenceState,
            isInteractionDisabled: isLoading,
            load: { loadPublicReference(item.id) },
            retry: retryPublicReference
        )
    }

    private var outdoorScenarioCard: some View {
        TripOutdoorStationScenarioScreen(
            state: outdoorScenarioState,
            actions: outdoorScenarioActions,
            isInteractionDisabled: isLoading || calculationHistory.isInteractionLocked,
            saveResult: { saveOutdoorScenario(item.id) }
        )
    }

    private var calculationHistoryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("계산 이력")
                .font(.headline)
            Text("명시적으로 저장한 관측소 기반 계산을 다시 확인하거나, 이전 입력을 현재 구간에서 다시 확인할 수 있습니다.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("계산 이력 보기") {
                openCalculationHistory(item.id)
            }
            .buttonStyle(.bordered)
            .disabled(isLoading || calculationHistory.isInteractionLocked)
            .accessibilityIdentifier("trip-calculation-history-open")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private var calculationHistoryBinding: Binding<Bool> {
        Binding(
            get: { calculationHistory.viewState.isPresented },
            set: { presented in
                if !presented { calculationHistory.actions.close() }
            }
        )
    }

    private var deleteCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if deleteConfirmationID == item.id {
                Text("이 기록을 삭제할까요?")
                    .font(.headline)
                Text("이 이동의 위치, 구간과 저장한 계산 이력도 삭제됩니다. 독립적으로 저장한 반복 경로는 유지됩니다.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                HStack {
                    Button("취소", action: cancelDelete)
                    .buttonStyle(.bordered)
                    .disabled(isLoading)

                    Button("삭제", role: .destructive, action: confirmDelete)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(isLoading)
                    .accessibilityIdentifier("trip-delete-confirm")
                }
            } else {
                Button("이 기록 삭제", role: .destructive) {
                    requestDelete(item.id)
                }
                .buttonStyle(.bordered)
                .disabled(isLoading)
                .accessibilityIdentifier("trip-delete-\(item.id)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.trailing)
        }
    }
}

private extension TripState {
    var displayTitle: String {
        switch self {
        case .recording:
            return "기록 중"
        case .interrupted:
            return "기록 중단됨"
        case .completed:
            return "완료"
        }
    }

    var displayColor: Color {
        switch self {
        case .recording:
            return .mint
        case .interrupted:
            return .orange
        case .completed:
            return .secondary
        }
    }
}
