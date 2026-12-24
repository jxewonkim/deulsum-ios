import SwiftUI

@MainActor
struct TripCalculationHistoryScreen: View {
    let state: TripCalculationHistoryViewState
    let actions: TripCalculationHistoryActions
    let reuse: @MainActor (String) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    introduction

                    if let message = state.message {
                        messageCard(message)
                    }

                    if state.status == .pending {
                        Button("저장 다시 확인", action: actions.retryPending)
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("trip-calculation-history-retry")
                    }

                    if state.status == .loading {
                        ProgressView("계산 이력을 불러오는 중")
                            .frame(maxWidth: .infinity)
                    } else {
                        historyList
                    }

                    if let detail = state.detail {
                        detailCard(detail)
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("계산 이력")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기", action: actions.close)
                        .disabled(state.status == .pending)
                        .accessibilityIdentifier("trip-calculation-history-close")
                }
            }
        }
        .tint(.mint)
        .interactiveDismissDisabled(state.status == .pending)
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("저장 당시 계산")
                .font(.headline)
                .accessibilityIdentifier("trip-calculation-history-title")
            Text("저장한 입력과 결과를 그대로 확인합니다. 과거와 새 결과를 합산하지 않으며, 현재 관측 자료라고 표시하지 않습니다.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var historyList: some View {
        if state.items.isEmpty {
            Text("저장한 계산 결과가 없습니다.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                .accessibilityIdentifier("trip-calculation-history-empty")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(state.items) { item in
                    Button {
                        actions.select(item.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.savedAtText)
                                .font(.subheadline.weight(.semibold))
                            Text(item.revisionText)
                                .font(.caption)
                            Text(item.sourceText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(state.status == .pending)
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("trip-calculation-history-row-\(item.id)")
                }
            }
        }
    }

    private func detailCard(_ detail: TripCalculationHistoryDetailItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("저장한 결과 상세")
                .font(.headline)
                .accessibilityIdentifier("trip-calculation-history-detail")
            labeled("저장", detail.savedAtText)
            labeled("구간 기준", detail.revisionText)
            labeled("관측소", detail.stationText)
            labeled("입력", detail.inputText)
            Text(detail.assumptionText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let result = detail.result {
                resultSummary(result)
                Button("이전 입력으로 다시 계산") {
                    reuse(detail.id)
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.status == .pending)
                .accessibilityIdentifier("trip-calculation-history-reuse")
            } else if let unreadable = detail.unreadableMessage {
                Text(unreadable)
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("trip-calculation-history-unreadable")
            }

            deleteControls(detail.id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 20))
    }

    private func resultSummary(_ result: TripOutdoorStationScenarioResultItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(result.sourceText)
                .font(.subheadline.weight(.semibold))
            Text(result.ventilationText)
                .font(.caption)
            HStack(alignment: .top, spacing: 10) {
                historyPollutant(
                    result.pm25,
                    identifier: "trip-calculation-history-pm25"
                )
                historyPollutant(
                    result.pm10,
                    identifier: "trip-calculation-history-pm10"
                )
            }
            ForEach(result.days) { day in
                VStack(alignment: .leading, spacing: 3) {
                    Text(day.rangeText).font(.caption.weight(.semibold))
                    Text(day.pm25Text).font(.caption)
                    Text(day.pm10Text).font(.caption)
                }
            }
        }
    }

    private func historyPollutant(
        _ item: TripOutdoorStationScenarioPollutantItem,
        identifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title).font(.caption.weight(.bold))
            Text(item.doseText).font(.subheadline.weight(.semibold))
            Text(item.coverageText).font(.caption2)
            Text(item.reasonText).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func deleteControls(_ inputID: String) -> some View {
        if state.confirmDeleteID == inputID {
            Text("이 저장 결과만 삭제할까요? 다른 계산 이력과 이동 기록은 유지됩니다.")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("취소", action: actions.cancelDelete)
                    .buttonStyle(.bordered)
                Button("삭제", role: .destructive, action: actions.confirmDelete)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .accessibilityIdentifier("trip-calculation-history-delete-confirm")
            }
        } else {
            Button("이 계산 이력 삭제", role: .destructive) {
                actions.requestDelete(inputID)
            }
            .buttonStyle(.bordered)
            .disabled(state.status == .pending)
            .accessibilityIdentifier("trip-calculation-history-delete")
        }
    }

    private func labeled(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .leading)
            Text(value)
                .font(.subheadline)
        }
    }

    private func messageCard(_ message: String) -> some View {
        Text(message)
            .font(.subheadline)
            .foregroundStyle(state.status == .failure ? .red : .secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityIdentifier("trip-calculation-history-message")
    }
}
