export const SOURCE_ID = 'airkorea';
export const ADAPTER_VERSION = 'airkorea-outdoor-v1';
export const UNIT = 'ug/m3';
export const TIME_ZONE_ASSUMPTION = 'Asia/Seoul';

export type Pollutant = 'pm25' | 'pm10';
export type ObservationQuality =
  | 'value_unverified'
  | 'missing'
  | 'invalid_value'
  | 'flagged';

export interface CollectionIdentity {
  stationName: string;
  stationId: string;
  regionId: string;
}

export interface NormalizedObservation {
  logicalId: string;
  sourceId: string;
  stationId: string;
  stationName: string;
  stationNameOrigin: 'response_match' | 'request_scope';
  regionId: string;
  pollutant: Pollutant;
  rawTime: string;
  observedAt: string;
  timeZoneAssumption: string;
  rawValuePresent: boolean;
  rawValue: string | null;
  rawFlagPresent: boolean;
  rawFlag: string | null;
  value: number | null;
  quality: ObservationQuality;
  qualityReason: string;
  receivedAt: string;
  contentDigest: string;
  adapterVersion: string;
}

export interface StoredObservation extends NormalizedObservation {
  revision: number;
  lastReceivedAt: string;
  seenCount: number;
  unit: typeof UNIT;
  environment: 'outdoor';
  semanticValidation: 'pending';
  exposureEligible: false;
  intervalStart: null;
  intervalEnd: null;
}

export interface CollectionAttemptStatus {
  lastAttemptAt: string | null;
  lastSuccessAt: string | null;
  lastStatus: 'never' | 'started' | 'succeeded' | 'failed';
  lastErrorCode: string | null;
}

export interface ObservationQueryResult {
  identity: CollectionIdentity;
  items: StoredObservation[];
  collection: CollectionAttemptStatus;
}
