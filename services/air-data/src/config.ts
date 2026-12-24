import { fileURLToPath } from 'node:url';

import { stationId } from './airkorea-normalizer.ts';
import type { CollectionIdentity } from './domain.ts';
import { AirDataError } from './errors.ts';
import { subwayPointId, type SubwayPointIdentity } from './subway-domain.ts';

export const LOOPBACK_HOST = '127.0.0.1';
export const DEFAULT_PORT = 3000;
export const DEFAULT_DB_PATH = fileURLToPath(new URL('../.data/air-data.sqlite3', import.meta.url));
export const DEFAULT_SUBWAY_DB_PATH = fileURLToPath(new URL('../.data/subway.sqlite3', import.meta.url));
export const REGION_ID_PATTERN = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/;

export type PublicApiKeyState = 'not_configured' | 'configured';

export interface RuntimeConfig {
  host: typeof LOOPBACK_HOST;
  port: number;
  databasePath: string;
  identity: CollectionIdentity | null;
  publicApiKeyState: PublicApiKeyState;
  publicApiKey: string | null;
  subway: SubwayRuntimeConfig;
}

export interface SubwayRuntimeConfig {
  databasePath: string;
  identity: SubwayPointIdentity | null;
  publicApiKeyState: PublicApiKeyState;
  publicApiKey: string | null;
}

const CONTROL_PATTERN = /\p{Cc}/u;

function configuredText(raw: string | undefined, maximumLength: number): string | null {
  if (raw === undefined || raw === '') return null;
  if (raw !== raw.trim() || raw.length > maximumLength || CONTROL_PATTERN.test(raw)) {
    throw new AirDataError('invalid_configuration');
  }
  return raw;
}

export function createRuntimeConfig(env: NodeJS.ProcessEnv = process.env): RuntimeConfig {
  const rawPort = env.AIR_DATA_PORT;
  const port = rawPort === undefined || rawPort === '' ? DEFAULT_PORT : Number(rawPort);
  if (!Number.isInteger(port) || port < 1 || port > 65_535) {
    throw new AirDataError('invalid_configuration');
  }

  const databasePath = env.AIR_DATA_DB_PATH === undefined || env.AIR_DATA_DB_PATH === ''
    ? DEFAULT_DB_PATH
    : env.AIR_DATA_DB_PATH;
  if (databasePath === '' || databasePath.length > 4_096 || CONTROL_PATTERN.test(databasePath)) {
    throw new AirDataError('invalid_configuration');
  }

  const stationName = configuredText(env.AIR_DATA_STATION_NAME, 100);
  const regionId = configuredText(env.AIR_DATA_REGION_ID, 64);
  if ((stationName === null) !== (regionId === null)) {
    throw new AirDataError('invalid_configuration');
  }
  if (regionId !== null && !REGION_ID_PATTERN.test(regionId)) {
    throw new AirDataError('invalid_configuration');
  }

  const rawKey = env.AIR_DATA_PUBLIC_API_KEY;
  const publicApiKey = rawKey === undefined || rawKey === '' ? null : rawKey;
  if (
    publicApiKey !== null
    && (publicApiKey.length > 1_024 || /\s/u.test(publicApiKey) || CONTROL_PATTERN.test(publicApiKey))
  ) {
    throw new AirDataError('invalid_configuration');
  }

  const subwayDatabasePath = env.AIR_DATA_SUBWAY_DB_PATH === undefined
      || env.AIR_DATA_SUBWAY_DB_PATH === ''
    ? DEFAULT_SUBWAY_DB_PATH
    : env.AIR_DATA_SUBWAY_DB_PATH;
  if (
    subwayDatabasePath === ''
    || subwayDatabasePath.length > 4_096
    || CONTROL_PATTERN.test(subwayDatabasePath)
    || subwayDatabasePath === databasePath
  ) {
    throw new AirDataError('invalid_configuration');
  }

  const subwayLabels = [
    configuredText(env.AIR_DATA_SUBWAY_LOCATION_NAME, 100),
    configuredText(env.AIR_DATA_SUBWAY_LINE_NAME, 100),
    configuredText(env.AIR_DATA_SUBWAY_BRANCH_NAME, 100),
    configuredText(env.AIR_DATA_SUBWAY_OPERATOR_NAME, 100),
    configuredText(env.AIR_DATA_SUBWAY_REGION_ID, 64),
  ] as const;
  const configuredLabelCount = subwayLabels.filter((value) => value !== null).length;
  if (configuredLabelCount !== 0 && configuredLabelCount !== subwayLabels.length) {
    throw new AirDataError('invalid_configuration');
  }
  const subwayRegionId = subwayLabels[4];
  if (subwayRegionId !== null && !REGION_ID_PATTERN.test(subwayRegionId)) {
    throw new AirDataError('invalid_configuration');
  }

  const rawSubwayKey = env.AIR_DATA_PUBLIC_SUBWAY_API_KEY;
  const subwayPublicApiKey = rawSubwayKey === undefined || rawSubwayKey === '' ? null : rawSubwayKey;
  if (
    subwayPublicApiKey !== null
    && (
      subwayPublicApiKey.length > 1_024
      || /\s/u.test(subwayPublicApiKey)
      || CONTROL_PATTERN.test(subwayPublicApiKey)
    )
  ) {
    throw new AirDataError('invalid_configuration');
  }

  const subwayIdentity: SubwayPointIdentity | null = configuredLabelCount === 0
    ? null
    : {
      locationName: subwayLabels[0]!,
      lineName: subwayLabels[1]!,
      branchName: subwayLabels[2]!,
      operatorName: subwayLabels[3]!,
      pointId: subwayPointId(
        subwayLabels[0]!,
        subwayLabels[1]!,
        subwayLabels[2]!,
        subwayLabels[3]!,
      ),
      regionId: subwayLabels[4]!,
    };

  return {
    host: LOOPBACK_HOST,
    port,
    databasePath,
    identity: stationName === null || regionId === null
      ? null
      : { stationName, stationId: stationId(stationName), regionId },
    publicApiKeyState: publicApiKey === null ? 'not_configured' : 'configured',
    publicApiKey,
    subway: {
      databasePath: subwayDatabasePath,
      identity: subwayIdentity,
      publicApiKeyState: subwayPublicApiKey === null ? 'not_configured' : 'configured',
      publicApiKey: subwayPublicApiKey,
    },
  };
}
