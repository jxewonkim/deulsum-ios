import type { SubwayClient } from './subway-client.ts';
import type { SubwayRuntimeConfig } from './config.ts';
import { AirDataError, errorCode } from './errors.ts';
import { normalizeSubwayRows } from './subway-normalizer.ts';
import type { SubwayObservationStore } from './subway-store.ts';
import { parseSubwayRawHourInput } from './subway-time.ts';

export interface SubwayCollectionSummary {
  outcome: 'succeeded' | 'empty';
  rawRows: number;
  selectedRows: number;
  excludedPointRows: number;
  normalizedObservations: number;
  insertedRevisions: number;
  exactDuplicates: number;
  batchDuplicates: number;
  upstreamRequests: number;
}

export interface SubwayCollectorOptions {
  now?: () => Date;
}

export async function collectSubwayOnce(
  config: SubwayRuntimeConfig,
  store: SubwayObservationStore,
  client: SubwayClient,
  rawHour: string,
  options: SubwayCollectorOptions = {},
): Promise<SubwayCollectionSummary> {
  if (!config.identity || !config.publicApiKey) {
    throw new AirDataError('subway_collection_not_configured');
  }
  const validatedRawHour = parseSubwayRawHourInput(rawHour);
  const now = options.now ?? (() => new Date());
  const reservation = store.reserveCollection(config.identity, validatedRawHour, now());
  try {
    const upstream = await client.collect(config.identity, validatedRawHour, config.publicApiKey);
    if (upstream.totalCount === 0) {
      store.completeEmpty(reservation.attemptId, now());
      return {
        outcome: 'empty',
        rawRows: 0,
        selectedRows: 0,
        excludedPointRows: 0,
        normalizedObservations: 0,
        insertedRevisions: 0,
        exactDuplicates: 0,
        batchDuplicates: 0,
        upstreamRequests: upstream.requestCount,
      };
    }

    const receivedAt = now().toISOString();
    const normalized = normalizeSubwayRows(
      upstream.rows,
      config.identity,
      validatedRawHour,
      receivedAt,
    );
    if (normalized.observations.length === 0) {
      throw new AirDataError('configured_point_not_found');
    }
    const committed = store.commitCollection(
      reservation.attemptId,
      now(),
      upstream.rows.length,
      normalized.observations.length,
      normalized.observations,
    );
    return {
      outcome: 'succeeded',
      rawRows: upstream.rows.length,
      selectedRows: normalized.observations.length,
      excludedPointRows: normalized.excludedPointRows,
      normalizedObservations: normalized.observations.length - committed.batchDuplicates,
      insertedRevisions: committed.insertedRevisions,
      exactDuplicates: committed.exactDuplicates,
      batchDuplicates: committed.batchDuplicates,
      upstreamRequests: upstream.requestCount,
    };
  } catch (error) {
    try {
      store.failCollection(reservation.attemptId, now(), errorCode(error));
    } catch {
      throw new AirDataError('subway_database_unavailable');
    }
    throw error;
  }
}
