import SwiftUI
import TripCore

@MainActor
struct TripDailyReportScreen: View {
    @ObservedObject var coordinator: TripDailyReportCoordinator

    private var state: TripDailyReportViewState { coordinator.viewState }

    var body: some View {
        let actions = coordinator.actions
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    introduction
                    controls(actions: actions)
                    if let message = state.message {
                        messageCard(message)
                    }
                    if state.hasRetainedSelections {
                        Button("모든 계산 선택 해제", action: actions.clearSelections)
                            .buttonStyle(.bordered)
                            .disabled(state.status == .loading)
                            .accessibilityIdentifier("trip-daily-report-clear-selections")
                    }
                    if let result = state.result {
                        summary(result)
                        tripList(result.trips, actions: actions)
                        intervalList(result.intervals)
                    } else if state.status == .ready {
                        emptyCard
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("하루 이동 리포트")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기", action: actions.close)
                        .accessibilityIdentifier("trip-daily-report-close")
                }
            }
            .overlay {
                if state.status == .loading {
                    ProgressView("저장 자료를 확인하고 있습니다.")
                        .padding(18)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityIdentifier("trip-daily-report-loading")
                }
            }
        }
        .tint(.mint)
        .environment(\.timeZone, Self.seoulTimeZone)
        .environment(\.calendar, Self.seoulGregorianCalendar)
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("완료된 이동만 모아 봅니다")
                .font(.headline)
                .accessibilityIdentifier("trip-daily-report-title")
            Text("겹친 시간을 한 번만 세어, 완료된 이동 기록의 시간과 이동마다 직접 고른 저장 계산을 모아 봅니다. 이동 사이 체류시간은 포함하지 않습니다.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func controls(actions: TripDailyReportActions) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Button {
                    actions.setDate(dayOffset(-1))
                } label: {
                    Image(systemName: "chevron.left")
                }
                .accessibilityLabel("이전 날짜")
                .accessibilityIdentifier("trip-daily-report-date-previous")

                DatePicker(
                    "날짜",
                    selection: Binding(
                        get: { state.selectedDate },
                        set: { actions.setDate($0) }
                    ),
                    displayedComponents: .date
                )
                .datePickerStyle(.compact)
                .accessibilityIdentifier("trip-daily-report-date")

                Button {
                    actions.setDate(dayOffset(1))
                } label: {
                    Image(systemName: "chevron.right")
                }
                .accessibilityLabel("다음 날짜")
                .accessibilityIdentifier("trip-daily-report-date-next")
            }
            .disabled(state.status == .loading)

            Picker(
                "기록 출처",
                selection: Binding(
                    get: { state.selectedOrigin.rawValue },
                    set: { rawValue in
                        guard let value = CaptureOrigin(rawValue: rawValue) else { return }
                        actions.setOrigin(value)
                    }
                )
            ) {
                Text("실제 기기").tag(CaptureOrigin.device.rawValue)
                Text("시뮬레이터").tag(CaptureOrigin.simulator.rawValue)
                Text("UI 시험").tag(CaptureOrigin.uiTest.rawValue)
            }
            .pickerStyle(.segmented)
            .disabled(state.status == .loading)
            .accessibilityIdentifier("trip-daily-report-origin")

            Button {
                actions.refresh()
            } label: {
                Label("저장 상태 새로고침", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(state.status == .loading)
            .accessibilityIdentifier("trip-daily-report-refresh")
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private func summary(_ result: TripDailyReportResultItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(result.scopeText)
                .font(.headline)
                .accessibilityIdentifier("trip-daily-report-scope")
            Text(result.recordedText)
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("trip-daily-report-recorded")
            Text(result.overlapText)
                .font(.subheadline)
                .accessibilityIdentifier("trip-daily-report-overlap")
            if let virtualSourceText = result.virtualSourceText {
                Text(virtualSourceText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("trip-daily-report-virtual")
            }
            Text("미세먼지별 추정 흡입량")
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("trip-daily-report-dose-title")
            HStack(alignment: .top, spacing: 10) {
                pollutantCard(result.pm25, identifier: "trip-daily-report-pm25")
                pollutantCard(result.pm10, identifier: "trip-daily-report-pm10")
            }
            Text("관측소 자료와 EPA 집단 평균 환기 가정을 사용한 선택 결과만 포함합니다. 두 미세먼지 값을 서로 더하지 않습니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .background(Color.mint.opacity(0.10), in: RoundedRectangle(cornerRadius: 20))
    }

    @ViewBuilder
    private func tripList(
        _ trips: [TripDailyReportTripItem],
        actions: TripDailyReportActions
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("이동별 선택과 결과")
                .font(.title3.weight(.bold))
            Text("이동마다 저장한 계산을 최대 하나 직접 선택합니다. 최신 결과를 자동으로 고르지 않습니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if trips.isEmpty {
            emptyCard
        } else {
            ForEach(trips) { trip in
                tripCard(trip, actions: actions)
            }
        }
    }

    private func tripCard(
        _ trip: TripDailyReportTripItem,
        actions: TripDailyReportActions
    ) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(trip.rangeText)
                .font(.headline)
                .accessibilityIdentifier("trip-daily-report-trip-\(trip.id)")
            Text(trip.recordedText)
                .font(.subheadline)
            Text(trip.overlapText)
                .font(.caption)
                .foregroundStyle(.secondary)

            Menu {
                Button("선택 안 함") {
                    actions.selectHistory(trip.id, nil)
                }
                ForEach(trip.histories) { history in
                    Button {
                        actions.selectHistory(trip.id, history.id)
                    } label: {
                        Text("\(history.savedAtText) · \(history.revisionText) · \(history.sourceText)")
                    }
                    .accessibilityIdentifier("trip-daily-report-option-\(trip.id)-\(history.id)")
                }
            } label: {
                HStack {
                    Text(selectionText(trip))
                        .lineLimit(2)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .disabled(state.status == .loading)
            .accessibilityIdentifier("trip-daily-report-select-\(trip.id)")

            Text(trip.statusText)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(trip.selectedInputID == nil ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("trip-daily-report-status-\(trip.id)")
            if trip.stationText != nil || trip.inputText != nil
                || trip.provenanceText != nil || trip.fullInputIDText != nil {
                DisclosureGroup("선택한 계산 상세") {
                    VStack(alignment: .leading, spacing: 6) {
                        if let stationText = trip.stationText { metadata(stationText) }
                        if let inputText = trip.inputText { metadata(inputText) }
                        if let provenanceText = trip.provenanceText { metadata(provenanceText) }
                        if let fullInputIDText = trip.fullInputIDText {
                            metadata(fullInputIDText)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.top, 6)
                }
                .accessibilityIdentifier("trip-daily-report-provenance-\(trip.id)")
            }
            HStack(alignment: .top, spacing: 10) {
                pollutantCard(trip.pm25, identifier: "trip-daily-report-trip-pm25-\(trip.id)")
                pollutantCard(trip.pm10, identifier: "trip-daily-report-trip-pm10-\(trip.id)")
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder
    private func intervalList(_ intervals: [TripDailyReportIntervalItem]) -> some View {
        if !intervals.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("시간 구간")
                    .font(.title3.weight(.bold))
                Text("겹친 이동은 어느 쪽도 자동 선택하지 않고 미산정으로 남깁니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(intervals) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.rangeText).font(.caption.weight(.semibold))
                        Text(item.statusText).font(.caption)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("trip-daily-report-interval-\(item.id)")
                }
            }
        }
    }

    private func pollutantCard(
        _ item: TripDailyReportPollutantItem,
        identifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.title).font(.caption.weight(.bold))
            Text(item.doseText).font(.subheadline.weight(.semibold))
            Text(item.coverageText).font(.caption2)
            Text(item.modeledText).font(.caption2)
            if let contributionText = item.contributionText {
                Text(contributionText).font(.caption2)
            }
            if let sourceText = item.sourceText {
                Text(sourceText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 13))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private var emptyCard: some View {
        Text("이 날짜와 기록 출처에 완료된 이동이 없습니다.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
            .accessibilityIdentifier("trip-daily-report-empty")
    }

    private func messageCard(_ value: String) -> some View {
        Text(value)
            .font(.subheadline)
            .foregroundStyle(state.status == .failure ? .red : .secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityIdentifier("trip-daily-report-message")
    }

    private func metadata(_ value: String) -> some View {
        Text(value)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func selectionText(_ trip: TripDailyReportTripItem) -> String {
        guard let selected = trip.selectedInputID,
              let history = trip.histories.first(where: {
                  $0.id.utf8.elementsEqual(selected.utf8)
              }) else {
            return "계산 이력 선택"
        }
        return "\(history.savedAtText) · \(history.revisionText)"
    }

    private func dayOffset(_ value: Int) -> Date {
        Self.seoulGregorianCalendar.date(
            byAdding: .day,
            value: value,
            to: state.selectedDate
        ) ?? state.selectedDate
    }

    private static let seoulTimeZone = TimeZone(identifier: "Asia/Seoul") ?? .gmt
    private static var seoulGregorianCalendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = seoulTimeZone
        return value
    }
}
