import ExposureCore
import Foundation

enum ExposurePresentation {
    static func doseText(_ doseUg: Double?) -> String {
        guard let doseUg else { return "산정 자료 부족" }
        return String(format: "%.2f µg", doseUg)
    }

    static func durationText(_ seconds: TimeInterval) -> String {
        let roundedSeconds = max(0, Int(seconds.rounded()))
        let hours = roundedSeconds / 3_600
        let minutes = (roundedSeconds % 3_600) / 60
        let remainingSeconds = roundedSeconds % 60

        if hours > 0 {
            return minutes > 0 ? "\(hours)시간 \(minutes)분" : "\(hours)시간"
        }
        if minutes > 0 {
            return remainingSeconds > 0 ? "\(minutes)분 \(remainingSeconds)초" : "\(minutes)분"
        }
        return "\(remainingSeconds)초"
    }

    static func coverageText(_ coverage: ExposureCoverage) -> String {
        switch coverage {
        case .full: "전체 산정"
        case .partial: "일부 산정"
        case .none: "미산정"
        }
    }

    static func resultCaption(_ coverage: ExposureCoverage) -> String {
        switch coverage {
        case .full: "기록한 이동 중 추정 흡입량"
        case .partial: "산정 가능한 구간의 소계"
        case .none: "농도 또는 환기량 자료가 없습니다"
        }
    }

    static func environmentText(_ environment: TravelEnvironment) -> String {
        switch environment {
        case .outdoor: "실외"
        case .subwayPlatform: "승강장"
        case .subwayCar: "객차"
        case .unknown: "미확인 환경"
        }
    }

    static func activityText(_ activity: Activity) -> String {
        switch activity {
        case .walking: "걷기"
        case .running: "러닝"
        case .resting: "대기"
        case .riding: "탑승"
        case .unknown: "미확인 활동"
        }
    }
}
