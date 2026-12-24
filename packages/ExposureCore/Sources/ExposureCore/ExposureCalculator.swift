import Foundation

public struct ExposureCalculator: Sendable {
    public static let engineVersion = "1.0.0"
    public static let supportedSchemaVersion = "1.0.0"
    public static let supportedTimeZone = "Asia/Seoul"

    public init() {}

    public func calculate(
        _ input: ExposureInput,
        within requestedRange: CalculationRange? = nil
    ) throws -> ExposureResult {
        let normalized = try validateAndNormalize(input)
        let scope = try calculationScope(
            trip: normalized.tripWindow,
            requestedRange: requestedRange
        )
        let summary = try summarize(scope: scope, slices: normalized.slices)
        let daily = try dailyResults(
            scope: scope,
            slices: normalized.slices,
            timeZone: normalized.timeZone
        )

        return ExposureResult(
            inputId: input.id,
            tripId: input.trip.id,
            schemaVersion: input.schemaVersion,
            modelVersion: input.modelVersion,
            engineVersion: Self.engineVersion,
            isSynthetic: input.isSynthetic,
            scopeStartedAt: scope.start,
            scopeEndedAt: scope.end,
            pollutants: summary.pollutants,
            sliceContributions: summary.contributions,
            daily: daily
        )
    }
}

private extension ExposureCalculator {
    struct Window: Hashable {
        let start: Date
        let end: Date

        var duration: TimeInterval { end.timeIntervalSince(start) }

        func intersection(with other: Window) -> Window? {
            let intersectionStart = max(start, other.start)
            let intersectionEnd = min(end, other.end)
            guard intersectionStart < intersectionEnd else { return nil }
            return Window(start: intersectionStart, end: intersectionEnd)
        }
    }

    struct EffectiveSlice {
        let input: ExposureSlice
        let window: Window
    }

    struct NormalizedInput {
        let tripWindow: Window
        let timeZone: TimeZone
        let slices: [EffectiveSlice]
    }

    struct Summary {
        let pollutants: PollutantResults
        let contributions: [SliceContribution]
    }

    struct Accumulator {
        var doseUg = 0.0
        var calculatedSeconds = 0.0
        var modeledSeconds = 0.0
        var sourceReferences = Set<ConcentrationSourceReference>()

        mutating func add(
            concentration: Concentration,
            ventilation: Ventilation,
            duration: TimeInterval,
            sliceId: String,
            pollutant: Pollutant
        ) throws -> Double {
            let dose = stableDoseProduct(
                concentration.valueUgPerM3,
                ventilation.litersPerMinute,
                duration
            )
            guard dose.isFinite else {
                throw ExposureValidationError.doseArithmeticOverflow(
                    sliceId: sliceId,
                    pollutant: pollutant
                )
            }

            let updatedDose = doseUg + dose
            guard updatedDose.isFinite else {
                throw ExposureValidationError.accumulatedDoseArithmeticOverflow(
                    pollutant: pollutant
                )
            }
            doseUg = updatedDose
            calculatedSeconds += duration
            if concentration.status == .modeled {
                modeledSeconds += duration
            }
            sourceReferences.insert(
                ConcentrationSourceReference(
                    sourceId: concentration.sourceId,
                    sourceVersion: concentration.sourceVersion,
                    status: concentration.status
                )
            )
            return dose
        }

        private func stableDoseProduct(
            _ concentration: Double,
            _ ventilation: Double,
            _ duration: Double
        ) -> Double {
            guard concentration != 0 else { return 0 }

            // Multiplying raw values can overflow before /60/1000 brings a
            // mathematically representable result back into range. Combine
            // their binary exponents separately, then reconstruct once.
            let factors = [concentration, ventilation, duration, 1.0 / 60_000]
            var significand = 1.0
            var exponent = 0

            for factor in factors {
                significand *= factor.significand
                exponent += factor.exponent
                if significand >= 2 {
                    significand /= 2
                    exponent += 1
                }
            }

            return Double(sign: .plus, exponent: exponent, significand: significand)
        }

        func result(scopeSeconds: TimeInterval) -> PollutantExposure {
            let coverage: ExposureCoverage
            if calculatedSeconds == 0 {
                coverage = .none
            } else if abs(calculatedSeconds - scopeSeconds) <= 0.000_001 {
                coverage = .full
            } else {
                coverage = .partial
            }

            let sortedReferences = sourceReferences.sorted {
                if $0.sourceId == $1.sourceId {
                    if $0.sourceVersion == $1.sourceVersion {
                        return $0.status.rawValue < $1.status.rawValue
                    }
                    return $0.sourceVersion < $1.sourceVersion
                }
                return $0.sourceId < $1.sourceId
            }

            return PollutantExposure(
                doseUg: calculatedSeconds == 0 ? nil : doseUg,
                scopeSeconds: scopeSeconds,
                calculatedSeconds: calculatedSeconds,
                modeledConcentrationSeconds: modeledSeconds,
                coverage: coverage,
                sourceReferences: sortedReferences
            )
        }
    }

    func validateAndNormalize(_ input: ExposureInput) throws -> NormalizedInput {
        guard input.schemaVersion == Self.supportedSchemaVersion else {
            throw ExposureValidationError.unsupportedSchemaVersion(input.schemaVersion)
        }
        guard input.id.hasNonWhitespace else {
            throw ExposureValidationError.emptyInputId
        }
        guard input.modelVersion.hasNonWhitespace else {
            throw ExposureValidationError.emptyModelVersion
        }
        guard input.trip.id.hasNonWhitespace else {
            throw ExposureValidationError.emptyTripId
        }
        guard input.trip.timeZone == Self.supportedTimeZone,
              let timeZone = TimeZone(identifier: input.trip.timeZone) else {
            throw ExposureValidationError.unsupportedTimeZone(input.trip.timeZone)
        }

        let tripWindow = Window(start: input.trip.startedAt, end: input.trip.endedAt)
        guard tripWindow.isFiniteAndPositive else {
            throw ExposureValidationError.invalidTripRange
        }

        var uniqueSlices: [ExposureSlice] = []
        var slicesById: [String: ExposureSlice] = [:]
        for slice in input.slices {
            guard slice.id.hasNonWhitespace else {
                throw ExposureValidationError.emptySliceId
            }

            if let previous = slicesById[slice.id] {
                guard previous == slice else {
                    throw ExposureValidationError.conflictingSliceId(slice.id)
                }
                continue
            }

            try validate(slice)
            slicesById[slice.id] = slice
            uniqueSlices.append(slice)
        }

        let effectiveSlices = uniqueSlices.compactMap { slice -> EffectiveSlice? in
            let rawWindow = Window(start: slice.startedAt, end: slice.endedAt)
            guard let clipped = rawWindow.intersection(with: tripWindow) else { return nil }
            return EffectiveSlice(input: slice, window: clipped)
        }.sorted {
            if $0.window.start == $1.window.start {
                if $0.window.end == $1.window.end {
                    return $0.input.id < $1.input.id
                }
                return $0.window.end < $1.window.end
            }
            return $0.window.start < $1.window.start
        }

        for pair in zip(effectiveSlices, effectiveSlices.dropFirst()) {
            if pair.1.window.start < pair.0.window.end {
                throw ExposureValidationError.overlappingSlices(
                    firstId: pair.0.input.id,
                    secondId: pair.1.input.id
                )
            }
        }

        return NormalizedInput(
            tripWindow: tripWindow,
            timeZone: timeZone,
            slices: effectiveSlices
        )
    }

    func validate(_ slice: ExposureSlice) throws {
        let window = Window(start: slice.startedAt, end: slice.endedAt)
        guard window.isFiniteAndPositive else {
            throw ExposureValidationError.invalidSliceRange(slice.id)
        }

        for pollutant in Pollutant.allCases {
            guard let concentration = slice.concentrations[pollutant] else { continue }
            guard concentration.valueUgPerM3.isFinite,
                  concentration.valueUgPerM3 >= 0 else {
                throw ExposureValidationError.invalidConcentration(
                    sliceId: slice.id,
                    pollutant: pollutant
                )
            }
            guard concentration.sourceId.hasNonWhitespace,
                  concentration.sourceVersion.hasNonWhitespace else {
                throw ExposureValidationError.emptyConcentrationSource(
                    sliceId: slice.id,
                    pollutant: pollutant
                )
            }
        }

        if let ventilation = slice.ventilation {
            guard slice.activity != .unknown else {
                throw ExposureValidationError.ventilationForUnknownActivity(sliceId: slice.id)
            }
            guard ventilation.litersPerMinute.isFinite,
                  ventilation.litersPerMinute > 0 else {
                throw ExposureValidationError.invalidVentilation(sliceId: slice.id)
            }
            guard ventilation.modelVersion.hasNonWhitespace,
                  ventilation.sourceId.hasNonWhitespace else {
                throw ExposureValidationError.emptyVentilationSource(sliceId: slice.id)
            }
        }
    }

    func calculationScope(
        trip: Window,
        requestedRange: CalculationRange?
    ) throws -> Window {
        guard let requestedRange else { return trip }

        let requested = Window(
            start: requestedRange.startedAt,
            end: requestedRange.endedAt
        )
        guard requested.isFiniteAndPositive else {
            throw ExposureValidationError.invalidRequestedRange
        }
        guard let clipped = requested.intersection(with: trip) else {
            throw ExposureValidationError.requestedRangeOutsideTrip
        }
        return clipped
    }

    func summarize(scope: Window, slices: [EffectiveSlice]) throws -> Summary {
        var accumulators = Dictionary(
            uniqueKeysWithValues: Pollutant.allCases.map { ($0, Accumulator()) }
        )
        var contributions: [SliceContribution] = []

        for effectiveSlice in slices {
            guard let clipped = effectiveSlice.window.intersection(with: scope) else { continue }
            let slice = effectiveSlice.input
            var doses: [Pollutant: Double?] = [:]

            for pollutant in Pollutant.allCases {
                let dose: Double?
                if slice.environment == .unknown || slice.activity == .unknown {
                    dose = nil
                } else if let concentration = slice.concentrations[pollutant],
                          let ventilation = slice.ventilation {
                    dose = try accumulators[pollutant]?.add(
                        concentration: concentration,
                        ventilation: ventilation,
                        duration: clipped.duration,
                        sliceId: slice.id,
                        pollutant: pollutant
                    )
                } else {
                    dose = nil
                }
                doses[pollutant] = dose
            }

            contributions.append(
                SliceContribution(
                    sliceId: slice.id,
                    startedAt: clipped.start,
                    endedAt: clipped.end,
                    pm25DoseUg: doses[.pm25] ?? nil,
                    pm10DoseUg: doses[.pm10] ?? nil
                )
            )
        }

        let scopeSeconds = scope.duration
        let results = PollutantResults(
            pm25: accumulators[.pm25, default: Accumulator()].result(scopeSeconds: scopeSeconds),
            pm10: accumulators[.pm10, default: Accumulator()].result(scopeSeconds: scopeSeconds)
        )
        return Summary(pollutants: results, contributions: contributions)
    }

    func dailyResults(
        scope: Window,
        slices: [EffectiveSlice],
        timeZone: TimeZone
    ) throws -> [DailyExposureResult] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var results: [DailyExposureResult] = []
        var cursor = scope.start

        while cursor < scope.end,
              let dayInterval = calendar.dateInterval(of: .day, for: cursor) {
            let dayWindow = Window(
                start: cursor,
                end: min(scope.end, dayInterval.end)
            )
            let components = calendar.dateComponents([.year, .month, .day], from: cursor)
            let date = String(
                format: "%04d-%02d-%02d",
                components.year ?? 0,
                components.month ?? 0,
                components.day ?? 0
            )
            results.append(
                DailyExposureResult(
                    date: date,
                    pollutants: try summarize(scope: dayWindow, slices: slices).pollutants
                )
            )
            cursor = dayWindow.end
        }

        return results
    }
}

private extension ExposureCalculator.Window {
    var isFiniteAndPositive: Bool {
        start.timeIntervalSinceReferenceDate.isFinite
            && end.timeIntervalSinceReferenceDate.isFinite
            && start < end
    }
}

private extension String {
    var hasNonWhitespace: Bool {
        !trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
