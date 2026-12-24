import ExposureCore
import SwiftUI

@MainActor
struct TripOutdoorStationScenarioScreen: View {
    let state: TripOutdoorStationScenarioViewState
    let actions: TripOutdoorStationScenarioActions
    let isInteractionDisabled: Bool
    let saveResult: @MainActor () -> Void
    @FocusState private var isAgeFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("관측소 기반 계산")
                .font(.headline)
                .accessibilityIdentifier("trip-outdoor-scenario-title")

            Text("선택한 실외 구간에 관측소 농도와 EPA 집단 평균 호흡량을 적용하는 추정 시나리오입니다. 개인이 실제 흡입한 양을 측정한 결과는 아닙니다.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            sourceCard
            segmentSelection
            inputCard

            if let message = state.message {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(state.status == .failure ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("trip-outdoor-scenario-message")
            }

            Button("관측소 기반 추정 계산") {
                isAgeFocused = false
                actions.calculate()
            }
                .buttonStyle(.borderedProminent)
                .disabled(isInteractionDisabled)
                .accessibilityIdentifier("trip-outdoor-scenario-calculate")

            if state.status == .calculated, let result = state.result {
                resultContent(result)
                Button("이 결과 저장", action: saveResult)
                    .buttonStyle(.borderedProminent)
                    .disabled(isInteractionDisabled)
                    .accessibilityIdentifier("trip-outdoor-scenario-save")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 20))
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("입력 완료") {
                    isAgeFocused = false
                }
                .accessibilityIdentifier("trip-outdoor-scenario-age-done")
            }
        }
    }

    private var sourceCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("참고 측정소: \(state.stationText)")
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("trip-outdoor-scenario-station")
            Text(state.sourceText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("trip-outdoor-scenario-source")
            Text("조회 범위 \(state.rangeText)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("현재 위치나 이동 경로의 대표 측정소로 확인된 것은 아닙니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var segmentSelection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("적용할 실외 구간")
                .font(.subheadline.weight(.bold))
            if state.segments.isEmpty {
                Text("환경이 실외이고 활동이 확인된 저장 구간이 없습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(state.segments) { segment in
                    Button {
                        actions.toggleSegment(segment.id)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: segment.isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(segment.isSelected ? .orange : .secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(segment.rangeText)
                                    .font(.subheadline.weight(.semibold))
                                Text("\(segment.environmentText) · \(segment.activityText)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isInteractionDisabled)
                    .accessibilityIdentifier("trip-outdoor-scenario-segment-\(segment.id)")
                }
            }
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("EPA 시나리오 입력")
                .font(.subheadline.weight(.bold))

            TextField("연령(21세 이상)", text: ageBinding)
                .keyboardType(.decimalPad)
                .focused($isAgeFocused)
                .textFieldStyle(.roundedBorder)
                .disabled(isInteractionDisabled)
                .accessibilityIdentifier("trip-outdoor-scenario-age")

            Picker("활동 강도", selection: intensityBinding) {
                Text("선택 안 함").tag(EPAIntensityClass?.none)
                Text("안정·수동").tag(EPAIntensityClass?.some(.sedentaryPassive))
                Text("가벼움").tag(EPAIntensityClass?.some(.light))
                Text("중간").tag(EPAIntensityClass?.some(.moderate))
                Text("높음").tag(EPAIntensityClass?.some(.high))
            }
            .pickerStyle(.menu)
            .disabled(isInteractionDisabled)
            .accessibilityIdentifier("trip-outdoor-scenario-intensity")

            assumptionToggle(
                "이 측정소 농도를 선택 구간에 적용",
                isOn: stationBinding,
                identifier: "trip-outdoor-scenario-assumption-station"
            )
            assumptionToggle(
                "Asia/Seoul의 1시간 종료시각으로 적용",
                isOn: timeBinding,
                identifier: "trip-outdoor-scenario-assumption-time"
            )
            assumptionToggle(
                "EPA 미국 남녀 합산 집단 평균 호흡량 사용",
                isOn: epaBinding,
                identifier: "trip-outdoor-scenario-assumption-epa"
            )
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private func resultContent(_ result: TripOutdoorStationScenarioResultItem) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("추정 결과")
                .font(.headline)
                .accessibilityIdentifier("trip-outdoor-scenario-result")
            Text(result.sourceText)
                .font(.subheadline.weight(.semibold))
            Text(result.assumptionText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(result.ventilationText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("trip-outdoor-scenario-ventilation")

            HStack(alignment: .top, spacing: 10) {
                pollutantCard(result.pm25, identifier: "trip-outdoor-scenario-pm25")
                pollutantCard(result.pm10, identifier: "trip-outdoor-scenario-pm10")
            }

            if !result.intervalReasonTexts.isEmpty {
                reasonSection("구간별 미산정 사유", result.intervalReasonTexts,
                              identifier: "trip-outdoor-scenario-interval-reasons")
            }
            if !result.candidateReasonTexts.isEmpty {
                reasonSection("관측 자료 제외 사유", result.candidateReasonTexts,
                              identifier: "trip-outdoor-scenario-candidate-reasons")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("날짜별 이 이동의 추정 범위")
                    .font(.subheadline.weight(.bold))
                ForEach(result.days) { day in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(day.rangeText)
                            .font(.caption.weight(.semibold))
                        Text(day.pm25Text).font(.caption)
                        Text(day.pm10Text).font(.caption)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("trip-outdoor-scenario-day-\(day.id)")
                }
            }
        }
    }

    private func pollutantCard(
        _ item: TripOutdoorStationScenarioPollutantItem,
        identifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.title).font(.subheadline.weight(.bold))
            Text(item.doseText).font(.title3.weight(.bold))
            Text(item.coverageText).font(.caption.weight(.semibold))
            Text(item.reasonText)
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

    private func reasonSection(_ title: String, _ values: [String], identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.bold))
            ForEach(values, id: \.self) { Text("• \($0)").font(.caption) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private func assumptionToggle(
        _ title: String,
        isOn: Binding<Bool>,
        identifier: String
    ) -> some View {
        Toggle(title, isOn: isOn)
            .font(.caption)
            .disabled(isInteractionDisabled)
            .accessibilityIdentifier(identifier)
    }

    private var ageBinding: Binding<String> {
        Binding(
            get: { state.ageText },
            set: { value in actions.setAgeText(value) }
        )
    }

    private var intensityBinding: Binding<EPAIntensityClass?> {
        Binding(
            get: { state.intensity },
            set: { value in actions.setIntensity(value) }
        )
    }

    private var stationBinding: Binding<Bool> {
        Binding(
            get: { state.stationApplicationConfirmed },
            set: { value in actions.setStationApplicationConfirmed(value) }
        )
    }

    private var timeBinding: Binding<Bool> {
        Binding(
            get: { state.asiaSeoulHourlyEndTimeConfirmed },
            set: { value in actions.setAsiaSeoulHourlyEndTimeConfirmed(value) }
        )
    }

    private var epaBinding: Binding<Bool> {
        Binding(
            get: { state.epaPopulationMeanConfirmed },
            set: { value in actions.setEPAPopulationMeanConfirmed(value) }
        )
    }
}
