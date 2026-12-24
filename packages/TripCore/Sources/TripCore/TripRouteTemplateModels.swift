import Foundation

public struct TripRouteTemplateSegment: Codable, Hashable, Sendable {
    public let ordinal: Int
    public let startOffset: TimeInterval
    public let endOffset: TimeInterval
    public let environment: TripSegmentEnvironment
    public let activity: TripSegmentActivity
    public let lineLabel: String?
    public let originStationLabel: String?
    public let destinationStationLabel: String?
    public let isTransfer: Bool

    public init(
        ordinal: Int,
        startOffset: TimeInterval,
        endOffset: TimeInterval,
        environment: TripSegmentEnvironment,
        activity: TripSegmentActivity,
        lineLabel: String? = nil,
        originStationLabel: String? = nil,
        destinationStationLabel: String? = nil,
        isTransfer: Bool = false
    ) {
        self.ordinal = ordinal
        self.startOffset = startOffset
        self.endOffset = endOffset
        self.environment = environment
        self.activity = activity
        self.lineLabel = lineLabel
        self.originStationLabel = originStationLabel
        self.destinationStationLabel = destinationStationLabel
        self.isTransfer = isTransfer
    }
}

public struct TripRouteTemplateSummary: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let createdAt: Date
    public let sourceDuration: TimeInterval
    public let sourceSegmentRevision: Int
    public let segmentCount: Int

    public init(
        id: String,
        name: String,
        createdAt: Date,
        sourceDuration: TimeInterval,
        sourceSegmentRevision: Int,
        segmentCount: Int
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.sourceDuration = sourceDuration
        self.sourceSegmentRevision = sourceSegmentRevision
        self.segmentCount = segmentCount
    }
}

public struct TripRouteTemplate: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let createdAt: Date
    public let sourceDuration: TimeInterval
    public let sourceSegmentRevision: Int
    public let segments: [TripRouteTemplateSegment]

    public init(
        id: String,
        name: String,
        createdAt: Date,
        sourceDuration: TimeInterval,
        sourceSegmentRevision: Int,
        segments: [TripRouteTemplateSegment]
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.sourceDuration = sourceDuration
        self.sourceSegmentRevision = sourceSegmentRevision
        self.segments = segments
    }
}

public struct CreateTripRouteTemplateCommand: Hashable, Sendable {
    public let templateId: String
    public let operationId: String
    public let name: String
    public let createdAt: Date
    public let sourceTripId: String
    public let expectedSourceSegmentRevision: Int

    public init(
        templateId: String,
        operationId: String,
        name: String,
        createdAt: Date,
        sourceTripId: String,
        expectedSourceSegmentRevision: Int
    ) {
        self.templateId = templateId
        self.operationId = operationId
        self.name = name
        self.createdAt = createdAt
        self.sourceTripId = sourceTripId
        self.expectedSourceSegmentRevision = expectedSourceSegmentRevision
    }
}

public struct DeleteTripRouteTemplateCommand: Hashable, Sendable {
    public let templateId: String
    public let operationId: String
    public let deletedAt: Date

    public init(templateId: String, operationId: String, deletedAt: Date) {
        self.templateId = templateId
        self.operationId = operationId
        self.deletedAt = deletedAt
    }
}

public struct MaterializeTripRouteTemplateCommand: Hashable, Sendable {
    public let templateId: String
    public let targetTripId: String
    public let expectedTargetSegmentRevision: Int
    public let segmentIds: [String]

    public init(
        templateId: String,
        targetTripId: String,
        expectedTargetSegmentRevision: Int,
        segmentIds: [String]
    ) {
        self.templateId = templateId
        self.targetTripId = targetTripId
        self.expectedTargetSegmentRevision = expectedTargetSegmentRevision
        self.segmentIds = segmentIds
    }
}

public struct MaterializedTripRouteTemplate: Codable, Hashable, Sendable {
    public let templateId: String
    public let templateName: String
    public let targetTripId: String
    public let targetSegmentRevision: Int
    public let segments: [TripSegmentInput]

    public init(
        templateId: String,
        templateName: String,
        targetTripId: String,
        targetSegmentRevision: Int,
        segments: [TripSegmentInput]
    ) {
        self.templateId = templateId
        self.templateName = templateName
        self.targetTripId = targetTripId
        self.targetSegmentRevision = targetSegmentRevision
        self.segments = segments
    }
}
