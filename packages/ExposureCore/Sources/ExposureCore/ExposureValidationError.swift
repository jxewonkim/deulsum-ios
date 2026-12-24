import Foundation

public enum ExposureValidationError: Error, Equatable, Sendable {
    case unsupportedSchemaVersion(String)
    case emptyInputId
    case emptyModelVersion
    case emptyTripId
    case unsupportedTimeZone(String)
    case invalidTripRange
    case invalidRequestedRange
    case requestedRangeOutsideTrip
    case emptySliceId
    case conflictingSliceId(String)
    case invalidSliceRange(String)
    case overlappingSlices(firstId: String, secondId: String)
    case invalidConcentration(sliceId: String, pollutant: Pollutant)
    case emptyConcentrationSource(sliceId: String, pollutant: Pollutant)
    case invalidVentilation(sliceId: String)
    case emptyVentilationSource(sliceId: String)
    case ventilationForUnknownActivity(sliceId: String)
    case doseArithmeticOverflow(sliceId: String, pollutant: Pollutant)
    case accumulatedDoseArithmeticOverflow(pollutant: Pollutant)
}

extension ExposureValidationError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .unsupportedSchemaVersion(version):
            "지원하지 않는 입력 계약 버전입니다: \(version)"
        case .emptyInputId:
            "입력 ID가 비어 있습니다."
        case .emptyModelVersion:
            "모델 버전이 비어 있습니다."
        case .emptyTripId:
            "이동 ID가 비어 있습니다."
        case let .unsupportedTimeZone(identifier):
            "지원하지 않는 일별 시간대입니다: \(identifier)"
        case .invalidTripRange:
            "이동 시간은 유한하고 0초보다 길어야 합니다."
        case .invalidRequestedRange:
            "선택 시간은 유한하고 0초보다 길어야 합니다."
        case .requestedRangeOutsideTrip:
            "선택 시간이 이동 시간과 겹치지 않습니다."
        case .emptySliceId:
            "구간 ID가 비어 있습니다."
        case let .conflictingSliceId(id):
            "같은 구간 ID에 서로 다른 내용이 있습니다: \(id)"
        case let .invalidSliceRange(id):
            "구간 시간이 유한하지 않거나 0초 이하입니다: \(id)"
        case let .overlappingSlices(firstId, secondId):
            "서로 다른 구간 시간이 겹칩니다: \(firstId), \(secondId)"
        case let .invalidConcentration(sliceId, pollutant):
            "농도는 유한한 0 이상의 값이어야 합니다: \(sliceId), \(pollutant.rawValue)"
        case let .emptyConcentrationSource(sliceId, pollutant):
            "농도 출처와 버전이 필요합니다: \(sliceId), \(pollutant.rawValue)"
        case let .invalidVentilation(sliceId):
            "환기량은 유한한 양수여야 합니다: \(sliceId)"
        case let .emptyVentilationSource(sliceId):
            "환기량 출처와 모델 버전이 필요합니다: \(sliceId)"
        case let .ventilationForUnknownActivity(sliceId):
            "미확인 활동에는 환기량을 적용할 수 없습니다: \(sliceId)"
        case let .doseArithmeticOverflow(sliceId, pollutant):
            "구간 추정량이 계산 가능한 수 범위를 넘었습니다: \(sliceId), \(pollutant.rawValue)"
        case let .accumulatedDoseArithmeticOverflow(pollutant):
            "누적 추정량이 계산 가능한 수 범위를 넘었습니다: \(pollutant.rawValue)"
        }
    }
}
