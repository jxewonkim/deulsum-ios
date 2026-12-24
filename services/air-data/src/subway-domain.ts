import { createHash } from 'node:crypto';

export const SUBWAY_SOURCE_ID = 'keco_subway_realtime';
export const SUBWAY_ADAPTER_VERSION = 'subway-realtime-v1';

export type SubwayRawValueType = 'missing' | 'null' | 'number' | 'string';
export type SubwayObservationQuality =
  | 'numeric_unverified'
  | 'missing'
  | 'invalid_type'
  | 'invalid_value';

export interface SubwayPointIdentity {
  locationName: string;
  lineName: string;
  branchName: string;
  operatorName: string;
  pointId: string;
  regionId: string;
}

export interface NormalizedSubwayObservation {
  logicalId: string;
  sourceId: typeof SUBWAY_SOURCE_ID;
  adapterVersion: typeof SUBWAY_ADAPTER_VERSION;
  pointId: string;
  regionId: string;
  rawTime: string;
  rawValuePresent: boolean;
  rawValueType: SubwayRawValueType;
  rawValue: string | null;
  rawStatusPresent: boolean;
  rawStatus: string | null;
  numericValue: number | null;
  quality: SubwayObservationQuality;
  qualityReason: string;
  receivedAt: string;
  contentDigest: string;
}

export interface StoredSubwayObservation extends NormalizedSubwayObservation {
  revision: number;
  lastReceivedAt: string;
  seenCount: number;
  environment: 'subway_platform';
  pollutant: 'pm25';
  observedAt: null;
  timeZone: null;
  unit: null;
  unitStatus: 'pending';
  statusValidation: 'pending';
  semanticValidation: 'pending';
  exposureEligible: false;
  intervalStart: null;
  intervalEnd: null;
}

export interface SubwayCollectionStatus {
  lastAttemptAt: string | null;
  lastCompletedAt: string | null;
  lastSuccessAt: string | null;
  lastStatus: 'never' | 'started' | 'succeeded' | 'empty' | 'failed';
  lastErrorCode: string | null;
  rawHour: string | null;
}

export interface SubwayObservationQueryResult {
  identity: SubwayPointIdentity;
  items: StoredSubwayObservation[];
  collection: SubwayCollectionStatus;
}

function stableId(parts: string[]): string {
  const hash = createHash('sha256');
  for (const part of parts) {
    const bytes = Buffer.from(part, 'utf8');
    const length = Buffer.allocUnsafe(4);
    length.writeUInt32BE(bytes.length);
    hash.update(length);
    hash.update(bytes);
  }
  return hash.digest('hex');
}

export function subwayPointId(
  locationName: string,
  lineName: string,
  branchName: string,
  operatorName: string,
): string {
  return `${SUBWAY_SOURCE_ID}:${stableId([
    locationName,
    lineName,
    branchName,
    operatorName,
  ])}`;
}

export function subwayLogicalId(pointId: string, rawTime: string): string {
  return stableId([SUBWAY_SOURCE_ID, pointId, 'subway_platform', 'pm25', rawTime]);
}
