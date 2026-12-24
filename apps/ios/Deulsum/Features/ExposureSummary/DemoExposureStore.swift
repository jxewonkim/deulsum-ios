import ExposureCore
import Foundation

struct DemoScenario: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let detail: String

    static let all: [DemoScenario] = [
        DemoScenario(
            id: "partial-coverage",
            title: "일부만 산정",
            detail: "PM2.5 20/30분 · PM10 자료 없음"
        ),
        DemoScenario(
            id: "constant-30m",
            title: "두 입경 전체 산정",
            detail: "PM2.5 24 µg · PM10 36 µg"
        ),
        DemoScenario(
            id: "across-midnight",
            title: "자정 경계",
            detail: "서울 날짜별 10분씩 분할"
        ),
        DemoScenario(
            id: "zero-concentration",
            title: "유효한 0",
            detail: "0 µg와 자료 없음을 구별"
        ),
        DemoScenario(
            id: "no-data",
            title: "전 구간 미산정",
            detail: "이동시간은 유지하고 결과는 없음"
        ),
    ]
}

@MainActor
final class DemoExposureStore: ObservableObject {
    @Published private(set) var input: ExposureInput?
    @Published private(set) var result: ExposureResult?
    @Published private(set) var selectedScenarioID = DemoScenario.all[0].id
    @Published var rangeStartedAt = Date()
    @Published var rangeEndedAt = Date()
    @Published private(set) var errorMessage: String?

    private let calculator = ExposureCalculator()

    init() {
        selectScenario(id: selectedScenarioID)
    }

    func selectScenario(id: String) {
        selectedScenarioID = id
        do {
            let loadedInput = try Self.loadInput(named: id)
            input = loadedInput
            rangeStartedAt = loadedInput.trip.startedAt
            rangeEndedAt = loadedInput.trip.endedAt
            try calculateSelectedRange()
        } catch {
            input = nil
            result = nil
            errorMessage = error.localizedDescription
        }
    }

    func calculateSelectedRange() throws {
        guard let input else { return }
        do {
            result = try calculator.calculate(
                input,
                within: CalculationRange(
                    startedAt: rangeStartedAt,
                    endedAt: rangeEndedAt
                )
            )
            errorMessage = nil
        } catch {
            result = nil
            errorMessage = error.localizedDescription
            throw error
        }
    }

    private static func loadInput(named name: String) throws -> ExposureInput {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json") else {
            throw DemoFixtureError.missingResource(name)
        }
        let data = try Data(contentsOf: url)
        return try ExposureCoding.makeJSONDecoder().decode(FixtureEnvelope.self, from: data).input
    }
}

private struct FixtureEnvelope: Decodable {
    let input: ExposureInput
}

private enum DemoFixtureError: LocalizedError {
    case missingResource(String)

    var errorDescription: String? {
        switch self {
        case let .missingResource(name):
            "합성 데모 자료를 불러오지 못했습니다: \(name).json"
        }
    }
}
