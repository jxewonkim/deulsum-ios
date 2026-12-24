import ExposureCore
import Foundation
import TripCore

enum TripOutdoorStationScenarioStatus: Equatable {
    case idle
    case ready
    case unavailable
    case calculated
    case failure
}

struct TripOutdoorStationScenarioSegmentItem: Equatable, Identifiable {
    let id: String
    let rangeText: String
    let environmentText: String
    let activityText: String
    let isSelected: Bool
}

struct TripOutdoorStationScenarioPollutantItem: Equatable {
    let title: String
    let doseText: String
    let coverageText: String
    let reasonText: String
}

struct TripOutdoorStationScenarioDayItem: Equatable, Identifiable {
    let id: String
    let rangeText: String
    let pm25Text: String
    let pm10Text: String
}

struct TripOutdoorStationScenarioResultItem: Equatable {
    let sourceText: String
    let assumptionText: String
    let ventilationText: String
    let pm25: TripOutdoorStationScenarioPollutantItem
    let pm10: TripOutdoorStationScenarioPollutantItem
    let days: [TripOutdoorStationScenarioDayItem]
    let intervalReasonTexts: [String]
    let candidateReasonTexts: [String]
}

struct TripOutdoorStationScenarioViewState: Equatable {
    var status: TripOutdoorStationScenarioStatus = .idle
    var stationText = ""
    var sourceText = ""
    var rangeText = ""
    var segments: [TripOutdoorStationScenarioSegmentItem] = []
    var ageText = ""
    var intensity: EPAIntensityClass?
    var stationApplicationConfirmed = false
    var asiaSeoulHourlyEndTimeConfirmed = false
    var epaPopulationMeanConfirmed = false
    var message: String?
    var result: TripOutdoorStationScenarioResultItem?
}

@MainActor
struct TripOutdoorStationScenarioActions {
    let toggleSegment: @MainActor (String) -> Void
    let setAgeText: @MainActor (String) -> Void
    let setIntensity: @MainActor (EPAIntensityClass?) -> Void
    let setStationApplicationConfirmed: @MainActor (Bool) -> Void
    let setAsiaSeoulHourlyEndTimeConfirmed: @MainActor (Bool) -> Void
    let setEPAPopulationMeanConfirmed: @MainActor (Bool) -> Void
    let calculate: @MainActor () -> Void

    init(
        toggleSegment: @escaping @MainActor (String) -> Void = { _ in },
        setAgeText: @escaping @MainActor (String) -> Void = { _ in },
        setIntensity: @escaping @MainActor (EPAIntensityClass?) -> Void = { _ in },
        setStationApplicationConfirmed: @escaping @MainActor (Bool) -> Void = { _ in },
        setAsiaSeoulHourlyEndTimeConfirmed: @escaping @MainActor (Bool) -> Void = { _ in },
        setEPAPopulationMeanConfirmed: @escaping @MainActor (Bool) -> Void = { _ in },
        calculate: @escaping @MainActor () -> Void = {}
    ) {
        self.toggleSegment = toggleSegment
        self.setAgeText = setAgeText
        self.setIntensity = setIntensity
        self.setStationApplicationConfirmed = setStationApplicationConfirmed
        self.setAsiaSeoulHourlyEndTimeConfirmed = setAsiaSeoulHourlyEndTimeConfirmed
        self.setEPAPopulationMeanConfirmed = setEPAPopulationMeanConfirmed
        self.calculate = calculate
    }
}

@MainActor
final class TripOutdoorStationScenarioCoordinator: ObservableObject {
    @Published private(set) var viewState = TripOutdoorStationScenarioViewState()
    private(set) var acceptedReport: OutdoorStationScenarioReport?

    private struct Context: Equatable {
        let tripID: String
        let recordedTrip: CompletedTripExposureReportRequest
        let tripOrigin: OutdoorStationScenarioTripOrigin
        let reference: PublicObservationReferenceResult
    }

    private let builder: OutdoorStationScenarioBuilder
    private let mutationAllowed: @MainActor () -> Bool
    private var context: Context?
    private var selectedSegmentIDs = Set<String>()
    private var generation: UInt64 = 0

    init(
        builder: OutdoorStationScenarioBuilder = OutdoorStationScenarioBuilder(),
        mutationAllowed: @escaping @MainActor () -> Bool = { true }
    ) {
        self.builder = builder
        self.mutationAllowed = mutationAllowed
    }

    var actions: TripOutdoorStationScenarioActions {
        let expectedGeneration = generation
        let expectedContext = context
        return TripOutdoorStationScenarioActions(
            toggleSegment: { [weak self] in
                self?.toggleSegment($0, generation: expectedGeneration, context: expectedContext)
            },
            setAgeText: { [weak self] value in
                self?.changeDraft(generation: expectedGeneration, context: expectedContext) {
                    $0.ageText = value
                }
            },
            setIntensity: { [weak self] value in
                self?.changeDraft(generation: expectedGeneration, context: expectedContext) {
                    $0.intensity = value
                }
            },
            setStationApplicationConfirmed: { [weak self] value in
                self?.changeDraft(generation: expectedGeneration, context: expectedContext) {
                    $0.stationApplicationConfirmed = value
                }
            },
            setAsiaSeoulHourlyEndTimeConfirmed: { [weak self] value in
                self?.changeDraft(generation: expectedGeneration, context: expectedContext) {
                    $0.asiaSeoulHourlyEndTimeConfirmed = value
                }
            },
            setEPAPopulationMeanConfirmed: { [weak self] value in
                self?.changeDraft(generation: expectedGeneration, context: expectedContext) {
                    $0.epaPopulationMeanConfirmed = value
                }
            },
            calculate: { [weak self] in
                self?.calculate(generation: expectedGeneration, context: expectedContext)
            }
        )
    }

    func configure(
        tripID: String,
        recordedTrip: CompletedTripExposureReportRequest,
        captureOrigin: CaptureOrigin,
        reference: PublicObservationReferenceResult
    ) {
        generation &+= 1
        acceptedReport = nil
        selectedSegmentIDs = []
        guard tripID == recordedTrip.trip.id else {
            context = nil
            viewState = TripOutdoorStationScenarioViewState(
                status: .failure,
                message: "이동과 관측 자료를 함께 확인할 수 없습니다. 다시 조회해 주세요."
            )
            return
        }
        let context = Context(
            tripID: tripID,
            recordedTrip: recordedTrip,
            tripOrigin: Self.tripOrigin(captureOrigin),
            reference: reference
        )
        self.context = context
        viewState = TripOutdoorStationScenarioViewState(
            status: .ready,
            stationText: reference.stationName,
            sourceText: Self.sourceText(reference.source),
            rangeText: "\(reference.requestedFromText) – \(reference.requestedToText)",
            segments: Self.segmentItems(recordedTrip, selected: []),
            message: reference.items.isEmpty
                ? "조회한 시간범위에 적용할 관측 자료가 없습니다. 입력 가정은 확인할 수 있지만 PM 산정값은 없습니다."
                : nil
        )
    }

    func invalidate() {
        generation &+= 1
        context = nil
        selectedSegmentIDs = []
        acceptedReport = nil
        viewState = TripOutdoorStationScenarioViewState()
    }

    func reuseInputs(from report: OutdoorStationScenarioReport) {
        guard let context,
              context.tripID == report.inputReference.tripId else { return }
        generation &+= 1
        acceptedReport = nil
        selectedSegmentIDs = []
        viewState = TripOutdoorStationScenarioViewState(
            status: .ready,
            stationText: context.reference.stationName,
            sourceText: Self.sourceText(context.reference.source),
            rangeText: "\(context.reference.requestedFromText) – \(context.reference.requestedToText)",
            segments: Self.segmentItems(context.recordedTrip, selected: []),
            ageText: report.ageYears.rounded() == report.ageYears
                ? String(Int(report.ageYears))
                : String(report.ageYears),
            intensity: report.intensity,
            message: "이전 연령과 활동 강도를 불러왔습니다. 현재 구간을 다시 선택하고 세 가지 적용 가정을 다시 확인해 주세요."
        )
    }

    static func presentation(
        for report: OutdoorStationScenarioReport
    ) -> TripOutdoorStationScenarioResultItem {
        present(report)
    }

    private func toggleSegment(_ id: String, generation: UInt64, context: Context?) {
        guard mutationAllowed(),
              isCurrent(generation: generation, context: context),
              let context,
              context.recordedTrip.segments.contains(where: {
            $0.id == id && $0.environment == .outdoor && $0.activity != .unknown
        }) else { return }
        if selectedSegmentIDs.contains(id) {
            selectedSegmentIDs.remove(id)
        } else {
            selectedSegmentIDs.insert(id)
        }
        changeDraft(generation: generation, context: context) { state in
            state.segments = Self.segmentItems(context.recordedTrip, selected: selectedSegmentIDs)
        }
    }

    private func changeDraft(
        generation: UInt64,
        context: Context?,
        _ mutation: (inout TripOutdoorStationScenarioViewState) -> Void
    ) {
        guard mutationAllowed(),
              isCurrent(generation: generation, context: context) else { return }
        acceptedReport = nil
        mutation(&viewState)
        viewState.status = .ready
        viewState.result = nil
        viewState.message = nil
    }

    private func calculate(generation expectedGeneration: UInt64, context expectedContext: Context?) {
        guard mutationAllowed(),
              isCurrent(generation: expectedGeneration, context: expectedContext),
              let context = expectedContext else { return }
        do {
            let request = try Self.makeRequest(
                context: context,
                selectedSegmentIDs: Array(selectedSegmentIDs),
                state: viewState
            )
            let result = try builder.build(request)
            guard generation == expectedGeneration, self.context == context else { return }
            switch result.status {
            case .unavailable:
                acceptedReport = nil
                viewState.status = .unavailable
                viewState.result = nil
                viewState.message = Self.unavailableText(result.unavailableReasons)
            case .calculated:
                guard let report = result.report else {
                    throw OutdoorStationScenarioError.calculationFailed
                }
                acceptedReport = report
                viewState.status = .calculated
                viewState.result = Self.present(report)
                viewState.message = nil
            }
        } catch {
            guard generation == expectedGeneration, self.context == context else { return }
            acceptedReport = nil
            viewState.status = .failure
            viewState.result = nil
            viewState.message = "입력과 관측 자료를 계산에 적용할 수 없습니다. 선택과 입력값을 다시 확인해 주세요."
        }
    }

    private func isCurrent(generation expectedGeneration: UInt64, context expectedContext: Context?) -> Bool {
        generation == expectedGeneration && context == expectedContext && expectedContext != nil
    }
}

private extension TripOutdoorStationScenarioCoordinator {
    private static func makeRequest(
        context: Context,
        selectedSegmentIDs: [String],
        state: TripOutdoorStationScenarioViewState
    ) throws -> OutdoorStationScenarioRequest {
        let source = observationSource(context.reference.source)
        guard let collectionStatus = OutdoorStationScenarioCollectionStatus(
            rawValue: context.reference.collectionStatus
        ) else {
            throw OutdoorStationScenarioError.calculationFailed
        }
        let ageText = state.ageText.trimmingCharacters(in: .whitespacesAndNewlines)
        let age: Double?
        if ageText.isEmpty {
            age = nil
        } else if let parsed = Double(ageText) {
            age = parsed
        } else {
            throw OutdoorStationScenarioError.calculationFailed
        }
        return OutdoorStationScenarioRequest(
            recordedTrip: context.recordedTrip,
            tripOrigin: context.tripOrigin,
            observationSource: source,
            collectionStatus: collectionStatus,
            selectedSegmentIds: selectedSegmentIDs,
            station: OutdoorStationScenarioStation(
                id: context.reference.stationID,
                name: context.reference.stationName,
                regionId: context.reference.regionID
            ),
            referenceRange: OutdoorStationScenarioReferenceRange(
                startedAt: context.reference.requestedFrom,
                endedAt: context.reference.requestedTo
            ),
            observations: try context.reference.items.map {
                try observation($0, source: source, reference: context.reference)
            },
            ageYears: age,
            intensity: state.intensity,
            assumptions: OutdoorStationScenarioAssumptions(
                stationApplicationConfirmed: state.stationApplicationConfirmed,
                asiaSeoulHourlyEndTimeConfirmed: state.asiaSeoulHourlyEndTimeConfirmed,
                epaPopulationMeanConfirmed: state.epaPopulationMeanConfirmed
            )
        )
    }

    static func observation(
        _ item: PublicObservationReferenceItem,
        source: OutdoorStationScenarioObservationSource,
        reference: PublicObservationReferenceResult
    ) throws -> OutdoorStationScenarioObservation {
        guard let pollutant = Pollutant(rawValue: item.pollutant),
              let quality = OutdoorStationObservationQuality(rawValue: item.quality.rawValue),
              let semantic = ConcentrationSemanticValidationStatus(
                rawValue: item.semanticValidationStatus
              ) else {
            throw OutdoorStationScenarioError.invalidObservation(item.id)
        }
        return OutdoorStationScenarioObservation(
            source: source,
            recordReference: ConcentrationRecordReference(
                recordId: item.id,
                revision: item.revision,
                sourceId: item.sourceID,
                adapterVersion: item.adapterVersion
            ),
            stationId: item.stationID,
            stationName: reference.stationName,
            stationNameOrigin: item.stationNameOrigin,
            regionId: reference.regionID,
            pollutant: pollutant,
            unit: item.unit,
            rawTime: item.rawTime,
            observedAt: item.observedAt,
            timeZoneAssumption: item.timeZoneAssumption,
            receivedAt: item.receivedAt,
            lastReceivedAt: item.lastReceivedAt,
            rawValuePresent: item.rawValuePresent,
            rawValue: item.rawValue,
            rawFlagPresent: item.rawFlagPresent,
            rawFlag: item.rawFlag,
            valueUgPerM3: item.valueUgPerM3,
            quality: quality,
            qualityReason: item.qualityReason,
            semanticValidationStatus: semantic,
            exposureEligible: item.exposureEligible,
            intervalStartedAt: item.intervalStartedAt,
            intervalEndedAt: item.intervalEndedAt
        )
    }

    static func observationSource(
        _ source: PublicObservationReferenceSource
    ) -> OutdoorStationScenarioObservationSource {
        switch source {
        case .airKoreaServer: .publicAirKorea
#if DEBUG
        case .uiTestFixture: .syntheticFixture
#endif
        }
    }

    static func tripOrigin(_ origin: CaptureOrigin) -> OutdoorStationScenarioTripOrigin {
        switch origin {
        case .device: .device
        case .simulator: .simulator
        case .uiTest: .uiTest
        }
    }

    static func segmentItems(
        _ request: CompletedTripExposureReportRequest,
        selected: Set<String>
    ) -> [TripOutdoorStationScenarioSegmentItem] {
        let timeZone = TimeZone(identifier: request.trip.timeZone) ?? TimeZone(secondsFromGMT: 0)!
        return request.segments.filter {
            $0.environment == .outdoor && $0.activity != .unknown
        }.sorted {
            if $0.startedAt != $1.startedAt { return $0.startedAt < $1.startedAt }
            return $0.id < $1.id
        }.map {
            TripOutdoorStationScenarioSegmentItem(
                id: $0.id,
                rangeText: rangeText($0.startedAt, $0.endedAt, timeZone: timeZone),
                environmentText: "실외",
                activityText: activityText($0.activity),
                isSelected: selected.contains($0.id)
            )
        }
    }

    static func present(_ report: OutdoorStationScenarioReport) -> TripOutdoorStationScenarioResultItem {
        let total = report.coverage.totalSeconds
        let ventilation = report.exposureInput.slices.compactMap(\.ventilation).first
        return TripOutdoorStationScenarioResultItem(
            sourceText: report.isSynthetic
                ? "합성 입력으로 계산한 시험 시나리오"
                : "AirKorea 관측소 자료를 적용한 시나리오",
            assumptionText: "Asia/Seoul 1시간 종료시각 가정 · 선택한 실외 구간에 같은 EPA 강도 적용",
            ventilationText: ventilation.map {
                "EPA 집단 평균 환기량 \(decimalText($0.litersPerMinute)) L/분"
            } ?? "호흡량 자료 없음",
            pm25: pollutantItem(
                "PM2.5",
                exposure: report.calculation.pollutants.pm25,
                total: total,
                intervals: report.intervals.map(\.pm25)
            ),
            pm10: pollutantItem(
                "PM10",
                exposure: report.calculation.pollutants.pm10,
                total: total,
                intervals: report.intervals.map(\.pm10)
            ),
            days: report.days.map { day in
                TripOutdoorStationScenarioDayItem(
                    id: day.id,
                    rangeText: "\(day.date) · \(durationText(day.scopeEndedAt.timeIntervalSince(day.scopeStartedAt)))",
                    pm25Text: dayPollutantText("PM2.5", day.pollutants.pm25),
                    pm10Text: dayPollutantText("PM10", day.pollutants.pm10)
                )
            },
            intervalReasonTexts: stableTexts(report.intervals.flatMap { interval in
                interval.pm25.reasons.map { "PM2.5 · \(intervalReasonText($0))" }
                    + interval.pm10.reasons.map { "PM10 · \(intervalReasonText($0))" }
            }),
            candidateReasonTexts: stableTexts(report.observations.flatMap { audit in
                audit.reasons.filter { $0 != .applied }.map {
                    "\(audit.pollutant == .pm25 ? "PM2.5" : "PM10") · \(observationReasonText($0))"
                }
            })
        )
    }

    static func pollutantItem(
        _ title: String,
        exposure: PollutantExposure,
        total: TimeInterval,
        intervals: [OutdoorStationScenarioPollutantAudit]
    ) -> TripOutdoorStationScenarioPollutantItem {
        let reasons = stableTexts(intervals.flatMap(\.reasons).map(intervalReasonText))
        let doseText: String
        if let dose = exposure.doseUg {
            let value = "\(decimalText(dose)) µg"
            doseText = exposure.coverage == .partial
                ? "산정 가능한 구간 소계 \(value)"
                : value
        } else {
            doseText = "미산정"
        }
        return TripOutdoorStationScenarioPollutantItem(
            title: title,
            doseText: doseText,
            coverageText: "산정 \(durationText(exposure.calculatedSeconds)) / 전체 \(durationText(total))",
            reasonText: reasons.isEmpty ? "선택한 범위에 적용됨" : reasons.joined(separator: " · ")
        )
    }

    static func dayPollutantText(_ name: String, _ exposure: PollutantExposure) -> String {
        let dose = exposure.doseUg.map { "\(decimalText($0)) µg" } ?? "미산정"
        return "\(name) · \(dose) · 산정 \(durationText(exposure.calculatedSeconds))"
    }

    static func unavailableText(_ reasons: [OutdoorStationScenarioUnavailableReason]) -> String {
        let values = reasons.map { reason -> String in
            switch reason {
            case .segmentSelectionMissing: "적용할 실외 구간을 선택해 주세요."
            case .stationApplicationNotConfirmed: "측정소 적용 가정을 확인해 주세요."
            case .asiaSeoulHourlyEndTimeNotConfirmed: "시간대와 1시간 종료시각 가정을 확인해 주세요."
            case .epaPopulationMeanNotConfirmed: "EPA 집단 평균 가정을 확인해 주세요."
            case .ageMissing: "연령을 입력해 주세요."
            case .ageOutOfScope: "현재 기준은 21세 이상 시나리오만 지원합니다."
            case .intensityMissing: "EPA 강도를 선택해 주세요."
            }
        }
        return values.joined(separator: " ")
    }

    static func intervalReasonText(_ reason: OutdoorStationScenarioIntervalReason) -> String {
        switch reason {
        case .unassigned: "구간 미입력"
        case .unselectedSegment: "선택하지 않은 구간"
        case .environmentNotOutdoor: "실외가 아닌 구간"
        case .activityUnknown: "활동 미확인"
        case .noObservation: "해당 시간 관측 없음"
        case .sourceMissing: "원자료 값 없음"
        case .sourceInvalidValue: "원자료 값 확인 필요"
        case .sourceFlagged: "원자료 상태 확인 필요"
        case .nonHourlyObservation: "정각 관측 아님"
        case .flagFieldMissing: "원자료 상태 필드 없음"
        case .ventilationUnavailable: "호흡량 자료 없음"
        }
    }

    static func observationReasonText(_ reason: OutdoorStationScenarioObservationReason) -> String {
        switch reason {
        case .applied: "적용됨"
        case .nonHourlyObservation: "정각 관측 아님"
        case .flagFieldMissing: "원자료 상태 필드 없음"
        case .sourceFlagged: "원자료 상태 확인 필요"
        case .sourceMissing: "원자료 값 없음"
        case .sourceInvalidValue: "원자료 값 확인 필요"
        case .noSelectedOverlap: "선택 구간과 겹치지 않음"
        }
    }

    static func sourceText(_ source: PublicObservationReferenceSource) -> String {
        switch source {
        case .airKoreaServer: "AirKorea 공공 관측"
#if DEBUG
        case .uiTestFixture: "UI 시험용 합성 관측"
#endif
        }
    }

    static func activityText(_ activity: Activity) -> String {
        switch activity {
        case .walking: "걷기"
        case .running: "달리기"
        case .resting: "휴식"
        case .riding: "탑승"
        case .unknown: "미확인"
        }
    }

    static func rangeText(_ start: Date, _ end: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MM.dd HH:mm:ss"
        return "\(formatter.string(from: start)) – \(formatter.string(from: end))"
    }

    static func durationText(_ raw: TimeInterval) -> String {
        if raw > 0, raw < 1 { return "1초 미만" }
        let seconds = max(0, Int(raw.rounded(.down)))
        let hours = seconds / 3_600
        let minutes = (seconds % 3_600) / 60
        let remainder = seconds % 60
        if hours > 0 { return "\(hours)시간 \(minutes)분 \(remainder)초" }
        if minutes > 0 { return "\(minutes)분 \(remainder)초" }
        return "\(remainder)초"
    }

    static func decimalText(_ value: Double) -> String {
        if value == 0 { return "0" }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.numberStyle = .decimal
        formatter.maximumSignificantDigits = 8
        formatter.minimumSignificantDigits = 1
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func stableTexts(_ values: [String]) -> [String] {
        Array(Set(values)).sorted()
    }
}
