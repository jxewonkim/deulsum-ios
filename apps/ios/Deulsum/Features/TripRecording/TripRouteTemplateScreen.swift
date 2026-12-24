import SwiftUI

struct TripRouteTemplateViewState: Equatable {
    let isManagementOnly: Bool
    let templateName: String
    let templates: [TripRouteTemplateItem]
    let targetDurationText: String?
    let canCreateFromStoredSegments: Bool
    let createUnavailableText: String?
    let pendingApply: TripRouteTemplateItem?
    let pendingDelete: TripRouteTemplateItem?
    let pendingDeleteConfirmationID: UInt64?
    let isLoading: Bool
    let isAwaitingExactRetry: Bool
    let retryButtonText: String
    let errorMessage: String?

    init(
        isManagementOnly: Bool = true,
        templateName: String = "",
        templates: [TripRouteTemplateItem] = [],
        targetDurationText: String? = nil,
        canCreateFromStoredSegments: Bool = false,
        createUnavailableText: String? = nil,
        pendingApply: TripRouteTemplateItem? = nil,
        pendingDelete: TripRouteTemplateItem? = nil,
        pendingDeleteConfirmationID: UInt64? = nil,
        isLoading: Bool = false,
        isAwaitingExactRetry: Bool = false,
        retryButtonText: String = "다시 시도",
        errorMessage: String? = nil
    ) {
        self.isManagementOnly = isManagementOnly
        self.templateName = templateName
        self.templates = templates
        self.targetDurationText = targetDurationText
        self.canCreateFromStoredSegments = canCreateFromStoredSegments
        self.createUnavailableText = createUnavailableText
        self.pendingApply = pendingApply
        self.pendingDelete = pendingDelete
        self.pendingDeleteConfirmationID = pendingDeleteConfirmationID
        self.isLoading = isLoading
        self.isAwaitingExactRetry = isAwaitingExactRetry
        self.retryButtonText = retryButtonText
        self.errorMessage = errorMessage
    }
}

struct TripRouteTemplateItem: Equatable, Identifiable {
    let id: String
    let name: String
    let sourceDurationText: String
    let segmentCountText: String
    let createdAtText: String
}

@MainActor
struct TripRouteTemplateActions {
    let close: () -> Void
    let setTemplateName: (String) -> Void
    let create: () -> Void
    let requestApply: (String) -> Void
    let confirmApply: () -> Void
    let cancelApply: () -> Void
    let requestDelete: (String) -> Void
    let confirmDelete: (UInt64, String) -> Void
    let cancelDelete: (UInt64, String) -> Void
    let retryPendingOperation: () -> Void
    let dismissError: () -> Void

    init(
        close: @escaping () -> Void = {},
        setTemplateName: @escaping (String) -> Void = { _ in },
        create: @escaping () -> Void = {},
        requestApply: @escaping (String) -> Void = { _ in },
        confirmApply: @escaping () -> Void = {},
        cancelApply: @escaping () -> Void = {},
        requestDelete: @escaping (String) -> Void = { _ in },
        confirmDelete: @escaping (UInt64, String) -> Void = { _, _ in },
        cancelDelete: @escaping (UInt64, String) -> Void = { _, _ in },
        retryPendingOperation: @escaping () -> Void = {},
        dismissError: @escaping () -> Void = {}
    ) {
        self.close = close
        self.setTemplateName = setTemplateName
        self.create = create
        self.requestApply = requestApply
        self.confirmApply = confirmApply
        self.cancelApply = cancelApply
        self.requestDelete = requestDelete
        self.confirmDelete = confirmDelete
        self.cancelDelete = cancelDelete
        self.retryPendingOperation = retryPendingOperation
        self.dismissError = dismissError
    }
}

@MainActor
struct TripRouteTemplateScreen: View {
    let state: TripRouteTemplateViewState
    let actions: TripRouteTemplateActions

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    explanationCard
                    if let error = state.errorMessage { errorCard(error) }
                    if !state.isManagementOnly { createCard }
                    templateList
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("반복 경로")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기", action: actions.close)
                        .disabled(state.isLoading || state.isAwaitingExactRetry)
                        .accessibilityIdentifier("trip-route-template-close")
                }
            }
        }
        .tint(.mint)
        .interactiveDismissDisabled(state.isLoading || state.isAwaitingExactRetry)
        .overlay {
            if state.isLoading {
                ProgressView("확인 중")
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .confirmationDialog(
            "이 반복 경로로 현재 편집 구간 전체를 교체할까요?",
            isPresented: applyBinding,
            titleVisibility: .visible
        ) {
            Button("초안 교체", role: .destructive, action: actions.confirmApply)
                .accessibilityIdentifier("trip-route-template-apply-confirm")
            Button("취소", role: .cancel, action: actions.cancelApply)
        } message: {
            if let item = state.pendingApply {
                Text("\(item.name) · \(item.segmentCountText). 기존 편집 내용은 교체되며, 불러온 뒤 시간을 확인하고 별도로 저장해야 합니다.")
            }
        }
        .sheet(item: deleteConfirmationBinding) { confirmation in
            TripRouteTemplateDeleteConfirmationSheet(
                confirm: {
                    actions.confirmDelete(confirmation.id, confirmation.templateID)
                },
                cancel: {
                    actions.cancelDelete(confirmation.id, confirmation.templateID)
                }
            )
        }
        .accessibilityIdentifier("trip-route-template-screen")
    }

    private var explanationCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(state.isManagementOnly ? "저장한 반복 경로 관리" : "저장한 구간 다시 사용")
                .font(.headline)
            if let targetDuration = state.targetDurationText {
                Text("현재 이동 전체 시간 \(targetDuration)")
                    .font(.subheadline.weight(.semibold))
            }
            Text("저장한 구간 시간을 그대로 불러옵니다. 이번 이동에 맞게 시간을 확인해 주세요.")
                .font(.subheadline)
            Text("반복 경로는 원 이동을 삭제해도 남습니다. 모든 기록 삭제에서는 함께 제거됩니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.mint.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("trip-route-template-ownership")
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
                state.isAwaitingExactRetry ? state.retryButtonText : "닫기",
                action: state.isAwaitingExactRetry
                    ? actions.retryPendingOperation
                    : actions.dismissError
            )
            .disabled(state.isLoading)
            .accessibilityIdentifier(
                state.isAwaitingExactRetry
                    ? "trip-route-template-error-retry"
                    : "trip-route-template-error-dismiss"
            )
        }
        .padding(16)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-route-template-error")
    }

    private var createCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("현재 저장 구간을 등록")
                .font(.headline)
            TextField(
                "반복 경로 이름",
                text: Binding(get: { state.templateName }, set: { actions.setTemplateName($0) })
            )
            .textFieldStyle(.roundedBorder)
            .disabled(state.isLoading || state.isAwaitingExactRetry)
            .accessibilityIdentifier("trip-route-template-name")

            Button(action: actions.create) {
                Label("반복 경로로 저장", systemImage: "bookmark.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(
                state.isLoading || state.isAwaitingExactRetry
                    || !state.canCreateFromStoredSegments || state.templateName.isEmpty
            )
            .accessibilityIdentifier("trip-route-template-create")

            if let reason = state.createUnavailableText {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text("화면에 저장된 최신 구간만 복사합니다. 편집 중인 변경은 먼저 구간 저장을 마쳐 주세요.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var templateList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("저장한 경로")
                .font(.title3.weight(.bold))
            if state.templates.isEmpty {
                Text("저장한 반복 경로가 없습니다.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("trip-route-template-empty")
            } else {
                ForEach(state.templates) { item in templateRow(item) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-route-template-list")
    }

    private func templateRow(_ item: TripRouteTemplateItem) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(item.name)
                .font(.headline)
            Text("기준 시간 \(item.sourceDurationText) · \(item.segmentCountText)")
                .font(.subheadline)
            Text("등록 \(item.createdAtText)")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                if !state.isManagementOnly {
                    Button("초안에 불러오기") { actions.requestApply(item.id) }
                        .buttonStyle(.borderedProminent)
                        .disabled(state.isLoading || state.isAwaitingExactRetry)
                        .accessibilityIdentifier("trip-route-template-apply-\(item.id)")
                }
                Button("삭제", role: .destructive) { actions.requestDelete(item.id) }
                    .buttonStyle(.bordered)
                    .disabled(state.isLoading || state.isAwaitingExactRetry)
                    .accessibilityIdentifier("trip-route-template-delete-\(item.id)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-route-template-row-\(item.id)")
    }

    private var applyBinding: Binding<Bool> {
        Binding(
            get: { state.pendingApply != nil },
            set: { if !$0 { actions.cancelApply() } }
        )
    }

    private var deleteConfirmationBinding: Binding<TripRouteTemplateDeleteConfirmationIdentity?> {
        Binding(
            get: {
                guard let confirmationID = state.pendingDeleteConfirmationID,
                      let templateID = state.pendingDelete?.id else { return nil }
                return TripRouteTemplateDeleteConfirmationIdentity(
                    id: confirmationID,
                    templateID: templateID
                )
            },
            set: { confirmation in
                guard confirmation == nil,
                      let confirmationID = state.pendingDeleteConfirmationID,
                      let templateID = state.pendingDelete?.id else { return }
                actions.cancelDelete(confirmationID, templateID)
            }
        )
    }
}

private struct TripRouteTemplateDeleteConfirmationIdentity: Identifiable, Equatable {
    let id: UInt64
    let templateID: String
}

@MainActor
private struct TripRouteTemplateDeleteConfirmationSheet: View {
    let confirm: @MainActor () -> Void
    let cancel: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "trash.circle.fill")
                .font(.system(size: 38))
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text("이 반복 경로를 삭제할까요?")
                .font(.title2.bold())
            Text("이미 이 경로를 불러와 저장한 이동은 그대로 남습니다. 모든 기록 삭제를 사용하면 반복 경로도 함께 삭제됩니다.")
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("반복 경로 삭제", role: .destructive, action: confirm)
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("trip-route-template-delete-confirm")
            Button("취소", action: cancel)
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("trip-route-template-delete-cancel")
        }
        .padding(24)
        .presentationDetents([.height(340)])
        .presentationDragIndicator(.visible)
    }
}
