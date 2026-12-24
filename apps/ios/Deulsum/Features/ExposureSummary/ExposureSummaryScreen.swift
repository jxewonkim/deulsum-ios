import ExposureCore
import SwiftUI

struct ExposureSummaryScreen: View {
    @StateObject private var store = DemoExposureStore()

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 18) {
                    introduction
                    demoNotice
                    scenarioPicker

                    if let input = store.input, let result = store.result {
                        rangeEditor(for: input)
                        pollutantCard(title: "PM2.5", key: "pm25", result: result.pollutants.pm25)
                        pollutantCard(title: "PM10", key: "pm10", result: result.pollutants.pm10)
                        dailySection(result.daily)
                        segmentSection(input: input, result: result)
                        calculationNote(result)
                    } else if let errorMessage = store.errorMessage {
                        errorView(errorMessage)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .background(Color(red: 0.955, green: 0.969, blue: 0.947))
            .navigationTitle("들숨")
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(Color(red: 0.09, green: 0.44, blue: 0.32))
    }
}

private extension ExposureSummaryScreen {
    var introduction: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color(red: 0.84, green: 0.93, blue: 0.87))
                    .frame(width: 54, height: 54)
                Image(systemName: "wind")
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(Color(red: 0.08, green: 0.39, blue: 0.28))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("이동 중 추정 흡입량")
                    .font(.title2.weight(.bold))
                Text("계산된 시간과 빠진 범위를 함께 확인하세요.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var demoNotice: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "flask.fill")
                .foregroundStyle(Color(red: 0.58, green: 0.31, blue: 0.05))
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text("합성 데이터 데모")
                    .font(.subheadline.weight(.bold))
                Text("아래 값은 계산 동작을 확인하기 위한 예시이며, 실제 측정이나 실기기 연동 결과가 아닙니다.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color(red: 1.0, green: 0.94, blue: 0.82), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("demo-banner")
    }

    var scenarioPicker: some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                Text("데모 시나리오")
                    .font(.headline)

                Picker(
                    "합성 시나리오",
                    selection: Binding(
                        get: { store.selectedScenarioID },
                        set: { store.selectScenario(id: $0) }
                    )
                ) {
                    ForEach(DemoScenario.all) { scenario in
                        Text(scenario.title).tag(scenario.id)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("scenario-picker")

                if let scenario = DemoScenario.all.first(where: { $0.id == store.selectedScenarioID }) {
                    Text(scenario.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    func rangeEditor(for input: ExposureInput) -> some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("계산할 시간", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                        .font(.headline)
                    Spacer()
                    Text("이동 범위 안으로 자동 잘림")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                DatePicker(
                    "시작",
                    selection: $store.rangeStartedAt,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .accessibilityIdentifier("range-start")

                DatePicker(
                    "끝",
                    selection: $store.rangeEndedAt,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .accessibilityIdentifier("range-end")

                Button {
                    try? store.calculateSelectedRange()
                } label: {
                    Label("선택 범위 계산", systemImage: "equal.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("calculate-range")

                if let errorMessage = store.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                } else {
                    Text(
                        "전체 이동: \(ExposurePresentation.durationText(input.trip.endedAt.timeIntervalSince(input.trip.startedAt)))"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    func pollutantCard(
        title: String,
        key: String,
        result: PollutantExposure
    ) -> some View {
        card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.headline)
                    Spacer()
                    Text(ExposurePresentation.coverageText(result.coverage))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .foregroundStyle(coverageColor(result.coverage))
                        .background(coverageColor(result.coverage).opacity(0.12), in: Capsule())
                        .accessibilityIdentifier("\(key)-coverage")
                }

                Text(ExposurePresentation.doseText(result.doseUg))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .foregroundStyle(result.doseUg == nil ? Color.secondary : Color.primary)
                    .accessibilityIdentifier("\(key)-dose")

                Text(ExposurePresentation.resultCaption(result.coverage))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                ProgressView(
                    value: result.calculatedSeconds,
                    total: result.scopeSeconds
                )
                .tint(coverageColor(result.coverage))

                HStack {
                    Text("산정 \(ExposurePresentation.durationText(result.calculatedSeconds))")
                    Spacer()
                    Text("전체 \(ExposurePresentation.durationText(result.scopeSeconds))")
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                let missingSeconds = max(0, result.scopeSeconds - result.calculatedSeconds)
                if missingSeconds > 0 {
                    Label(
                        "미산정 \(ExposurePresentation.durationText(missingSeconds))",
                        systemImage: "questionmark.circle"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }

                if result.modeledConcentrationSeconds > 0 {
                    Label(
                        "모델 농도 \(ExposurePresentation.durationText(result.modeledConcentrationSeconds)) 포함",
                        systemImage: "function"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(key)-card")
    }

    @ViewBuilder
    func dailySection(_ daily: [DailyExposureResult]) -> some View {
        if !daily.isEmpty {
            card {
                VStack(alignment: .leading, spacing: 12) {
                    Text("서울 날짜별 범위")
                        .font(.headline)
                    ForEach(daily, id: \.date) { day in
                        HStack {
                            Text(day.date)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                Text("PM2.5  \(ExposurePresentation.doseText(day.pollutants.pm25.doseUg))")
                                Text("PM10  \(ExposurePresentation.doseText(day.pollutants.pm10.doseUg))")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        if day.date != daily.last?.date {
                            Divider()
                        }
                    }
                }
            }
            .accessibilityIdentifier("daily-results")
        }
    }

    @ViewBuilder
    func segmentSection(input: ExposureInput, result: ExposureResult) -> some View {
        if !result.sliceContributions.isEmpty {
            card {
                VStack(alignment: .leading, spacing: 12) {
                    Text("산정 입력 구간")
                        .font(.headline)

                    ForEach(result.sliceContributions, id: \.sliceId) { contribution in
                        let slice = input.slices.first { $0.id == contribution.sliceId }
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text(slice.map { ExposurePresentation.environmentText($0.environment) } ?? "구간")
                                    .font(.subheadline.weight(.semibold))
                                if let slice {
                                    Text(ExposurePresentation.activityText(slice.activity))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(
                                    ExposurePresentation.durationText(
                                        contribution.endedAt.timeIntervalSince(contribution.startedAt)
                                    )
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 14) {
                                contributionDose("PM2.5", contribution.pm25DoseUg)
                                contributionDose("PM10", contribution.pm10DoseUg)
                            }
                        }
                        if contribution.sliceId != result.sliceContributions.last?.sliceId {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    func calculationNote(_ result: ExposureResult) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("추정치 안내")
                .font(.footnote.weight(.semibold))
            Text("농도 × 분당환기량 × 시간을 단위 변환해 계산합니다. 폐 침착량, 체내 흡수량 또는 질병 위험을 뜻하지 않습니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("계약 \(result.schemaVersion) · 모델 \(result.modelVersion) · 엔진 \(result.engineVersion)")
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    func contributionDose(_ pollutant: String, _ dose: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(pollutant)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(ExposurePresentation.doseText(dose))
                .font(.caption.weight(.medium))
        }
    }

    func errorView(_ message: String) -> some View {
        card {
            ContentUnavailableView(
                "데모를 열 수 없습니다",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
        }
    }

    func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(.background, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .stroke(Color.black.opacity(0.05), lineWidth: 1)
            }
    }

    func coverageColor(_ coverage: ExposureCoverage) -> Color {
        switch coverage {
        case .full: Color(red: 0.08, green: 0.43, blue: 0.31)
        case .partial: Color(red: 0.72, green: 0.39, blue: 0.04)
        case .none: .secondary
        }
    }
}

#Preview {
    ExposureSummaryScreen()
}
