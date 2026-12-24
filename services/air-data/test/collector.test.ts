import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { AirKoreaClient } from '../src/airkorea-client.ts';
import { collectOnce } from '../src/collector.ts';
import { createRuntimeConfig } from '../src/config.ts';
import { AirDataError } from '../src/errors.ts';
import { ObservationStore } from '../src/observation-store.ts';

function payload(items: object[]): object {
  return {
    response: {
      header: { resultCode: '00', resultMsg: 'synthetic upstream message' },
      body: { pageNo: 1, numOfRows: 100, totalCount: items.length, items },
    },
  };
}

function clientFor(items: object[]): AirKoreaClient {
  return new AirKoreaClient({
    fetchImplementation: (async () => new Response(JSON.stringify(payload(items)))) as typeof fetch,
  });
}

function clock(...values: string[]): () => Date {
  let index = 0;
  return () => new Date(values[Math.min(index++, values.length - 1)]);
}

test('collector commits a complete batch and a later invalid row preserves the cache', async () => {
  const directory = mkdtempSync(join(tmpdir(), 'deulsum-air-collector-'));
  const path = join(directory, 'observations.sqlite3');
  const config = createRuntimeConfig({
    AIR_DATA_DB_PATH: path,
    AIR_DATA_STATION_NAME: '종로구',
    AIR_DATA_REGION_ID: 'seoul-jongno',
    AIR_DATA_PUBLIC_API_KEY: 'decoded-key',
  });
  const store = new ObservationStore(path);
  try {
    const success = await collectOnce(
      config,
      store,
      clientFor([{ dataTime: '2026-09-14 09:00', pm10Value: '10', pm25Value: '0' }]),
      { now: clock('2026-09-14T00:00:00Z', '2026-09-14T00:00:01Z', '2026-09-14T00:00:02Z') },
    );
    assert.deepEqual(success, {
      rawRows: 1,
      normalizedObservations: 2,
      insertedRevisions: 2,
      exactDuplicates: 0,
      upstreamRequests: 1,
    });

    await assert.rejects(
      () => collectOnce(
        config,
        store,
        clientFor([
          { dataTime: '2026-09-14 10:00', pm10Value: '20', pm25Value: '5' },
          { dataTime: '2026-02-30 10:00', pm10Value: '30', pm25Value: '6' },
        ]),
        { now: clock('2026-09-14T00:16:00Z', '2026-09-14T00:16:01Z', '2026-09-14T00:16:02Z') },
      ),
      (error) => error instanceof AirDataError && error.code === 'upstream_schema_error',
    );
    const result = store.query(
      'seoul-jongno',
      '2026-09-14T00:00:00.000Z',
      '2026-09-15T00:00:00.000Z',
      1_000,
    );
    assert.equal(result.items.length, 2);
    assert.equal(result.items.find((item) => item.pollutant === 'pm10')?.value, 10);
    assert.equal(result.collection.lastStatus, 'failed');
    assert.equal(result.collection.lastErrorCode, 'upstream_schema_error');
  } finally {
    store.close();
    rmSync(directory, { recursive: true, force: true });
  }
});

test('collector requires local station, region, and raw decoded key before reserving budget', async () => {
  const store = new ObservationStore(':memory:');
  try {
    const unconfigured = createRuntimeConfig({ AIR_DATA_DB_PATH: ':memory:' });
    await assert.rejects(
      () => collectOnce(unconfigured, store, clientFor([])),
      (error) => error instanceof AirDataError && error.code === 'collection_not_configured',
    );
    assert.equal(store.storageCounts().collection_attempts, 0);
    assert.throws(
      () => createRuntimeConfig({
        AIR_DATA_STATION_NAME: '종로구',
        AIR_DATA_REGION_ID: 'seoul-jongno',
        AIR_DATA_PUBLIC_API_KEY: ' key-with-space',
      }),
      (error) => error instanceof AirDataError && error.code === 'invalid_configuration',
    );
  } finally {
    store.close();
  }
});

test('failed and restarted collectors consume the persisted fifteen-minute reservation', async () => {
  const directory = mkdtempSync(join(tmpdir(), 'deulsum-air-cooldown-'));
  const path = join(directory, 'observations.sqlite3');
  const config = createRuntimeConfig({
    AIR_DATA_DB_PATH: path,
    AIR_DATA_STATION_NAME: '종로구',
    AIR_DATA_REGION_ID: 'seoul-jongno',
    AIR_DATA_PUBLIC_API_KEY: 'decoded-key',
  });
  let store = new ObservationStore(path);
  try {
    await assert.rejects(
      () => collectOnce(
        config,
        store,
        new AirKoreaClient({
          fetchImplementation: (async () => new Response('', { status: 429 })) as typeof fetch,
        }),
        { now: clock('2026-09-14T00:00:00Z', '2026-09-14T00:00:01Z') },
      ),
      (error) => error instanceof AirDataError && error.code === 'upstream_rate_limited',
    );
    store.close();
    store = new ObservationStore(path);
    await assert.rejects(
      () => collectOnce(
        config,
        store,
        clientFor([]),
        { now: clock('2026-09-14T00:14:59Z') },
      ),
      (error) => error instanceof AirDataError && error.code === 'collection_cooldown',
    );
  } finally {
    store.close();
    rmSync(directory, { recursive: true, force: true });
  }
});
