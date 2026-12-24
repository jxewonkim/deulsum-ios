import type { AirKoreaClient } from './airkorea-client.ts';
import { normalizeAirKoreaRows } from './airkorea-normalizer.ts';
import type { RuntimeConfig } from './config.ts';
import { AirDataError, errorCode } from './errors.ts';
import type { ObservationStore } from './observation-store.ts';

export interface CollectionSummary {
  rawRows: number;
  normalizedObservations: number;
  insertedRevisions: number;
  exactDuplicates: number;
  upstreamRequests: number;
}

export interface CollectorOptions {
  now?: () => Date;
}

export async function collectOnce(
  config: RuntimeConfig,
  store: ObservationStore,
  client: AirKoreaClient,
  options: CollectorOptions = {},
): Promise<CollectionSummary> {
  if (!config.identity || !config.publicApiKey) throw new AirDataError('collection_not_configured');
  const now = options.now ?? (() => new Date());
  const reservation = store.reserveCollection(config.identity, now());
  try {
    const upstream = await client.collect(config.identity.stationName, config.publicApiKey);
    const receivedAt = now().toISOString();
    const observations = normalizeAirKoreaRows(upstream.rows, config.identity, receivedAt);
    const committed = store.commitCollection(
      reservation.attemptId,
      now(),
      upstream.rows.length,
      observations,
    );
    return {
      rawRows: upstream.rows.length,
      normalizedObservations: observations.length,
      insertedRevisions: committed.insertedRevisions,
      exactDuplicates: committed.exactDuplicates,
      upstreamRequests: upstream.requestCount,
    };
  } catch (error) {
    try {
      store.failCollection(reservation.attemptId, now(), errorCode(error));
    } catch {
      throw new AirDataError('database_unavailable');
    }
    throw error;
  }
}
