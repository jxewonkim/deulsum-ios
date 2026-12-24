import { createHash } from 'node:crypto';

import {
  ADAPTER_VERSION,
  SOURCE_ID,
  TIME_ZONE_ASSUMPTION,
  type CollectionIdentity,
  type NormalizedObservation,
  type ObservationQuality,
  type Pollutant,
} from './domain.ts';
import { AirDataError } from './errors.ts';
import { parseAirKoreaTime } from './time.ts';

type JsonObject = Record<string, unknown>;

export interface ParsedAirKoreaPage {
  pageNo: number;
  numOfRows: number;
  totalCount: number;
  items: JsonObject[];
}

function object(value: unknown): JsonObject {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new AirDataError('upstream_schema_error');
  }
  return value as JsonObject;
}

function integer(value: unknown): number {
  if ((typeof value !== 'number' && typeof value !== 'string') || String(value).trim() === '') {
    throw new AirDataError('upstream_schema_error');
  }
  const parsed = Number(value);
  if (!Number.isSafeInteger(parsed) || parsed < 0) throw new AirDataError('upstream_schema_error');
  return parsed;
}

export function parseAirKoreaPage(payload: unknown): ParsedAirKoreaPage {
  const response = object(object(payload).response);
  const header = object(response.header);
  if (String(header.resultCode) !== '00') {
    const code = String(header.resultCode);
    if (/AUTH|KEY|SERVICE_KEY|20|30/i.test(code)) {
      throw new AirDataError('upstream_authentication_failed');
    }
    throw new AirDataError('upstream_service_error');
  }
  const body = object(response.body);
  if (!Array.isArray(body.items)) throw new AirDataError('upstream_schema_error');
  return {
    pageNo: integer(body.pageNo),
    numOfRows: integer(body.numOfRows),
    totalCount: integer(body.totalCount),
    items: body.items.map(object),
  };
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

export function stationId(stationName: string): string {
  return `${SOURCE_ID}:${stableId([stationName.normalize('NFC')])}`;
}

function rawScalar(row: JsonObject, key: string): { present: boolean; value: string | null } {
  const present = Object.hasOwn(row, key);
  if (!present || row[key] === null) return { present, value: null };
  const value = row[key];
  if (typeof value !== 'string' && typeof value !== 'number') {
    throw new AirDataError('upstream_schema_error');
  }
  return { present, value: String(value) };
}

function normalizedValue(
  raw: { present: boolean; value: string | null },
  flag: { present: boolean; value: string | null },
): { value: number | null; quality: ObservationQuality; reason: string } {
  if (flag.value !== null && flag.value !== '') {
    return { value: null, quality: 'flagged', reason: 'upstream_flag_present' };
  }
  if (!raw.present || raw.value === null || raw.value.trim() === '' || raw.value.trim() === '-') {
    return { value: null, quality: 'missing', reason: raw.present ? 'upstream_missing_value' : 'value_field_missing' };
  }
  const numericText = raw.value.trim();
  if (!/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/.test(numericText)) {
    return { value: null, quality: 'invalid_value', reason: 'upstream_invalid_value' };
  }
  const value = Number(numericText);
  if (!Number.isFinite(value) || value < 0) {
    return { value: null, quality: 'invalid_value', reason: 'upstream_invalid_value' };
  }
  return { value, quality: 'value_unverified', reason: flag.present ? 'semantic_validation_pending' : 'flag_field_missing' };
}

function digestContent(input: Omit<NormalizedObservation, 'logicalId' | 'contentDigest' | 'receivedAt'>): string {
  return createHash('sha256').update(JSON.stringify({
    rawTime: input.rawTime,
    rawValuePresent: input.rawValuePresent,
    rawValue: input.rawValue,
    rawFlagPresent: input.rawFlagPresent,
    rawFlag: input.rawFlag,
    value: input.value,
    quality: input.quality,
    qualityReason: input.qualityReason,
    adapterVersion: input.adapterVersion,
    stationNameOrigin: input.stationNameOrigin,
  })).digest('hex');
}

function normalizePollutant(
  row: JsonObject,
  identity: CollectionIdentity,
  rawTime: string,
  observedAt: string,
  receivedAt: string,
  pollutant: Pollutant,
  valueKey: 'pm25Value' | 'pm10Value',
  flagKey: 'pm25Flag' | 'pm10Flag',
  stationNameOrigin: 'response_match' | 'request_scope',
): NormalizedObservation {
  const rawValue = rawScalar(row, valueKey);
  const rawFlag = rawScalar(row, flagKey);
  const normalized = normalizedValue(rawValue, rawFlag);
  const base = {
    sourceId: SOURCE_ID,
    stationId: identity.stationId,
    stationName: identity.stationName,
    stationNameOrigin,
    regionId: identity.regionId,
    pollutant,
    rawTime,
    observedAt,
    timeZoneAssumption: TIME_ZONE_ASSUMPTION,
    rawValuePresent: rawValue.present,
    rawValue: rawValue.value,
    rawFlagPresent: rawFlag.present,
    rawFlag: rawFlag.value,
    value: normalized.value,
    quality: normalized.quality,
    qualityReason: normalized.reason,
    adapterVersion: ADAPTER_VERSION,
  } satisfies Omit<NormalizedObservation, 'logicalId' | 'contentDigest' | 'receivedAt'>;
  return {
    ...base,
    logicalId: stableId([SOURCE_ID, identity.stationId, pollutant, observedAt]),
    receivedAt,
    contentDigest: digestContent(base),
  };
}

export function normalizeAirKoreaRows(
  rows: JsonObject[],
  identity: CollectionIdentity,
  receivedAt: string,
): NormalizedObservation[] {
  const normalized: NormalizedObservation[] = [];
  for (const row of rows) {
    if (typeof row.dataTime !== 'string') throw new AirDataError('upstream_schema_error');
    if (!Object.hasOwn(row, 'pm25Value') && !Object.hasOwn(row, 'pm10Value')) {
      throw new AirDataError('upstream_schema_error');
    }
    let stationNameOrigin: 'response_match' | 'request_scope' = 'request_scope';
    if (Object.hasOwn(row, 'stationName')) {
      if (typeof row.stationName !== 'string' || row.stationName !== identity.stationName) {
        throw new AirDataError('upstream_schema_error');
      }
      stationNameOrigin = 'response_match';
    }
    const observedAt = parseAirKoreaTime(row.dataTime);
    normalized.push(
      normalizePollutant(row, identity, row.dataTime, observedAt, receivedAt, 'pm25', 'pm25Value', 'pm25Flag', stationNameOrigin),
      normalizePollutant(row, identity, row.dataTime, observedAt, receivedAt, 'pm10', 'pm10Value', 'pm10Flag', stationNameOrigin),
    );
  }
  return normalized;
}
