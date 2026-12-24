import Foundation

public struct EPAVentilationBaseline: Sendable {
    public static let modelId = "epa_efh2011_shortterm_mean_v1"
    public static let modelVersion = "epa_efh2011_shortterm_mean_v1"
    public static let sourceId = "us_epa_efh_chapter6_table6-2"
    public static let sourceVersion = "2011"
    public static let sourceTitle = "EPA Exposure Factors Handbook, Chapter 6, Table 6-2"
    public static let sourceURL = "https://www.epa.gov/system/files/documents/2025-01/efh-chapter06_508.pdf"
    public static let table = "Table 6-2"
    public static let population = "U.S. population, male/female combined"
    public static let statistic = "mean"
    public static let originalUnit = "m3/min"
    public static let outputUnit = "L/min"
    public static let unitConversionMultiplier = 1_000.0

    public init() {}

    public func estimate(
        ageYears: Double?,
        intensity: EPAIntensityClass?,
        basis: EPAIntensityBasis?
    ) throws -> VentilationBindingResult {
        if let ageYears, !ageYears.isFinite || ageYears < 0 {
            throw VentilationScenarioValidationError.invalidAge
        }

        guard let ageYears else {
            return unavailable(
                reason: .ageMissing,
                ageBand: nil,
                intensity: intensity,
                basis: basis
            )
        }

        guard let row = Self.rows.first(where: { $0.ageBand.contains(ageYears) }) else {
            return unavailable(
                reason: .ageOutOfScope,
                ageBand: nil,
                intensity: intensity,
                basis: basis
            )
        }

        guard let intensity else {
            return unavailable(
                reason: .intensityMissing,
                ageBand: row.ageBand.publicValue,
                intensity: nil,
                basis: basis
            )
        }

        guard let basis else {
            return unavailable(
                reason: .basisMissing,
                ageBand: row.ageBand.publicValue,
                intensity: intensity,
                basis: nil
            )
        }

        let litersPerMinute = row.cubicMetersPerMinute(for: intensity) * Self.unitConversionMultiplier
        let provenance = makeProvenance(
            ageBand: row.ageBand.publicValue,
            intensity: intensity,
            basis: basis
        )
        return VentilationBindingResult(
            status: .activityBaseline,
            ventilation: Ventilation(
                litersPerMinute: litersPerMinute,
                method: .activityBaseline,
                modelVersion: Self.modelVersion,
                sourceId: Self.sourceId
            ),
            unavailableReason: nil,
            provenance: provenance
        )
    }

    private func unavailable(
        reason: VentilationUnavailableReason,
        ageBand: EPAAgeBand?,
        intensity: EPAIntensityClass?,
        basis: EPAIntensityBasis?
    ) -> VentilationBindingResult {
        VentilationBindingResult(
            status: .unavailable,
            ventilation: nil,
            unavailableReason: reason,
            provenance: makeProvenance(
                ageBand: ageBand,
                intensity: intensity,
                basis: basis
            )
        )
    }

    private func makeProvenance(
        ageBand: EPAAgeBand?,
        intensity: EPAIntensityClass?,
        basis: EPAIntensityBasis?
    ) -> VentilationProvenance {
        VentilationProvenance(
            modelId: Self.modelId,
            modelVersion: Self.modelVersion,
            sourceId: Self.sourceId,
            sourceVersion: Self.sourceVersion,
            sourceTitle: Self.sourceTitle,
            sourceURL: Self.sourceURL,
            table: Self.table,
            population: Self.population,
            statistic: Self.statistic,
            originalUnit: Self.originalUnit,
            outputUnit: Self.outputUnit,
            unitConversionMultiplier: Self.unitConversionMultiplier,
            ageBand: ageBand,
            intensityClass: intensity,
            intensityBasis: basis
        )
    }
}

private extension EPAVentilationBaseline {
    struct AgeBand: Sendable {
        let id: String
        let lowerBoundYears: Double
        let upperBoundYears: Double?

        func contains(_ ageYears: Double) -> Bool {
            guard ageYears >= lowerBoundYears else { return false }
            return upperBoundYears.map { ageYears < $0 } ?? true
        }

        var publicValue: EPAAgeBand {
            EPAAgeBand(
                id: id,
                lowerBoundYears: lowerBoundYears,
                upperBoundYears: upperBoundYears
            )
        }
    }

    struct Row: Sendable {
        let ageBand: AgeBand
        let sedentaryPassive: Double
        let light: Double
        let moderate: Double
        let high: Double

        func cubicMetersPerMinute(for intensity: EPAIntensityClass) -> Double {
            switch intensity {
            case .sedentaryPassive: sedentaryPassive
            case .light: light
            case .moderate: moderate
            case .high: high
            }
        }
    }

    static let rows: [Row] = [
        row(id: "21_to_under_31", lower: 21, upper: 31, values: [0.0042, 0.012, 0.026, 0.050]),
        row(id: "31_to_under_41", lower: 31, upper: 41, values: [0.0043, 0.012, 0.027, 0.049]),
        row(id: "41_to_under_51", lower: 41, upper: 51, values: [0.0048, 0.013, 0.028, 0.052]),
        row(id: "51_to_under_61", lower: 51, upper: 61, values: [0.0050, 0.013, 0.029, 0.053]),
        row(id: "61_to_under_71", lower: 61, upper: 71, values: [0.0049, 0.012, 0.026, 0.047]),
        row(id: "71_to_under_81", lower: 71, upper: 81, values: [0.0050, 0.012, 0.025, 0.047]),
        row(id: "81_and_over", lower: 81, upper: nil, values: [0.0049, 0.012, 0.025, 0.048]),
    ]

    static func row(id: String, lower: Double, upper: Double?, values: [Double]) -> Row {
        precondition(values.count == EPAIntensityClass.allCases.count)
        return Row(
            ageBand: AgeBand(id: id, lowerBoundYears: lower, upperBoundYears: upper),
            sedentaryPassive: values[0],
            light: values[1],
            moderate: values[2],
            high: values[3]
        )
    }
}
