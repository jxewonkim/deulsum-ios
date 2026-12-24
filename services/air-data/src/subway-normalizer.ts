import { createHash } from 'node:crypto';

import { AirDataError } from './errors.ts';
import {
  SUBWAY_ADAPTER_VERSION,
  SUBWAY_SOURCE_ID,
  subwayLogicalId,
  type NormalizedSubwayObservation,
  type SubwayObservationQuality,
  type SubwayPointIdentity,
  type SubwayRawValueType,
} from './subway-domain.ts';
import { parseSubwayRawHourUpstream } from './subway-time.ts';

type JsonObject = Record<string, unknown>;

export interface ParsedSubwayPage {
  pageNo: number;
  numOfRows: number;
  totalCount: number;
  items: JsonObject[];
}

export interface NormalizedSubwayBatch {
  observations: NormalizedSubwayObservation[];
  excludedPointRows: number;
}

function object(value: unknown): JsonObject {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new AirDataError('upstream_schema_error');
  }
  return value as JsonObject;
}

function integer(value: unknown): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 0) {
    throw new AirDataError('upstream_schema_error');
  }
  return value;
}

export function parseSubwayPage(payload: unknown): ParsedSubwayPage {
  const envelope = object(payload);
  const header = object(envelope.header);
  if (typeof header.resultCode !== 'string') throw new AirDataError('upstream_schema_error');
  if (header.resultCode !== '200') {
    if (/AUTH|KEY|SERVICE_KEY|20|30|401|403/i.test(header.resultCode)) {
      throw new AirDataError('upstream_authentication_failed');
    }
    throw new AirDataError('upstream_service_error');
  }
  const body = object(envelope.body);
  if (!Array.isArray(body.items)) throw new AirDataError('upstream_schema_error');
  return {
    pageNo: integer(body.pageNo),
    numOfRows: integer(body.numOfRows),
    totalCount: integer(body.totalCount),
    items: body.items.map(object),
  };
}

const CONTROL_PATTERN = /\p{Cc}/u;

function requiredLabel(row: JsonObject, key: string): string {
  const value = row[key];
  if (
    typeof value !== 'string'
    || value === ''
    || value !== value.trim()
    || value.length > 100
    || CONTROL_PATTERN.test(value)
  ) {
    throw new AirDataError('upstream_schema_error');
  }
  return value;
}

function rawValue(row: JsonObject): {
  present: boolean;
  type: SubwayRawValueType;
  value: string | null;
  numericValue: number | null;
  quality: SubwayObservationQuality;
  qualityReason: string;
} {
  if (!Object.hasOwn(row, 'msrmtVlNumv')) {
    return {
      present: false,
      type: 'missing',
      value: null,
      numericValue: null,
      quality: 'missing',
      qualityReason: 'missing_field',
    };
  }
  const value = row.msrmtVlNumv;
  if (value === null) {
    return {
      present: true,
      type: 'null',
      value: null,
      numericValue: null,
      quality: 'missing',
      qualityReason: 'null_value',
    };
  }
  if (typeof value === 'number') {
    if (Number.isFinite(value) && value >= 0) {
      return {
        present: true,
        type: 'number',
        value: String(value),
        numericValue: value,
        quality: 'numeric_unverified',
        qualityReason: 'numeric_format_only',
      };
    }
    return {
      present: true,
      type: 'number',
      value: String(value),
      numericValue: null,
      quality: 'invalid_value',
      qualityReason: Number.isFinite(value) ? 'negative_value' : 'non_finite_value',
    };
  }
  if (typeof value === 'string') {
    if (value.length > 100) throw new AirDataError('upstream_schema_error');
    const blank = value.trim() === '';
    const marker = value === '-';
    return {
      present: true,
      type: 'string',
      value,
      numericValue: null,
      quality: blank || marker ? 'missing' : 'invalid_type',
      qualityReason: blank ? 'blank_value' : marker ? 'missing_marker' : 'unexpected_string_value',
    };
  }
  throw new AirDataError('upstream_schema_error');
}

function rawStatus(row: JsonObject): { present: boolean; value: string | null } {
  if (!Object.hasOwn(row, 'msinSttsIndctSeNm')) return { present: false, value: null };
  const value = row.msinSttsIndctSeNm;
  if (value === null) return { present: true, value: null };
  if (typeof value !== 'string' || value.length > 100) {
    throw new AirDataError('upstream_schema_error');
  }
  return { present: true, value };
}

function digestContent(input: Omit<NormalizedSubwayObservation, 'logicalId' | 'contentDigest' | 'receivedAt'>): string {
  return createHash('sha256').update(JSON.stringify({
    rawTime: input.rawTime,
    rawValuePresent: input.rawValuePresent,
    rawValueType: input.rawValueType,
    rawValue: input.rawValue,
    rawStatusPresent: input.rawStatusPresent,
    rawStatus: input.rawStatus,
    numericValue: input.numericValue,
    quality: input.quality,
    qualityReason: input.qualityReason,
    adapterVersion: input.adapterVersion,
  })).digest('hex');
}

export function normalizeSubwayRows(
  rows: JsonObject[],
  identity: SubwayPointIdentity,
  requestedRawHour: string,
  receivedAt: string,
): NormalizedSubwayBatch {
  parseSubwayRawHourUpstream(requestedRawHour);
  const selected: NormalizedSubwayObservation[] = [];
  let excludedPointRows = 0;

  for (const row of rows) {
    const rawTime = parseSubwayRawHourUpstream(requiredLabel(row, 'msrmtDt'));
    const locationName = requiredLabel(row, 'pstnNm');
    const lineName = requiredLabel(row, 'slineNm');
    const branchName = requiredLabel(row, 'brnchNm');
    const operatorName = requiredLabel(row, 'operInstNm');
    const articleName = requiredLabel(row, 'artclNm');
    if (
      rawTime !== requestedRawHour
      || locationName !== identity.locationName
      || lineName !== identity.lineName
      || articleName !== 'PM2.5'
    ) {
      throw new AirDataError('upstream_schema_error');
    }

    const value = rawValue(row);
    const status = rawStatus(row);
    if (branchName !== identity.branchName || operatorName !== identity.operatorName) {
      excludedPointRows += 1;
      continue;
    }

    const base = {
      sourceId: SUBWAY_SOURCE_ID,
      adapterVersion: SUBWAY_ADAPTER_VERSION,
      pointId: identity.pointId,
      regionId: identity.regionId,
      rawTime,
      rawValuePresent: value.present,
      rawValueType: value.type,
      rawValue: value.value,
      rawStatusPresent: status.present,
      rawStatus: status.value,
      numericValue: value.numericValue,
      quality: value.quality,
      qualityReason: value.qualityReason,
    } satisfies Omit<NormalizedSubwayObservation, 'logicalId' | 'contentDigest' | 'receivedAt'>;
    selected.push({
      ...base,
      logicalId: subwayLogicalId(identity.pointId, rawTime),
      receivedAt,
      contentDigest: digestContent(base),
    });
  }
  return { observations: selected, excludedPointRows };
}
