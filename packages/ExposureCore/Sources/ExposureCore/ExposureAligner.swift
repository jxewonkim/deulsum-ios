import Foundation

public struct ExposureAligner: Sendable {
    public static let alignmentMethodId = "explicit_interval_alignment"
    public static let alignmentVersion = "1.0.0"
    public static let exposureModelVersion = "exposure_alignment_synthetic_v1"
    public static let concentrationPolicy = "synthetic_explicit_interval_only_v1"
    public static let exposureSchemaVersion = "1.0.0"
    public static let maximumSegments = 128
    public static let maximumConcentrationBindings = 512
    public static let maximumVentilationBindings = 128

    private let ventilationModel: EPAVentilationBaseline

    public init(ventilationModel: EPAVentilationBaseline = EPAVentilationBaseline()) {
        self.ventilationModel = ventilationModel
    }

    public func align(_ request: ExposureAlignmentRequest) throws -> ExposureAlignmentResult {
        try validateRequestLimits(request)
        try validateTrip(request)

        let segments = try deduplicate(
            request.segments,
            id: \ExposureAlignmentSegment.id,
            conflict: ExposureAlignmentError.conflictingSegmentId
        )
        let concentrations = try deduplicate(
            request.concentrationBindings,
            id: \ExposureConcentrationBinding.id,
            conflict: ExposureAlignmentError.conflictingConcentrationBindingId
        )
        let ventilations = try deduplicate(
            request.ventilationBindings,
            id: \ExposureVentilationBinding.id,
            conflict: ExposureAlignmentError.conflictingVentilationBindingId
        )

        try validateSegments(segments)
        let segmentsById = Dictionary(uniqueKeysWithValues: segments.map { ($0.id, $0) })
        try validateConcentrations(concentrations, request: request, segmentsById: segmentsById)
        try validateVentilations(ventilations, segmentsById: segmentsById)

        let effectiveSegments = segments.compactMap { segment -> EffectiveSegment? in
            guard let range = intersection(
                startedAt: segment.startedAt,
                endedAt: segment.endedAt,
                with: request.trip.startedAt..<request.trip.endedAt
            ) else { return nil }
            return EffectiveSegment(segment: segment, range: range)
        }.sorted(by: effectiveSegmentOrder)
        try rejectSegmentOverlaps(effectiveSegments)

        let evaluatedConcentrations = concentrations.map { binding in
            evaluateConcentration(
                binding,
                request: request,
                segment: segmentsById[binding.segmentId]!
            )
        }
        try rejectConcentrationOverlaps(evaluatedConcentrations)

        let evaluatedVentilations = try ventilations.map { binding in
            try evaluateVentilation(
                binding,
                segment: segmentsById[binding.segmentId]!,
                trip: request.trip
            )
        }
        try rejectVentilationOverlaps(evaluatedVentilations)

        var boundaries: Set<Date> = [request.trip.startedAt, request.trip.endedAt]
        for segment in effectiveSegments {
            boundaries.insert(segment.range.lowerBound)
            boundaries.insert(segment.range.upperBound)
        }
        for concentration in evaluatedConcentrations where concentration.isEligible {
            if let range = concentration.effectiveRange {
                boundaries.insert(range.lowerBound)
                boundaries.insert(range.upperBound)
            }
        }
        for ventilation in evaluatedVentilations where ventilation.isEligible {
            if let range = ventilation.effectiveRange {
                boundaries.insert(range.lowerBound)
                boundaries.insert(range.upperBound)
            }
        }

        let orderedBoundaries = boundaries.sorted()
        var slices: [ExposureSlice] = []
        var sliceAudits: [ExposureSliceBindingAudit] = []
        var selectedSliceIds: [String: [String]] = [:]
        var selectedVentilationSliceIds: [String: [String]] = [:]

        for index in 0..<(orderedBoundaries.count - 1) {
            let range = orderedBoundaries[index]..<orderedBoundaries[index + 1]
            guard range.lowerBound < range.upperBound else { continue }
            let segment = effectiveSegments.first { contains($0.range, range) }
            let sliceId = makeSliceId(
                inputId: request.inputId,
                index: index,
                range: range,
                segmentId: segment?.segment.id
            )

            let ventilationAudit = makeVentilationAudit(
                range: range,
                segment: segment,
                ventilations: evaluatedVentilations
            )
            let pm25 = makePollutantAudit(
                pollutant: .pm25,
                range: range,
                segment: segment,
                concentrations: evaluatedConcentrations,
                ventilationReasons: ventilationAudit.reasons
            )
            let pm10 = makePollutantAudit(
                pollutant: .pm10,
                range: range,
                segment: segment,
                concentrations: evaluatedConcentrations,
                ventilationReasons: ventilationAudit.reasons
            )

            if let bindingId = pm25.bindingId {
                selectedSliceIds[bindingId, default: []].append(sliceId)
            }
            if let bindingId = pm10.bindingId {
                selectedSliceIds[bindingId, default: []].append(sliceId)
            }
            if let bindingId = ventilationAudit.bindingId {
                selectedVentilationSliceIds[bindingId, default: []].append(sliceId)
            }

            slices.append(
                ExposureSlice(
                    id: sliceId,
                    startedAt: range.lowerBound,
                    endedAt: range.upperBound,
                    environment: segment?.segment.environment ?? .unknown,
                    activity: segment?.segment.activity ?? .unknown,
                    concentrations: Concentrations(
                        pm25: pm25.concentration,
                        pm10: pm10.concentration
                    ),
                    ventilation: ventilationAudit.reasons.isEmpty
                        ? ventilationAudit.bindingResult?.ventilation
                        : nil
                )
            )
            sliceAudits.append(
                ExposureSliceBindingAudit(
                    sliceId: sliceId,
                    segmentId: segment?.segment.id,
                    pm25: pm25,
                    pm10: pm10,
                    ventilation: ventilationAudit
                )
            )
        }

        let concentrationAudits = evaluatedConcentrations
            .sorted { $0.binding.id < $1.binding.id }
            .map { evaluated in
                ConcentrationBindingAudit(
                    bindingId: evaluated.binding.id,
                    segmentId: evaluated.binding.segmentId,
                    pollutant: evaluated.binding.pollutant,
                    origin: evaluated.binding.origin,
                    recordReference: evaluated.binding.recordReference,
                    valueUgPerM3: evaluated.binding.valueUgPerM3,
                    sourceQualityStatus: evaluated.binding.sourceQualityStatus,
                    sourceQualityReason: evaluated.binding.sourceQualityReason,
                    appliedStartedAt: evaluated.binding.appliedStartedAt,
                    appliedEndedAt: evaluated.binding.appliedEndedAt,
                    selectedSliceIds: selectedSliceIds[evaluated.binding.id] ?? [],
                    reasons: stableReasons(evaluated.reasons)
                )
            }

        let exposureInput = ExposureInput(
            schemaVersion: Self.exposureSchemaVersion,
            id: request.inputId,
            isSynthetic: request.isSynthetic,
            modelVersion: Self.exposureModelVersion,
            trip: request.trip,
            slices: slices
        )
        let ventilationAudits = evaluatedVentilations
            .sorted { $0.binding.id < $1.binding.id }
            .map { evaluated in
                VentilationBindingAudit(
                    bindingId: evaluated.binding.id,
                    segmentId: evaluated.binding.segmentId,
                    startedAt: evaluated.binding.startedAt,
                    endedAt: evaluated.binding.endedAt,
                    bindingResult: evaluated.result,
                    selectedSliceIds: selectedVentilationSliceIds[evaluated.binding.id] ?? [],
                    reasons: evaluated.reasons
                )
            }
        return ExposureAlignmentResult(
            alignmentMethodId: Self.alignmentMethodId,
            alignmentVersion: Self.alignmentVersion,
            concentrationPolicy: Self.concentrationPolicy,
            exposureInput: exposureInput,
            sliceBindings: sliceAudits,
            concentrationBindings: concentrationAudits,
            ventilationBindings: ventilationAudits
        )
    }
}

private extension ExposureAligner {
    struct EffectiveSegment {
        let segment: ExposureAlignmentSegment
        let range: Range<Date>
    }

    struct EvaluatedConcentration {
        let binding: ExposureConcentrationBinding
        let effectiveRange: Range<Date>?
        let reasons: [ExposureAlignmentReason]

        var isEligible: Bool { effectiveRange != nil && reasons.isEmpty }
    }

    struct EvaluatedVentilation {
        let binding: ExposureVentilationBinding
        let effectiveRange: Range<Date>?
        let result: VentilationBindingResult
        let reasons: [ExposureAlignmentReason]

        var isEligible: Bool {
            effectiveRange != nil && result.status == .activityBaseline && reasons.isEmpty
        }
    }

    func validateRequestLimits(_ request: ExposureAlignmentRequest) throws {
        if request.segments.count > Self.maximumSegments {
            throw ExposureAlignmentError.tooManySegments
        }
        if request.concentrationBindings.count > Self.maximumConcentrationBindings {
            throw ExposureAlignmentError.tooManyConcentrationBindings
        }
        if request.ventilationBindings.count > Self.maximumVentilationBindings {
            throw ExposureAlignmentError.tooManyVentilationBindings
        }
    }

    func validateTrip(_ request: ExposureAlignmentRequest) throws {
        guard !isBlank(request.inputId) else { throw ExposureAlignmentError.emptyInputId }
        guard !isBlank(request.trip.id) else { throw ExposureAlignmentError.emptyTripId }
        guard !isBlank(request.trip.timeZone) else { throw ExposureAlignmentError.emptyTimeZone }
        guard request.trip.timeZone == ExposureCalculator.supportedTimeZone else {
            throw ExposureAlignmentError.unsupportedTimeZone(request.trip.timeZone)
        }
        guard isValidRange(request.trip.startedAt, request.trip.endedAt) else {
            throw ExposureAlignmentError.invalidTripRange
        }
    }

    func validateSegments(_ segments: [ExposureAlignmentSegment]) throws {
        for segment in segments {
            guard !isBlank(segment.id) else { throw ExposureAlignmentError.emptySegmentId }
            guard isValidRange(segment.startedAt, segment.endedAt) else {
                throw ExposureAlignmentError.invalidSegmentRange(segment.id)
            }
            if let stationId = segment.stationId, isBlank(stationId) {
                throw ExposureAlignmentError.invalidStationId(segment.id)
            }
        }
    }

    func validateConcentrations(
        _ bindings: [ExposureConcentrationBinding],
        request: ExposureAlignmentRequest,
        segmentsById: [String: ExposureAlignmentSegment]
    ) throws {
        for binding in bindings {
            guard !isBlank(binding.id) else {
                throw ExposureAlignmentError.emptyConcentrationBindingId
            }
            guard segmentsById[binding.segmentId] != nil else {
                throw ExposureAlignmentError.unknownSegmentReference(
                    bindingId: binding.id,
                    segmentId: binding.segmentId
                )
            }
            let reference = binding.recordReference
            guard !isBlank(reference.recordId),
                  !isBlank(reference.sourceId),
                  !isBlank(reference.adapterVersion) else {
                throw ExposureAlignmentError.invalidConcentrationReference(binding.id)
            }
            guard reference.revision > 0 else {
                throw ExposureAlignmentError.invalidConcentrationRevision(binding.id)
            }
            if let stationId = binding.sourceStationId, isBlank(stationId) {
                throw ExposureAlignmentError.invalidStationId(binding.id)
            }
            switch (binding.appliedStartedAt, binding.appliedEndedAt) {
            case (nil, nil):
                break
            case let (startedAt?, endedAt?) where isValidRange(startedAt, endedAt):
                break
            default:
                throw ExposureAlignmentError.invalidConcentrationInterval(binding.id)
            }
            if let value = binding.valueUgPerM3, !value.isFinite || value < 0 {
                throw ExposureAlignmentError.invalidConcentrationValue(binding.id)
            }
            if let reason = binding.sourceQualityReason, !isValidSlug(reason) {
                throw ExposureAlignmentError.invalidSourceQualityReason(binding.id)
            }
            if binding.origin == .synthetic, !request.isSynthetic {
                throw ExposureAlignmentError.syntheticConcentrationRequiresSyntheticInput(binding.id)
            }
        }
    }

    func validateVentilations(
        _ bindings: [ExposureVentilationBinding],
        segmentsById: [String: ExposureAlignmentSegment]
    ) throws {
        for binding in bindings {
            guard !isBlank(binding.id) else {
                throw ExposureAlignmentError.emptyVentilationBindingId
            }
            guard segmentsById[binding.segmentId] != nil else {
                throw ExposureAlignmentError.unknownSegmentReference(
                    bindingId: binding.id,
                    segmentId: binding.segmentId
                )
            }
            guard isValidRange(binding.startedAt, binding.endedAt) else {
                throw ExposureAlignmentError.invalidVentilationInterval(binding.id)
            }
            if let ageYears = binding.ageYears, !ageYears.isFinite || ageYears < 0 {
                throw ExposureAlignmentError.invalidVentilationScenario(binding.id)
            }
        }
    }

    func rejectSegmentOverlaps(_ segments: [EffectiveSegment]) throws {
        for pair in zip(segments, segments.dropFirst()) where pair.1.range.lowerBound < pair.0.range.upperBound {
            throw ExposureAlignmentError.overlappingSegments(
                firstId: pair.0.segment.id,
                secondId: pair.1.segment.id
            )
        }
    }

    func rejectConcentrationOverlaps(_ concentrations: [EvaluatedConcentration]) throws {
        let groups = Dictionary(grouping: concentrations.filter(\.isEligible)) {
            "\($0.binding.segmentId.count):\($0.binding.segmentId):\($0.binding.pollutant.rawValue)"
        }
        for group in groups.values {
            let sorted = group.sorted(by: evaluatedConcentrationOrder)
            for pair in zip(sorted, sorted.dropFirst()) {
                if pair.1.effectiveRange!.lowerBound < pair.0.effectiveRange!.upperBound {
                    throw ExposureAlignmentError.overlappingConcentrationBindings(
                        firstId: pair.0.binding.id,
                        secondId: pair.1.binding.id
                    )
                }
            }
        }
    }

    func rejectVentilationOverlaps(_ ventilations: [EvaluatedVentilation]) throws {
        let groups = Dictionary(grouping: ventilations.filter { $0.effectiveRange != nil }) {
            $0.binding.segmentId
        }
        for group in groups.values {
            let sorted = group.sorted(by: evaluatedVentilationOrder)
            for pair in zip(sorted, sorted.dropFirst()) {
                if pair.1.effectiveRange!.lowerBound < pair.0.effectiveRange!.upperBound {
                    throw ExposureAlignmentError.overlappingVentilationBindings(
                        firstId: pair.0.binding.id,
                        secondId: pair.1.binding.id
                    )
                }
            }
        }
    }

    func evaluateConcentration(
        _ binding: ExposureConcentrationBinding,
        request: ExposureAlignmentRequest,
        segment: ExposureAlignmentSegment
    ) -> EvaluatedConcentration {
        var reasons: [ExposureAlignmentReason] = []
        if segment.environment == .unknown { reasons.append(.environmentUnknown) }
        if binding.sourceEnvironment != segment.environment {
            reasons.append(.sourceEnvironmentMismatch)
        }
        switch (segment.stationId, binding.sourceStationId) {
        case (nil, _), (_, nil): reasons.append(.stationMissing)
        case let (segmentStation?, sourceStation?) where segmentStation != sourceStation:
            reasons.append(.stationMismatch)
        default: break
        }
        if binding.origin == .publicObservation {
            reasons.append(.publicObservationValidationPending)
        }
        switch binding.semanticValidationStatus {
        case .validated: break
        case .pending: reasons.append(.semanticValidationPending)
        }
        if !binding.exposureEligible { reasons.append(.exposureEligibilityPending) }
        switch binding.sourceQualityStatus {
        case .valid: break
        case .missing: reasons.append(.sourceQualityMissing)
        case .invalid: reasons.append(.sourceQualityInvalid)
        case .flagged: reasons.append(.sourceQualityFlagged)
        }
        if binding.appliedStartedAt == nil { reasons.append(.concentrationIntervalMissing) }
        if binding.valueUgPerM3 == nil { reasons.append(.concentrationValueMissing) }

        let effectiveRange: Range<Date>?
        if reasons.isEmpty,
           let startedAt = binding.appliedStartedAt,
           let endedAt = binding.appliedEndedAt,
           let segmentTripRange = intersection(
               startedAt: segment.startedAt,
               endedAt: segment.endedAt,
               with: request.trip.startedAt..<request.trip.endedAt
           ) {
            effectiveRange = intersection(startedAt: startedAt, endedAt: endedAt, with: segmentTripRange)
            if effectiveRange == nil { reasons.append(.outsideApplicableScope) }
        } else {
            effectiveRange = nil
            if reasons.isEmpty { reasons.append(.outsideApplicableScope) }
        }
        return EvaluatedConcentration(
            binding: binding,
            effectiveRange: effectiveRange,
            reasons: stableReasons(reasons)
        )
    }

    func evaluateVentilation(
        _ binding: ExposureVentilationBinding,
        segment: ExposureAlignmentSegment,
        trip: TripInput
    ) throws -> EvaluatedVentilation {
        let result: VentilationBindingResult
        do {
            result = try ventilationModel.estimate(
                ageYears: binding.ageYears,
                intensity: binding.intensityClass,
                basis: binding.intensityBasis
            )
        } catch {
            throw ExposureAlignmentError.invalidVentilationScenario(binding.id)
        }

        var reasons: [ExposureAlignmentReason] = []
        if segment.activity == .unknown { reasons.append(.activityUnknown) }
        switch result.unavailableReason {
        case .ageOutOfScope: reasons.append(.ventilationAgeOutOfScope)
        case .ageMissing, .intensityMissing, .basisMissing:
            reasons.append(.ventilationScenarioInputMissing)
        case nil: break
        }

        let segmentTripRange = intersection(
            startedAt: segment.startedAt,
            endedAt: segment.endedAt,
            with: trip.startedAt..<trip.endedAt
        )
        let effectiveRange = segmentTripRange.flatMap {
            intersection(startedAt: binding.startedAt, endedAt: binding.endedAt, with: $0)
        }
        if effectiveRange == nil { reasons.append(.outsideApplicableScope) }
        return EvaluatedVentilation(
            binding: binding,
            effectiveRange: effectiveRange,
            result: result,
            reasons: stableReasons(reasons)
        )
    }

    func makeVentilationAudit(
        range: Range<Date>,
        segment: EffectiveSegment?,
        ventilations: [EvaluatedVentilation]
    ) -> AlignedVentilationBindingAudit {
        guard let segment else {
            return AlignedVentilationBindingAudit(
                bindingId: nil,
                bindingResult: nil,
                reasons: stableReasons([.segmentUnconfirmed, .activityUnknown, .ventilationIntervalMissing])
            )
        }
        let matching = ventilations.filter { $0.binding.segmentId == segment.segment.id }
        guard let ventilation = matching.first(where: {
            $0.isEligible && $0.effectiveRange.map { contains($0, range) } == true
        }) else {
            let candidateReasons = matching.flatMap(\.reasons)
            return AlignedVentilationBindingAudit(
                bindingId: nil,
                bindingResult: nil,
                reasons: stableReasons(
                    (segment.segment.activity == .unknown ? [.activityUnknown] : [])
                        + (candidateReasons.isEmpty ? [.ventilationIntervalMissing] : candidateReasons)
                )
            )
        }
        return AlignedVentilationBindingAudit(
            bindingId: ventilation.binding.id,
            bindingResult: ventilation.result,
            reasons: ventilation.reasons
        )
    }

    func makePollutantAudit(
        pollutant: Pollutant,
        range: Range<Date>,
        segment: EffectiveSegment?,
        concentrations: [EvaluatedConcentration],
        ventilationReasons: [ExposureAlignmentReason]
    ) -> AlignedPollutantBindingAudit {
        guard let segment else {
            return AlignedPollutantBindingAudit(
                pollutant: pollutant,
                bindingId: nil,
                recordReference: nil,
                concentration: nil,
                reasons: stableReasons(
                    [.segmentUnconfirmed, .environmentUnknown, .concentrationDataMissing]
                        + ventilationReasons
                )
            )
        }

        let matching = concentrations.filter {
            $0.binding.segmentId == segment.segment.id && $0.binding.pollutant == pollutant
        }
        if let selected = matching.first(where: {
            $0.isEligible && $0.effectiveRange.map { contains($0, range) } == true
        }) {
            let concentration = Concentration(
                valueUgPerM3: selected.binding.valueUgPerM3!,
                status: .observationBased,
                sourceId: selected.binding.recordReference.sourceId,
                sourceVersion: selected.binding.recordReference.adapterVersion
            )
            return AlignedPollutantBindingAudit(
                pollutant: pollutant,
                bindingId: selected.binding.id,
                recordReference: selected.binding.recordReference,
                concentration: concentration,
                reasons: stableReasons(ventilationReasons)
            )
        }

        let candidateReasons = matching.flatMap(\.reasons)
        return AlignedPollutantBindingAudit(
            pollutant: pollutant,
            bindingId: nil,
            recordReference: nil,
            concentration: nil,
            reasons: stableReasons(
                (candidateReasons.isEmpty ? [.concentrationDataMissing] : candidateReasons)
                    + ventilationReasons
            )
        )
    }

    func stableReasons(_ reasons: [ExposureAlignmentReason]) -> [ExposureAlignmentReason] {
        let present = Set(reasons)
        return present.sorted { $0.rawValue < $1.rawValue }
    }

    func makeSliceId(
        inputId: String,
        index: Int,
        range: Range<Date>,
        segmentId: String?
    ) -> String {
        let start = String(range.lowerBound.timeIntervalSinceReferenceDate.bitPattern, radix: 16)
        let end = String(range.upperBound.timeIntervalSinceReferenceDate.bitPattern, radix: 16)
        return "aligned:\(lengthPrefixed(inputId)):\(index):\(start):\(end):\(lengthPrefixed(segmentId ?? ""))"
    }

    func lengthPrefixed(_ value: String) -> String {
        "\(value.utf8.count)#\(value)"
    }

    func isBlank(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func isValidSlug(_ value: String) -> Bool {
        value.range(
            of: "^[a-z0-9]+(?:_[a-z0-9]+)*$",
            options: .regularExpression
        ) != nil
    }

    func isValidRange(_ startedAt: Date, _ endedAt: Date) -> Bool {
        startedAt.timeIntervalSinceReferenceDate.isFinite
            && endedAt.timeIntervalSinceReferenceDate.isFinite
            && startedAt < endedAt
    }

    func intersection(
        startedAt: Date,
        endedAt: Date,
        with range: Range<Date>
    ) -> Range<Date>? {
        let lowerBound = max(startedAt, range.lowerBound)
        let upperBound = min(endedAt, range.upperBound)
        return lowerBound < upperBound ? lowerBound..<upperBound : nil
    }

    func contains(_ outer: Range<Date>, _ inner: Range<Date>) -> Bool {
        outer.lowerBound <= inner.lowerBound && inner.upperBound <= outer.upperBound
    }

    func effectiveSegmentOrder(_ lhs: EffectiveSegment, _ rhs: EffectiveSegment) -> Bool {
        if lhs.range.lowerBound != rhs.range.lowerBound {
            return lhs.range.lowerBound < rhs.range.lowerBound
        }
        if lhs.range.upperBound != rhs.range.upperBound {
            return lhs.range.upperBound < rhs.range.upperBound
        }
        return lhs.segment.id < rhs.segment.id
    }

    func evaluatedConcentrationOrder(
        _ lhs: EvaluatedConcentration,
        _ rhs: EvaluatedConcentration
    ) -> Bool {
        if lhs.effectiveRange!.lowerBound != rhs.effectiveRange!.lowerBound {
            return lhs.effectiveRange!.lowerBound < rhs.effectiveRange!.lowerBound
        }
        if lhs.effectiveRange!.upperBound != rhs.effectiveRange!.upperBound {
            return lhs.effectiveRange!.upperBound < rhs.effectiveRange!.upperBound
        }
        return lhs.binding.id < rhs.binding.id
    }

    func evaluatedVentilationOrder(
        _ lhs: EvaluatedVentilation,
        _ rhs: EvaluatedVentilation
    ) -> Bool {
        if lhs.effectiveRange!.lowerBound != rhs.effectiveRange!.lowerBound {
            return lhs.effectiveRange!.lowerBound < rhs.effectiveRange!.lowerBound
        }
        if lhs.effectiveRange!.upperBound != rhs.effectiveRange!.upperBound {
            return lhs.effectiveRange!.upperBound < rhs.effectiveRange!.upperBound
        }
        return lhs.binding.id < rhs.binding.id
    }

    func deduplicate<Element: Hashable>(
        _ elements: [Element],
        id: KeyPath<Element, String>,
        conflict: (String) -> ExposureAlignmentError
    ) throws -> [Element] {
        var byId: [String: Element] = [:]
        for element in elements {
            let elementId = element[keyPath: id]
            if let existing = byId[elementId] {
                guard existing == element else { throw conflict(elementId) }
            } else {
                byId[elementId] = element
            }
        }
        return byId.values.sorted { $0[keyPath: id] < $1[keyPath: id] }
    }
}
