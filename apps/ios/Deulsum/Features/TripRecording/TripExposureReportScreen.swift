import SwiftUI

@MainActor
struct TripExposureReportScreen: View {
    let state: TripExposureReportViewState
    let isInteractionDisabled: Bool
    let open: @MainActor () -> Void
    let retry: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("이동 리포트")
                    .font(.headline)
                Spacer()
                if state.status == .ready {
                    Button("다시 읽기", action: retry)
                        .font(.subheadline.weight(.semibold))
                        .disabled(isInteractionDisabled || state.status == .loading)
                        .accessibilityIdentifier("trip-report-reload")
                }
            }

            switch state.status {
            case .idle:
                Text("이동의 시간·구간과 PM별 산정 범위를 확인하세요.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("이동 리포트 보기", action: open)
                    .buttonStyle(.borderedProminent)
                    .disabled(isInteractionDisabled)
                    .accessibilityIdentifier("trip-report-open")
            case .loading:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("저장된 시간과 구간을 확인하고 있어요.")
                        .font(.subheadline)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("trip-report-loading")
            case .ready:
                if let report = state.report {
                    reportContent(report)
                }
            case .unavailable, .failure:
                Text(state.message ?? "이동 리포트를 준비하지 못했습니다.")
                    .font(.subheadline)
                    .foregroundStyle(state.status == .failure ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("trip-report-error")
                Button("다시 읽기", action: retry)
                    .buttonStyle(.bordered)
                    .disabled(isInteractionDisabled)
                    .accessibilityIdentifier("trip-report-retry")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color.mint.opacity(0.10), in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-report")
    }

    @ViewBuilder
    private func reportContent(_ report: TripExposureReportPresentation) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("기록 출처: \(report.captureOriginText)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("trip-report-ready")

            coverageCard(report.coverage)

            HStack(alignment: .top, spacing: 10) {
                pollutantCard(report.pm25, identifier: "trip-report-pm25")
                pollutantCard(report.pm10, identifier: "trip-report-pm10")
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("날짜별 이 이동 범위")
                    .font(.subheadline.weight(.bold))
                ForEach(report.days) { day in
                    dayCard(day)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("trip-report-days")

            VStack(alignment: .leading, spacing: 10) {
                Text("구간별 상태")
                    .font(.subheadline.weight(.bold))
                ForEach(report.intervals) { interval in
                    intervalCard(interval)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("trip-report-intervals")
        }
    }

    private func coverageCard(_ coverage: TripExposureReportCoverageItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("시간 범위")
                .font(.subheadline.weight(.bold))
            valueRow("전체 이동", coverage.totalText)
            valueRow("구간 입력", coverage.inputText)
            valueRow("환경 확인", coverage.knownEnvironmentText)
            valueRow("활동 확인", coverage.knownActivityText)
            valueRow("구간 미입력", coverage.unassignedText)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("trip-report-coverage")
    }

    private func pollutantCard(
        _ pollutant: TripExposureReportPollutantItem,
        identifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(pollutant.title)
                .font(.subheadline.weight(.bold))
            Text(pollutant.doseText)
                .font(.title3.weight(.bold))
            Text(pollutant.rangeText)
                .font(.caption.weight(.semibold))
            Text(pollutant.reasonText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private func dayCard(_ day: TripExposureReportDayItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(day.title)
                .font(.subheadline.weight(.semibold))
            Text(day.rangeText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("PM2.5 · \(day.pm25.rangeText) · \(day.pm25.doseText)")
                .font(.caption)
            Text("PM10 · \(day.pm10.rangeText) · \(day.pm10.doseText)")
                .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("trip-report-day-\(day.id)")
    }

    private func intervalCard(_ interval: TripExposureReportIntervalItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(interval.rangeText)
                .font(.caption.weight(.semibold))
            Text(interval.sourceText)
                .font(.subheadline.weight(.semibold))
            Text("\(interval.environmentText) · \(interval.activityText)")
                .font(.caption)
            Text(interval.pm25Text)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(interval.pm10Text)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(interval.ventilationText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("trip-report-interval-\(interval.id)")
    }

    private func valueRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.semibold)
        }
        .font(.caption)
    }
}
