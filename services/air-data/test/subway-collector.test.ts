import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { SubwayClient } from '../src/subway-client.ts';
import { collectSubwayOnce } from '../src/subway-collector.ts';
import { createRuntimeConfig } from '../src/config.ts';
import { AirDataError } from '../src/errors.ts';
import { SubwayObservationStore } from '../src/subway-store.ts';

function payload(items: object[]): object {
  return {
    header: { resultCode: '200', resultMsg: 'synthetic upstream message' },
    body: { pageNo: 1, numOfRows: 100, totalCount: items.length, items },
  };
}

function clientFor(items: object[]): SubwayClient {
  return new SubwayClient({
    fetchImplementation: (async () => new Response(JSON.stringify(payload(items)))) as typeof fetch,
  });
}

function clock(...values: string[]): () => Date {
  let index = 0;
  return () => new Date(values[Math.min(index++, values.length - 1)]);
}

function row(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    msrmtDt: '2026091307',
    pstnNm: '합성도시',
    slineNm: '합성1호선',
    brnchNm: '합성역',
    operInstNm: '합성기관',
    artclNm: 'PM2.5',
    msrmtVlNumv: 0,
    msinSttsIndctSeNm: '정상',
    ...overrides,
  };
}

function configured(path: string) {
  return createRuntimeConfig({
    AIR_DATA_DB_PATH: join(join(path, '..'), 'outdoor.sqlite3'),
    AIR_DATA_SUBWAY_DB_PATH: path,
    AIR_DATA_SUBWAY_LOCATION_NAME: '합성도시',
    AIR_DATA_SUBWAY_LINE_NAME: '합성1호선',
    AIR_DATA_SUBWAY_BRANCH_NAME: '합성역',
    AIR_DATA_SUBWAY_OPERATOR_NAME: '합성기관',
    AIR_DATA_SUBWAY_REGION_ID: 'synthetic-subway',
    AIR_DATA_PUBLIC_SUBWAY_API_KEY: 'synthetic-key',
  }).subway;
}

test('subway collector commits one configured point, preserves exact duplicates, and excludes other points', async () => {
  const directory = mkdtempSync(join(tmpdir(), 'deulsum-subway-collector-'));
  const path = join(directory, 'subway.sqlite3');
  const config = configured(path);
  const store = new SubwayObservationStore(path);
  try {
    const result = await collectSubwayOnce(
      config,
      store,
      clientFor([
        row(),
        row(),
        row({ brnchNm: '다른역', msrmtVlNumv: 99 }),
      ]),
      '2026091307',
      { now: clock('2026-09-14T00:00:00Z', '2026-09-14T00:00:01Z', '2026-09-14T00:00:02Z') },
    );
    assert.deepEqual(result, {
      outcome: 'succeeded',
      rawRows: 3,
      selectedRows: 2,
      excludedPointRows: 1,
      normalizedObservations: 1,
      insertedRevisions: 1,
      exactDuplicates: 0,
      batchDuplicates: 1,
      upstreamRequests: 1,
    });
    const stored = store.query('synthetic-subway', '2026091307', '2026091308', 1_000);
    assert.equal(stored.items.length, 1);
    assert.equal(stored.items[0].numericValue, 0);
    assert.equal(stored.items[0].unit, null);
    assert.equal(stored.items[0].exposureEligible, false);
  } finally {
    store.close();
    rmSync(directory, { recursive: true, force: true });
  }
});

test('empty collection updates attempt status but preserves cache and last data success', async () => {
  const directory = mkdtempSync(join(tmpdir(), 'deulsum-subway-empty-'));
  const path = join(directory, 'subway.sqlite3');
  const config = configured(path);
  const store = new SubwayObservationStore(path);
  try {
    await collectSubwayOnce(
      config,
      store,
      clientFor([row()]),
      '2026091307',
      { now: clock('2026-09-14T00:00:00Z', '2026-09-14T00:00:01Z', '2026-09-14T00:00:02Z') },
    );
    const empty = await collectSubwayOnce(
      config,
      store,
      clientFor([]),
      '2020010100',
      { now: clock('2026-09-14T00:15:00Z', '2026-09-14T00:15:01Z') },
    );
    assert.equal(empty.outcome, 'empty');
    const stored = store.query('synthetic-subway', '2026091307', '2026091308', 1_000);
    assert.equal(stored.items.length, 1);
    assert.equal(stored.collection.lastStatus, 'empty');
    assert.equal(stored.collection.lastSuccessAt, '2026-09-14T00:00:02.000Z');
    assert.equal(stored.collection.lastCompletedAt, '2026-09-14T00:15:01.000Z');
  } finally {
    store.close();
    rmSync(directory, { recursive: true, force: true });
  }
});

test('point-not-found and a later malformed row fail the whole batch without replacing prior cache', async () => {
  const directory = mkdtempSync(join(tmpdir(), 'deulsum-subway-failure-'));
  const path = join(directory, 'subway.sqlite3');
  const config = configured(path);
  const store = new SubwayObservationStore(path);
  try {
    await collectSubwayOnce(
      config,
      store,
      clientFor([row({ msrmtVlNumv: 7 })]),
      '2026091307',
      { now: clock('2026-09-14T00:00:00Z', '2026-09-14T00:00:01Z', '2026-09-14T00:00:02Z') },
    );
    await assert.rejects(
      () => collectSubwayOnce(
        config,
        store,
        clientFor([row({ brnchNm: '다른역' })]),
        '2026091307',
        { now: clock('2026-09-14T00:15:00Z', '2026-09-14T00:15:01Z', '2026-09-14T00:15:02Z') },
      ),
      (error) => error instanceof AirDataError && error.code === 'configured_point_not_found',
    );
    await assert.rejects(
      () => collectSubwayOnce(
        config,
        store,
        clientFor([row({ msrmtDt: '2026091307' }), row({ artclNm: 'PM10' })]),
        '2026091307',
        { now: clock('2026-09-14T00:30:00Z', '2026-09-14T00:30:01Z', '2026-09-14T00:30:02Z') },
      ),
      (error) => error instanceof AirDataError && error.code === 'upstream_schema_error',
    );
    const stored = store.query('synthetic-subway', '2026091307', '2026091308', 1_000);
    assert.equal(stored.items.length, 1);
    assert.equal(stored.items[0].numericValue, 7);
    assert.equal(stored.collection.lastStatus, 'failed');
    assert.equal(stored.collection.lastErrorCode, 'upstream_schema_error');
  } finally {
    store.close();
    rmSync(directory, { recursive: true, force: true });
  }
});

test('subway collector requires the exact point set and decoded key before reserving any request budget', async () => {
  const store = new SubwayObservationStore(':memory:');
  try {
    const unconfigured = createRuntimeConfig({
      AIR_DATA_DB_PATH: ':memory:',
      AIR_DATA_SUBWAY_DB_PATH: 'subway-memory',
    }).subway;
    await assert.rejects(
      () => collectSubwayOnce(unconfigured, store, clientFor([]), '2026091307'),
      (error) => error instanceof AirDataError && error.code === 'subway_collection_not_configured',
    );
    assert.equal(store.storageCounts().collection_attempts, 0);
    assert.throws(
      () => createRuntimeConfig({
        AIR_DATA_SUBWAY_LOCATION_NAME: '합성도시',
        AIR_DATA_PUBLIC_SUBWAY_API_KEY: 'synthetic-key',
      }),
      (error) => error instanceof AirDataError && error.code === 'invalid_configuration',
    );
  } finally {
    store.close();
  }
});
