import SwiftUI

@MainActor
struct TripPublicObservationReferenceScreen: View {
    let state: TripPublicObservationReferenceViewState
    let isInteractionDisabled: Bool
    let load: @MainActor () -> Void
    let retry: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("실외 관측 참고")
                .font(.headline)
                .accessibilityIdentifier("trip-public-reference")
            Text("관측소에서 측정한 참고 자료입니다. 이 조회만으로는 이동 노출량이 계산되지 않습니다. 별도 관측소 기반 계산에서 적용 가정을 확인하세요.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            switch state.status {
            case .idle:
                Button("실외 관측 참고 조회", action: load)
                    .buttonStyle(.bordered)
                    .disabled(isInteractionDisabled)
                    .accessibilityIdentifier("trip-public-reference-load")
            case .notConfigured:
                Text("실외 관측 참고 연결이 설정되지 않았습니다.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("trip-public-reference-not-configured")
            case .invalidConfiguration:
                Text("실외 관측 참고 연결 설정을 확인해 주세요.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("trip-public-reference-invalid")
            case .loading:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("저장된 공공 관측을 조회하고 있어요.")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("trip-public-reference-loading")
            case .available, .empty:
                if let result = state.result {
                    resultContent(result)
                }
                if let message = state.message {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Button("참고 자료 다시 조회", action: retry)
                    .buttonStyle(.bordered)
                    .disabled(isInteractionDisabled)
                    .accessibilityIdentifier("trip-public-reference-retry")
            case .unavailable, .failure:
                Text(state.message ?? "실외 관측 참고 자료를 준비하지 못했습니다.")
                    .font(.subheadline)
                    .foregroundStyle(state.status == .failure ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("trip-public-reference-error")
                Button("참고 자료 다시 조회", action: retry)
                    .buttonStyle(.bordered)
                    .disabled(isInteractionDisabled)
                    .accessibilityIdentifier("trip-public-reference-retry")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 20))
    }

    @ViewBuilder
    private func resultContent(_ result: TripPublicObservationReferencePresentation) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("참고 측정소: \(result.stationName)")
                .font(.subheadline.weight(.semibold))
            Text("현재 위치나 이동 경로의 대표 측정소로 확정한 것은 아닙니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(result.sourceText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("trip-public-reference-source")
            Text("조회 시간범위: \(result.rangeText)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("trip-public-reference-range")
            Text(result.collectionText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        LazyVStack(spacing: 8) {
            ForEach(result.items) { item in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(item.pollutantText)
                            .font(.subheadline.weight(.bold))
                        Spacer()
                        Text(item.valueText)
                            .font(.subheadline.weight(.semibold))
                    }
                    Text("원 표시시각: \(item.rawTimeText)")
                    Text("수신시각: \(item.receivedAtText)")
                    Text(item.qualityText)
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("trip-public-reference-item-\(item.id)")
            }
        }
    }
}
