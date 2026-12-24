import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';

import { REGION_ID_PATTERN, type RuntimeConfig, type SubwayRuntimeConfig } from './config.ts';
import type { StoredObservation } from './domain.ts';
import { AirDataError } from './errors.ts';
import type { ObservationReader } from './observation-store.ts';
import { parseStrictUtcIso } from './time.ts';
import { SUBWAY_ADAPTER_VERSION, SUBWAY_SOURCE_ID, type StoredSubwayObservation } from './subway-domain.ts';
import type { SubwayObservationReader } from './subway-store.ts';
import { parseSubwayRawHourQuery, rawHourDistance } from './subway-time.ts';

const JSON_HEADERS = {
  'content-type': 'application/json; charset=utf-8',
  'cache-control': 'no-store',
} as const;
const MAX_QUERY_MILLISECONDS = 7 * 24 * 60 * 60 * 1_000;
const MAX_QUERY_ITEMS = 1_000;

function sendJson(response: ServerResponse, statusCode: number, body: object): void {
  response.writeHead(statusCode, JSON_HEADERS);
  response.end(JSON.stringify(body));
}

function sendError(response: ServerResponse, statusCode: number, code: string, message: string): void {
  sendJson(response, statusCode, { error: { code, message } });
}

function publicApiStatus(config: RuntimeConfig): object {
  return {
    status: config.publicApiKeyState,
    message: config.publicApiKeyState === 'configured'
      ? 'A public API key is configured; HTTP requests still never trigger collection.'
      : 'AIR_DATA_PUBLIC_API_KEY is not configured; no public data collection is active.',
  };
}

function subwayPublicApiStatus(config: SubwayRuntimeConfig): object {
  return {
    status: config.publicApiKeyState,
    message: config.publicApiKeyState === 'configured'
      ? 'A subway public API key is configured; HTTP requests still never trigger collection.'
      : 'AIR_DATA_PUBLIC_SUBWAY_API_KEY is not configured; no subway collection is active.',
  };
}

function databaseStatus(config: RuntimeConfig, reader: ObservationReader | null): string {
  if (!reader) return 'unavailable';
  if (!config.identity) return 'collection_not_configured';
  try {
    const pinned = reader.identity();
    if (!pinned) return 'not_collected';
    return sameOutdoorIdentity(pinned, config.identity)
      ? 'available'
      : 'configuration_mismatch';
  } catch {
    return 'unavailable';
  }
}

function subwayDatabaseStatus(
  config: SubwayRuntimeConfig,
  reader: SubwayObservationReader | null,
): string {
  if (!reader) return 'unavailable';
  if (!config.identity) return 'collection_not_configured';
  try {
    const pinned = reader.identity();
    if (!pinned) return 'not_collected';
    return sameSubwayIdentity(pinned, config.identity)
      ? 'available'
      : 'configuration_mismatch';
  } catch {
    return 'unavailable';
  }
}

function sameOutdoorIdentity(
  left: NonNullable<RuntimeConfig['identity']>,
  right: NonNullable<RuntimeConfig['identity']>,
): boolean {
  return left.stationName === right.stationName
    && left.stationId === right.stationId
    && left.regionId === right.regionId;
}

function sameSubwayIdentity(
  left: NonNullable<SubwayRuntimeConfig['identity']>,
  right: NonNullable<SubwayRuntimeConfig['identity']>,
): boolean {
  return left.locationName === right.locationName
    && left.lineName === right.lineName
    && left.branchName === right.branchName
    && left.operatorName === right.operatorName
    && left.pointId === right.pointId
    && left.regionId === right.regionId;
}

function parseObservationQuery(url: URL): { regionId: string; from: string; to: string } {
  const allowed = new Set(['regionId', 'from', 'to']);
  for (const key of url.searchParams.keys()) {
    if (!allowed.has(key)) throw new AirDataError('invalid_query');
  }
  const values = Object.fromEntries([...allowed].map((key) => [key, url.searchParams.getAll(key)]));
  if (values.regionId.length !== 1 || values.from.length !== 1 || values.to.length !== 1) {
    throw new AirDataError('invalid_query');
  }
  if (!REGION_ID_PATTERN.test(values.regionId[0])) throw new AirDataError('invalid_query');
  const fromDate = parseStrictUtcIso(values.from[0]);
  const toDate = parseStrictUtcIso(values.to[0]);
  const duration = toDate.getTime() - fromDate.getTime();
  if (duration <= 0 || duration > MAX_QUERY_MILLISECONDS) throw new AirDataError('invalid_query');
  return { regionId: values.regionId[0], from: fromDate.toISOString(), to: toDate.toISOString() };
}

function publicObservation(item: StoredObservation): object {
  return {
    id: item.logicalId,
    revision: item.revision,
    sourceId: item.sourceId,
    stationId: item.stationId,
    stationName: item.stationName,
    stationNameOrigin: item.stationNameOrigin,
    regionId: item.regionId,
    environment: item.environment,
    pollutant: item.pollutant,
    unit: item.unit,
    rawTime: item.rawTime,
    observedAt: item.observedAt,
    timeZoneAssumption: item.timeZoneAssumption,
    rawValue: { present: item.rawValuePresent, value: item.rawValue },
    rawFlag: { present: item.rawFlagPresent, value: item.rawFlag },
    value: item.value,
    quality: { status: item.quality, reason: item.qualityReason },
    receivedAt: item.receivedAt,
    lastReceivedAt: item.lastReceivedAt,
    adapterVersion: item.adapterVersion,
    semanticValidation: item.semanticValidation,
    exposureEligible: item.exposureEligible,
    intervalStart: item.intervalStart,
    intervalEnd: item.intervalEnd,
  };
}

function publicSubwayObservation(item: StoredSubwayObservation): object {
  return {
    id: item.logicalId,
    revision: item.revision,
    sourceId: item.sourceId,
    adapterVersion: item.adapterVersion,
    pointId: item.pointId,
    regionId: item.regionId,
    environment: item.environment,
    pollutant: item.pollutant,
    rawTime: item.rawTime,
    observedAt: item.observedAt,
    timeZone: item.timeZone,
    unit: item.unit,
    unitStatus: item.unitStatus,
    rawValue: {
      present: item.rawValuePresent,
      type: item.rawValueType,
      value: item.rawValue,
    },
    rawStatus: { present: item.rawStatusPresent, value: item.rawStatus },
    numericValue: item.numericValue,
    quality: { status: item.quality, reason: item.qualityReason },
    statusValidation: item.statusValidation,
    receivedAt: item.receivedAt,
    lastReceivedAt: item.lastReceivedAt,
    semanticValidation: item.semanticValidation,
    exposureEligible: item.exposureEligible,
    intervalStart: item.intervalStart,
    intervalEnd: item.intervalEnd,
  };
}

function handleObservationQuery(
  config: RuntimeConfig,
  reader: ObservationReader | null,
  url: URL,
  response: ServerResponse,
): void {
  if (!config.identity) {
    sendError(response, 503, 'collection_not_configured', 'A station and region must be configured locally.');
    return;
  }
  if (!reader) {
    sendError(response, 503, 'database_unavailable', 'The observation database is unavailable.');
    return;
  }
  let query: ReturnType<typeof parseObservationQuery>;
  try {
    query = parseObservationQuery(url);
  } catch {
    sendError(response, 400, 'invalid_query', 'Use one regionId, from, and to value with strict UTC Z timestamps.');
    return;
  }
  if (query.regionId !== config.identity.regionId) {
    sendError(response, 404, 'region_not_found', 'The requested region is not configured.');
    return;
  }
  try {
    const pinned = reader.identity();
    if (pinned && !sameOutdoorIdentity(pinned, config.identity)) {
      sendError(response, 503, 'configuration_mismatch', 'The database belongs to a different station or region.');
      return;
    }
    const result = reader.query(query.regionId, query.from, query.to, MAX_QUERY_ITEMS);
    sendJson(response, 200, {
      status: result.items.length === 0 ? 'empty' : 'available',
      region: {
        id: result.identity.regionId,
        stationId: result.identity.stationId,
        stationName: result.identity.stationName,
      },
      range: { from: query.from, to: query.to, semantics: '[from,to)' },
      source: { id: 'airkorea', adapterVersion: 'airkorea-outdoor-v1' },
      semanticValidation: 'pending',
      exposureEligible: false,
      intervalStart: null,
      intervalEnd: null,
      collection: result.collection,
      items: result.items.map(publicObservation),
    });
  } catch (error) {
    if (error instanceof AirDataError && error.code === 'result_limit_exceeded') {
      sendError(response, 400, 'result_limit_exceeded', 'Reduce the requested time range.');
      return;
    }
    if (error instanceof AirDataError && error.code === 'collection_not_configured') {
      sendError(response, 503, 'collection_not_configured', 'No collection configuration is stored.');
      return;
    }
    sendError(response, 503, 'database_unavailable', 'The observation database is unavailable.');
  }
}

function parseSubwayObservationQuery(url: URL): {
  regionId: string;
  fromRaw: string;
  toRaw: string;
} {
  const allowed = new Set(['regionId', 'fromRaw', 'toRaw']);
  for (const key of url.searchParams.keys()) {
    if (!allowed.has(key)) throw new AirDataError('invalid_query');
  }
  const values = Object.fromEntries([...allowed].map((key) => [key, url.searchParams.getAll(key)]));
  if (values.regionId.length !== 1 || values.fromRaw.length !== 1 || values.toRaw.length !== 1) {
    throw new AirDataError('invalid_query');
  }
  if (!REGION_ID_PATTERN.test(values.regionId[0])) throw new AirDataError('invalid_query');
  const fromRaw = parseSubwayRawHourQuery(values.fromRaw[0]);
  const toRaw = parseSubwayRawHourQuery(values.toRaw[0]);
  const distance = rawHourDistance(fromRaw, toRaw);
  if (distance <= 0 || distance > 168) throw new AirDataError('invalid_query');
  return { regionId: values.regionId[0], fromRaw, toRaw };
}

function handleSubwayObservationQuery(
  config: SubwayRuntimeConfig,
  reader: SubwayObservationReader | null,
  url: URL,
  response: ServerResponse,
): void {
  if (!config.identity) {
    sendError(response, 503, 'subway_collection_not_configured', 'A subway point must be configured locally.');
    return;
  }
  if (!reader) {
    sendError(response, 503, 'subway_database_unavailable', 'The subway observation database is unavailable.');
    return;
  }
  let query: ReturnType<typeof parseSubwayObservationQuery>;
  try {
    query = parseSubwayObservationQuery(url);
  } catch {
    sendError(response, 400, 'invalid_query', 'Use one regionId, fromRaw, and toRaw value with strict YYYYMMDDHH labels.');
    return;
  }
  if (query.regionId !== config.identity.regionId) {
    sendError(response, 404, 'region_not_found', 'The requested subway region is not configured.');
    return;
  }

  try {
    const pinned = reader.identity();
    if (pinned && !sameSubwayIdentity(pinned, config.identity)) {
      sendError(response, 503, 'subway_configuration_mismatch', 'The subway database belongs to a different point.');
      return;
    }
    const result = reader.query(query.regionId, query.fromRaw, query.toRaw, MAX_QUERY_ITEMS);
    sendJson(response, 200, {
      status: result.items.length === 0 ? 'empty' : 'available',
      region: { id: result.identity.regionId },
      point: {
        id: result.identity.pointId,
        locationName: result.identity.locationName,
        lineName: result.identity.lineName,
        branchName: result.identity.branchName,
        operatorName: result.identity.operatorName,
      },
      range: {
        fromRaw: query.fromRaw,
        toRaw: query.toRaw,
        semantics: '[fromRaw,toRaw)',
        timeZone: null,
      },
      source: { id: SUBWAY_SOURCE_ID, adapterVersion: SUBWAY_ADAPTER_VERSION },
      unit: null,
      unitStatus: 'pending',
      statusValidation: 'pending',
      semanticValidation: 'pending',
      exposureEligible: false,
      intervalStart: null,
      intervalEnd: null,
      collection: result.collection,
      items: result.items.map(publicSubwayObservation),
    });
  } catch (error) {
    if (error instanceof AirDataError && error.code === 'result_limit_exceeded') {
      sendError(response, 400, 'result_limit_exceeded', 'Reduce the requested raw-hour range.');
      return;
    }
    if (error instanceof AirDataError && error.code === 'subway_collection_not_configured') {
      sendError(response, 503, 'subway_collection_not_configured', 'No subway collection configuration is stored.');
      return;
    }
    sendError(response, 503, 'subway_database_unavailable', 'The subway observation database is unavailable.');
  }
}

function handleRequest(
  config: RuntimeConfig,
  reader: ObservationReader | null,
  subwayReader: SubwayObservationReader | null,
  request: IncomingMessage,
  response: ServerResponse,
): void {
  const method = request.method ?? 'UNKNOWN';
  let url: URL;
  try {
    url = new URL(request.url ?? '/', 'http://localhost');
  } catch {
    sendError(response, 400, 'invalid_request_target', 'Request target must be a valid URL path.');
    return;
  }
  if (method !== 'GET') {
    response.setHeader('allow', 'GET');
    sendError(response, 405, 'method_not_allowed', 'Only GET is supported.');
    return;
  }

  if (url.pathname === '/health') {
    sendJson(response, 200, {
      service: 'air-data',
      status: 'ok',
      publicApi: publicApiStatus(config),
      database: { status: databaseStatus(config, reader) },
      data: {
        status: 'semantic_validation_pending',
        message: 'Stored observations are not yet eligible for exposure calculation.',
      },
      subway: {
        publicApi: subwayPublicApiStatus(config.subway),
        database: { status: subwayDatabaseStatus(config.subway, subwayReader) },
        data: {
          status: 'semantic_validation_pending',
          message: 'Subway observations have unverified time, unit, and status meanings.',
        },
      },
    });
    return;
  }
  if (url.pathname === '/readiness') {
    sendJson(response, 503, {
      service: 'air-data',
      status: 'not_ready',
      reason: 'semantic_validation_pending',
      checks: {
        publicApi: publicApiStatus(config),
        database: { status: databaseStatus(config, reader) },
        semanticValidation: {
          status: 'pending',
          message: 'Live response shape, time meaning, and averaging interval require D06b validation.',
        },
        subway: {
          publicApi: subwayPublicApiStatus(config.subway),
          database: { status: subwayDatabaseStatus(config.subway, subwayReader) },
          semanticValidation: { status: 'pending' },
        },
      },
    });
    return;
  }
  if (url.pathname === '/v1/observations') {
    handleObservationQuery(config, reader, url, response);
    return;
  }
  if (url.pathname === '/v1/subway-observations') {
    handleSubwayObservationQuery(config.subway, subwayReader, url, response);
    return;
  }
  sendError(
    response,
    404,
    'route_not_found',
    'Use GET /health, GET /readiness, GET /v1/observations, or GET /v1/subway-observations.',
  );
}

export function createAirDataServer(
  config: RuntimeConfig,
  reader: ObservationReader | null = null,
  subwayReader: SubwayObservationReader | null = null,
) {
  return createServer((request, response) => {
    try {
      handleRequest(config, reader, subwayReader, request, response);
    } catch {
      let path = '';
      try { path = new URL(request.url ?? '/', 'http://localhost').pathname; } catch { /* fixed fallback below */ }
      if (path === '/health') {
        sendJson(response, 200, {
          service: 'air-data',
          status: 'ok',
          publicApi: publicApiStatus(config),
          database: { status: 'unavailable' },
          data: {
            status: 'semantic_validation_pending',
            message: 'Stored observations are not yet eligible for exposure calculation.',
          },
          subway: {
            publicApi: subwayPublicApiStatus(config.subway),
            database: { status: 'unavailable' },
            data: {
              status: 'semantic_validation_pending',
              message: 'Subway observations have unverified time, unit, and status meanings.',
            },
          },
        });
      } else if (path === '/readiness') {
        sendJson(response, 503, {
          service: 'air-data',
          status: 'not_ready',
          reason: 'semantic_validation_pending',
          checks: {
            database: { status: 'unavailable' },
            subway: { database: { status: 'unavailable' } },
          },
        });
      } else if (path === '/v1/subway-observations') {
        sendError(response, 503, 'subway_database_unavailable', 'The subway observation database is unavailable.');
      } else {
        sendError(response, 503, 'database_unavailable', 'The observation database is unavailable.');
      }
    }
  });
}
