import SwiftUI
import TripCore

struct TripSegmentEditorViewState: Equatable {
    let tripId: String
    let tripRangeText: String
    let totalDurationText: String
    let confirmedDurationText: String
    let unknownDurationText: String
    let knownEnvironmentDurationText: String
    let knownActivityDurationText: String
    let revisionText: String
    let confirmedSegments: [TripSegmentEditorItem]
    let timeline: [TripSegmentTimelineItem]
    let draft: TripSegmentDraftState?
    let hasUnsavedChanges: Bool
    let isSaving: Bool
    let isAwaitingSaveConfirmation: Bool
    let importedTemplateNotice: String?
    let isImportedTemplateDraft: Bool
    let validationMessage: String?
    let errorMessage: String?

    init(
        tripId: String,
        tripRangeText: String,
        totalDurationText: String,
        confirmedDurationText: String,
        unknownDurationText: String,
        knownEnvironmentDurationText: String = "—",
        knownActivityDurationText: String = "—",
        revisionText: String,
        confirmedSegments: [TripSegmentEditorItem] = [],
        timeline: [TripSegmentTimelineItem] = [],
        draft: TripSegmentDraftState? = nil,
        hasUnsavedChanges: Bool = false,
        isSaving: Bool = false,
        isAwaitingSaveConfirmation: Bool = false,
        importedTemplateNotice: String? = nil,
        isImportedTemplateDraft: Bool = false,
        validationMessage: String? = nil,
        errorMessage: String? = nil
    ) {
        self.tripId = tripId
        self.tripRangeText = tripRangeText
        self.totalDurationText = totalDurationText
        self.confirmedDurationText = confirmedDurationText
        self.unknownDurationText = unknownDurationText
        self.knownEnvironmentDurationText = knownEnvironmentDurationText
        self.knownActivityDurationText = knownActivityDurationText
        self.revisionText = revisionText
        self.confirmedSegments = confirmedSegments
        self.timeline = timeline
        self.draft = draft
        self.hasUnsavedChanges = hasUnsavedChanges
        self.isSaving = isSaving
        self.isAwaitingSaveConfirmation = isAwaitingSaveConfirmation
        self.importedTemplateNotice = importedTemplateNotice
        self.isImportedTemplateDraft = isImportedTemplateDraft
        self.validationMessage = validationMessage
        self.errorMessage = errorMessage
    }
}

struct TripSegmentEditorItem: Equatable, Identifiable {
    let id: String
    let startText: String
    let endText: String
    let durationText: String
    let environmentText: String
    let activityText: String
    let routeText: String
    let sourceText: String
    let isTransfer: Bool

    init(
        id: String,
        startText: String,
        endText: String,
        durationText: String,
        environmentText: String,
        activityText: String,
        routeText: String = "",
        sourceText: String,
        isTransfer: Bool = false
    ) {
        self.id = id
        self.startText = startText
        self.endText = endText
        self.durationText = durationText
        self.environmentText = environmentText
        self.activityText = activityText
        self.routeText = routeText
        self.sourceText = sourceText
        self.isTransfer = isTransfer
    }
}

struct TripSegmentTimelineItem: Equatable, Identifiable {
    let id: String
    let startText: String
    let endText: String
    let durationText: String
    let environmentText: String
    let activityText: String
    let sourceText: String

    init(
        id: String,
        startText: String,
        endText: String,
        durationText: String,
        environmentText: String,
        activityText: String,
        sourceText: String
    ) {
        self.id = id
        self.startText = startText
        self.endText = endText
        self.durationText = durationText
        self.environmentText = environmentText
        self.activityText = activityText
        self.sourceText = sourceText
    }
}

struct TripSegmentDraftState: Equatable {
    let id: String
    let isNew: Bool
    let startedAt: Date
    let endedAt: Date
    let tripStartedAt: Date
    let tripEndedAt: Date
    let environment: TripSegmentEnvironment
    let activity: TripSegmentActivity
    let lineLabel: String
    let originStationLabel: String
    let destinationStationLabel: String
    let isTransfer: Bool

    init(
        id: String,
        isNew: Bool,
        startedAt: Date,
        endedAt: Date,
        tripStartedAt: Date,
        tripEndedAt: Date,
        environment: TripSegmentEnvironment,
        activity: TripSegmentActivity,
        lineLabel: String = "",
        originStationLabel: String = "",
        destinationStationLabel: String = "",
        isTransfer: Bool = false
    ) {
        self.id = id
        self.isNew = isNew
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.tripStartedAt = tripStartedAt
        self.tripEndedAt = tripEndedAt
        self.environment = environment
        self.activity = activity
        self.lineLabel = lineLabel
        self.originStationLabel = originStationLabel
        self.destinationStationLabel = destinationStationLabel
        self.isTransfer = isTransfer
    }
}

@MainActor
struct TripSegmentEditorActions {
    let close: () -> Void
    let beginAdd: () -> Void
    let beginEdit: (String) -> Void
    let deleteDraftSegment: (String) -> Void
    let cancelSegmentDraft: () -> Void
    let setDraftStartedAt: (Date) -> Void
    let setDraftEndedAt: (Date) -> Void
    let setDraftEnvironment: (TripSegmentEnvironment) -> Void
    let setDraftActivity: (TripSegmentActivity) -> Void
    let setDraftLineLabel: (String) -> Void
    let setDraftOriginStationLabel: (String) -> Void
    let setDraftDestinationStationLabel: (String) -> Void
    let setDraftIsTransfer: (Bool) -> Void
    let applySegmentDraft: () -> Void
    let saveSnapshot: () -> Void
    let openRouteTemplates: () -> Void
    let retryPendingSave: () -> Void
    let discardChanges: () -> Void
    let dismissError: () -> Void

    init(
        close: @escaping () -> Void = {},
        beginAdd: @escaping () -> Void = {},
        beginEdit: @escaping (String) -> Void = { _ in },
        deleteDraftSegment: @escaping (String) -> Void = { _ in },
        cancelSegmentDraft: @escaping () -> Void = {},
        setDraftStartedAt: @escaping (Date) -> Void = { _ in },
        setDraftEndedAt: @escaping (Date) -> Void = { _ in },
        setDraftEnvironment: @escaping (TripSegmentEnvironment) -> Void = { _ in },
        setDraftActivity: @escaping (TripSegmentActivity) -> Void = { _ in },
        setDraftLineLabel: @escaping (String) -> Void = { _ in },
        setDraftOriginStationLabel: @escaping (String) -> Void = { _ in },
        setDraftDestinationStationLabel: @escaping (String) -> Void = { _ in },
        setDraftIsTransfer: @escaping (Bool) -> Void = { _ in },
        applySegmentDraft: @escaping () -> Void = {},
        saveSnapshot: @escaping () -> Void = {},
        openRouteTemplates: @escaping () -> Void = {},
        retryPendingSave: @escaping () -> Void = {},
        discardChanges: @escaping () -> Void = {},
        dismissError: @escaping () -> Void = {}
    ) {
        self.close = close
        self.beginAdd = beginAdd
        self.beginEdit = beginEdit
        self.deleteDraftSegment = deleteDraftSegment
        self.cancelSegmentDraft = cancelSegmentDraft
        self.setDraftStartedAt = setDraftStartedAt
        self.setDraftEndedAt = setDraftEndedAt
        self.setDraftEnvironment = setDraftEnvironment
        self.setDraftActivity = setDraftActivity
        self.setDraftLineLabel = setDraftLineLabel
        self.setDraftOriginStationLabel = setDraftOriginStationLabel
        self.setDraftDestinationStationLabel = setDraftDestinationStationLabel
        self.setDraftIsTransfer = setDraftIsTransfer
        self.applySegmentDraft = applySegmentDraft
        self.saveSnapshot = saveSnapshot
        self.openRouteTemplates = openRouteTemplates
        self.retryPendingSave = retryPendingSave
        self.discardChanges = discardChanges
        self.dismissError = dismissError
    }
}

@MainActor
struct TripSegmentEditorScreen: View {
    let state: TripSegmentEditorViewState
    let actions: TripSegmentEditorActions
    @ObservedObject var routeTemplates: TripRouteTemplateCoordinator

    @State private var discardIntent: DiscardIntent?

    init(
        state: TripSegmentEditorViewState,
        actions: TripSegmentEditorActions,
        routeTemplates: TripRouteTemplateCoordinator
    ) {
        self.state = state
        self.actions = actions
        self.routeTemplates = routeTemplates
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    summaryCard

                    if let message = state.errorMessage {
                        errorCard(message)
                    }

                    if let notice = state.importedTemplateNotice {
                        Text(notice)
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                            .accessibilityIdentifier("trip-route-template-import-notice")
                    }

                    if let draft = state.draft {
                        draftCard(draft)
                    }

                    confirmedSection
                    timelineSection
                    doseNotice
                    saveControls
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("구간 확인")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기", action: requestClose)
                        .disabled(state.isSaving || state.isAwaitingSaveConfirmation)
                        .accessibilityIdentifier("trip-segment-close")
                }
            }
        }
        .tint(.mint)
        .interactiveDismissDisabled(
            state.hasUnsavedChanges || state.isSaving || state.isAwaitingSaveConfirmation
        )
        .sheet(isPresented: routeTemplateBinding) {
            TripRouteTemplateScreen(
                state: routeTemplates.viewState,
                actions: routeTemplates.actions
            )
        }
        .overlay {
            if state.isSaving {
                ProgressView("저장 중")
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .confirmationDialog(
            discardIntent == .close ? "변경사항을 버리고 닫을까요?" : "변경사항을 버릴까요?",
            isPresented: Binding(
                get: { discardIntent != nil },
                set: { if !$0 { discardIntent = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("변경사항 버리기", role: .destructive, action: confirmDiscard)
                .accessibilityIdentifier("trip-segment-discard-confirm")
            Button("계속 편집", role: .cancel) {
                discardIntent = nil
            }
        } message: {
            Text("저장하지 않은 구간 수정은 복구할 수 없습니다.")
        }
        .accessibilityIdentifier("trip-segment-editor")
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(state.tripRangeText)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                durationMetric(
                    title: "전체",
                    value: state.totalDurationText,
                    identifier: "trip-segment-total-duration"
                )
                durationMetric(
                    title: "입력 구간",
                    value: state.confirmedDurationText,
                    identifier: "trip-segment-confirmed-duration"
                )
                durationMetric(
                    title: "미지정 시간",
                    value: state.unknownDurationText,
                    identifier: "trip-segment-unknown-duration"
                )
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("\(state.isImportedTemplateDraft ? "환경 입력 시간" : "환경 확인 시간") \(state.knownEnvironmentDurationText)")
                    .accessibilityIdentifier("trip-segment-known-environment-duration")
                Text("\(state.isImportedTemplateDraft ? "활동 입력 시간" : "활동 확인 시간") \(state.knownActivityDurationText)")
                    .accessibilityIdentifier("trip-segment-known-activity-duration")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            Text(state.revisionText)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("입력하지 않은 시간은 미확인으로 남습니다. 구간 확인은 위치 원자료나 기록 공백을 복구하지 않습니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-segment-summary")
    }

    private func durationMetric(title: String, value: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.bold))
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.mint.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private func errorCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text(message)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(
                state.isAwaitingSaveConfirmation ? "저장 다시 확인" : "닫기",
                action: state.isAwaitingSaveConfirmation
                    ? actions.retryPendingSave
                    : actions.dismissError
            )
                .disabled(state.isSaving)
                .accessibilityIdentifier("trip-segment-error-dismiss")
        }
        .padding(16)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-segment-error")
    }

    private var confirmedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("입력한 구간")
                    .font(.title3.weight(.bold))
                Spacer()
                Button {
                    actions.beginAdd()
                } label: {
                    Label("구간 추가", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    state.isSaving || state.isAwaitingSaveConfirmation || state.draft != nil
                )
                .accessibilityIdentifier("trip-segment-add")
            }

            Button {
                actions.openRouteTemplates()
            } label: {
                Label("반복 경로", systemImage: "bookmark")
            }
            .buttonStyle(.bordered)
            .disabled(state.isSaving || state.isAwaitingSaveConfirmation)
            .accessibilityIdentifier("trip-route-templates-open")

            if state.confirmedSegments.isEmpty {
                Text("입력한 구간이 없습니다. 이동 전체가 미지정 시간으로 남습니다.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            } else {
                ForEach(state.confirmedSegments) { item in
                    confirmedRow(item)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-segment-confirmed-list")
    }

    private var routeTemplateBinding: Binding<Bool> {
        Binding(
            get: {
                routeTemplates.isPresented && !routeTemplates.viewState.isManagementOnly
            },
            set: { isPresented in
                if !isPresented { routeTemplates.actions.close() }
            }
        )
    }

    private func confirmedRow(_ item: TripSegmentEditorItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(item.startText) – \(item.endText)")
                    .font(.headline)
                Spacer(minLength: 8)
                Text(item.durationText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            Label("환경 · \(item.environmentText)", systemImage: "cloud")
            Label("활동 · \(item.activityText)", systemImage: "figure.walk")

            if !item.routeText.isEmpty {
                Label(item.routeText, systemImage: "tram.fill")
                    .accessibilityLabel("선택 노선과 역 \(item.routeText)")
            }
            if item.isTransfer {
                Label("환승 구간", systemImage: "arrow.triangle.swap")
                    .foregroundStyle(.orange)
            }

            Text(item.sourceText)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button("수정") {
                    actions.beginEdit(item.id)
                }
                .buttonStyle(.bordered)
                .disabled(
                    state.isSaving || state.isAwaitingSaveConfirmation || state.draft != nil
                )
                .accessibilityIdentifier("trip-segment-edit-\(item.id)")

                Button("삭제", role: .destructive) {
                    actions.deleteDraftSegment(item.id)
                }
                .buttonStyle(.bordered)
                .disabled(
                    state.isSaving || state.isAwaitingSaveConfirmation || state.draft != nil
                )
                .accessibilityIdentifier("trip-segment-delete-\(item.id)")
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-segment-row-\(item.id)")
    }

    private var timelineSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("전체 시간축")
                .font(.title3.weight(.bold))

            ForEach(state.timeline) { item in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(item.startText) – \(item.endText)")
                            .font(.subheadline.weight(.semibold))
                        Spacer(minLength: 8)
                        Text(item.durationText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("환경 \(item.environmentText) · 활동 \(item.activityText)")
                        .font(.subheadline)
                    Text(item.sourceText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(
                    item.sourceText.contains("미확인")
                        ? Color.orange.opacity(0.08)
                        : Color.mint.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 14)
                )
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("trip-segment-timeline-\(item.id)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-segment-timeline")
    }

    private var doseNotice: some View {
        Text("흡입량 미산정 — 농도와 환기량 자료가 아직 연결되지 않았습니다.")
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color.mint.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
            .accessibilityIdentifier("trip-segment-dose-unavailable")
    }

    private var saveControls: some View {
        VStack(spacing: 10) {
            Button(action: actions.saveSnapshot) {
                Label("구간 저장", systemImage: "checkmark.circle.fill")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(
                state.isSaving || state.isAwaitingSaveConfirmation
                    || state.draft != nil || !state.hasUnsavedChanges
            )
            .accessibilityIdentifier("trip-segment-save")

            Button("변경사항 버리기", role: .destructive) {
                discardIntent = .stay
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(
                state.isSaving || state.isAwaitingSaveConfirmation || !state.hasUnsavedChanges
            )
            .accessibilityIdentifier("trip-segment-discard")
        }
    }

    private func draftCard(_ draft: TripSegmentDraftState) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.isNew ? "새 구간" : "구간 수정")
                .font(.title3.weight(.bold))

            timeEditor(
                title: "시작",
                value: Binding(
                    get: { draft.startedAt },
                    set: { actions.setDraftStartedAt($0) }
                ),
                range: draft.tripStartedAt...draft.tripEndedAt,
                idPrefix: "trip-segment-start"
            )

            timeEditor(
                title: "끝",
                value: Binding(
                    get: { draft.endedAt },
                    set: { actions.setDraftEndedAt($0) }
                ),
                range: draft.tripStartedAt...draft.tripEndedAt,
                idPrefix: "trip-segment-end"
            )

            Picker(
                "환경",
                selection: Binding(
                    get: { draft.environment },
                    set: { actions.setDraftEnvironment($0) }
                )
            ) {
                ForEach(TripSegmentEnvironment.allCases, id: \.self) { environment in
                    Text(environment.editorTitle).tag(environment)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("trip-segment-environment")

            Picker(
                "활동",
                selection: Binding(
                    get: { draft.activity },
                    set: { actions.setDraftActivity($0) }
                )
            ) {
                ForEach(TripSegmentActivity.allCases, id: \.self) { activity in
                    Text(activity.editorTitle).tag(activity)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("trip-segment-activity")

            TextField(
                "노선 (선택)",
                text: Binding(
                    get: { draft.lineLabel },
                    set: { actions.setDraftLineLabel($0) }
                )
            )
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("trip-segment-line")

            TextField(
                "출발역 (선택)",
                text: Binding(
                    get: { draft.originStationLabel },
                    set: { actions.setDraftOriginStationLabel($0) }
                )
            )
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("trip-segment-origin")

            TextField(
                "도착역 (선택)",
                text: Binding(
                    get: { draft.destinationStationLabel },
                    set: { actions.setDraftDestinationStationLabel($0) }
                )
            )
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("trip-segment-destination")

            Toggle(
                "환승 구간",
                isOn: Binding(
                    get: { draft.isTransfer },
                    set: { actions.setDraftIsTransfer($0) }
                )
            )
            .accessibilityIdentifier("trip-segment-transfer")

            if let message = state.validationMessage {
                Text(message)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("trip-segment-validation")
            }

            HStack {
                Button("편집 취소", action: actions.cancelSegmentDraft)
                    .buttonStyle(.bordered)
                    .disabled(state.isSaving)
                    .accessibilityIdentifier("trip-segment-cancel")

                Button("구간 반영", action: actions.applySegmentDraft)
                    .buttonStyle(.borderedProminent)
                    .disabled(state.isSaving)
                    .accessibilityIdentifier("trip-segment-apply")
            }
        }
        .disabled(state.isSaving || state.isAwaitingSaveConfirmation)
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-segment-draft")
    }

    private func timeEditor(
        title: String,
        value: Binding<Date>,
        range: ClosedRange<Date>,
        idPrefix: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)

            DatePicker(
                "날짜",
                selection: value,
                in: range,
                displayedComponents: .date
            )
            .accessibilityIdentifier("\(idPrefix)-date")

            DatePicker(
                "시각",
                selection: value,
                in: range,
                displayedComponents: [.hourAndMinute]
            )
            .accessibilityIdentifier("\(idPrefix)-time")

            Stepper(
                "초 \(calendar.component(.second, from: value.wrappedValue))",
                value: Binding(
                    get: { calendar.component(.second, from: value.wrappedValue) },
                    set: { second in
                        value.wrappedValue = replacingSecond(
                            in: value.wrappedValue,
                            with: second
                        )
                    }
                ),
                in: 0...59
            )
            .accessibilityIdentifier("\(idPrefix)-second")
        }
        .padding(14)
        .background(Color.mint.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul") ?? .current
        return calendar
    }

    private func replacingSecond(in date: Date, with second: Int) -> Date {
        calendar.date(bySetting: .second, value: second, of: date) ?? date
    }

    private func requestClose() {
        if state.hasUnsavedChanges {
            discardIntent = .close
        } else {
            actions.close()
        }
    }

    private func confirmDiscard() {
        let shouldClose = discardIntent == .close
        discardIntent = nil
        actions.discardChanges()
        if shouldClose {
            actions.close()
        }
    }

    private enum DiscardIntent: Equatable {
        case close
        case stay
    }
}

private extension TripSegmentEnvironment {
    var editorTitle: String {
        switch rawValue {
        case "outdoor": "실외"
        case "subway_platform": "지하철 승강장"
        case "subway_car": "지하철 객차"
        case "unknown": "미확인"
        default: rawValue
        }
    }
}

private extension TripSegmentActivity {
    var editorTitle: String {
        switch rawValue {
        case "walking": "걷기"
        case "running": "달리기"
        case "resting": "휴식"
        case "riding": "탑승"
        case "unknown": "미확인"
        default: rawValue
        }
    }
}
