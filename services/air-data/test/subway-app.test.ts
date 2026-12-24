import assert from 'node:assert/strict';
import test from 'node:test';

import { createAirDataServer } from '../src/app.ts';
import { createRuntimeConfig } from '../src/config.ts';
import { AirDataError } from '../src/errors.ts';
import { normalizeSubwayRows } from '../src/subway-normalizer.ts';
import { SubwayObservationStore, type SubwayObservationReader } from '../src/subway-store.ts';

function configured() {
  return createRuntimeConfig({
    AIR_DATA_DB_PATH: 'synthetic-outdoor.sqlite3',
    AIR_DATA_SUBWAY_DB_PATH: ':memory:',
    AIR_DATA_SUBWAY_LOCATION_NAME: '합성도시',
    AIR_DATA_SUBWAY_LINE_NAME: '합성1호선',
    AIR_DATA_SUBWAY_BRANCH_NAME: '합성역',
    AIR_DATA_SUBWAY_OPERATOR_NAME: '합성기관',
    AIR_DATA_SUBWAY_REGION_ID: 'synthetic-subway',
    AIR_DATA_PUBLIC_SUBWAY_API_KEY: 'canary-subway',
  });
}

async function withServer(
  reader: SubwayObservationReader | null,
  run: (baseUrl: string) => Promise<void>,
  config = configured(),
): Promise<void> {
  const server = createAirDataServer(config, null, reader);
  await new Promise<void>((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', resolve);
  });
  try {
    const address = server.address();
    assert.ok(address && typeof address !== 'string');
    await run(`http://127.0.0.1:${address.port}`);
  } finally {
    await new Promise<void>((resolve, reject) => server.close((error) => (error ? reject(error) : resolve())));
  }
}

test('subway query returns the stored revision with raw labels and all semantic gates still pending', async () => {
  const config = configured();
  assert.ok(config.subway.identity);
  const store = new SubwayObservationStore(':memory:');
  store.pinConfiguration(config.subway.identity);
  store.reserveCollection(config.subway.identity, '2026091307', new Date('2026-09-14T00:00:00Z'), 'http');
  const observations = normalizeSubwayRows([{
    msrmtDt: '2026091307',
    pstnNm: '합성도시',
    slineNm: '합성1호선',
    brnchNm: '합성역',
    operInstNm: '합성기관',
    artclNm: 'PM2.5',
    msrmtVlNumv: 0,
    msinSttsIndctSeNm: '정상\n원문',
  }], config.subway.identity, '2026091307', '2026-09-14T00:00:01.000Z').observations;
  store.commitCollection('http', new Date('2026-09-14T00:00:02Z'), 1, 1, observations);

  try {
    await withServer(store, async (baseUrl) => {
      const response = await fetch(
        `${baseUrl}/v1/subway-observations?regionId=synthetic-subway&fromRaw=2026091307&toRaw=2026091308`,
      );
      assert.equal(response.status, 200);
      assert.equal(response.headers.get('cache-control'), 'no-store');
      const body = await response.json();
      assert.equal(body.status, 'available');
      assert.equal(body.range.semantics, '[fromRaw,toRaw)');
      assert.equal(body.range.timeZone, null);
      assert.deepEqual(body.point, {
        id: config.subway.identity?.pointId,
        locationName: '합성도시',
        lineName: '합성1호선',
        branchName: '합성역',
        operatorName: '합성기관',
      });
      assert.equal(body.unit, null);
      assert.equal(body.unitStatus, 'pending');
      assert.equal(body.semanticValidation, 'pending');
      assert.equal(body.exposureEligible, false);
      assert.equal(body.items.length, 1);
      assert.equal(body.items[0].numericValue, 0);
      assert.deepEqual(body.items[0].rawValue, { present: true, type: 'number', value: '0' });
      assert.deepEqual(body.items[0].rawStatus, { present: true, value: '정상\n원문' });
      assert.equal(body.items[0].observedAt, null);
      assert.equal(body.items[0].timeZone, null);
      assert.equal(body.items[0].intervalStart, null);
      assert.equal(JSON.stringify(body).includes('canary-subway'), false);

      const health = await fetch(`${baseUrl}/health`);
      assert.equal(health.status, 200);
      const healthBody = await health.json();
      assert.equal(healthBody.subway.database.status, 'available');
      assert.equal(healthBody.subway.data.status, 'semantic_validation_pending');

      const readiness = await fetch(`${baseUrl}/readiness`);
      assert.equal(readiness.status, 503);
      assert.equal((await readiness.json()).reason, 'semantic_validation_pending');
    }, config);
  } finally {
    store.close();
  }
});

test('subway query is strict, region-scoped, bounded, and returns explicit empty data', async () => {
  const config = configured();
  assert.ok(config.subway.identity);
  const store = new SubwayObservationStore(':memory:');
  store.pinConfiguration(config.subway.identity);
  try {
    await withServer(store, async (baseUrl) => {
      const empty = await fetch(
        `${baseUrl}/v1/subway-observations?regionId=synthetic-subway&fromRaw=2026091307&toRaw=2026091308`,
      );
      assert.equal(empty.status, 200);
      const emptyBody = await empty.json();
      assert.equal(emptyBody.status, 'empty');
      assert.deepEqual(emptyBody.items, []);
      assert.equal(emptyBody.collection.lastStatus, 'never');

      const invalidQueries = [
        'regionId=synthetic-subway&regionId=again&fromRaw=2026091307&toRaw=2026091308',
        'regionId=synthetic-subway&fromRaw=2026091307',
        'regionId=bad%20value&fromRaw=2026091307&toRaw=2026091308',
        'regionId=synthetic-subway&fromRaw=2026023000&toRaw=2026030100',
        'regionId=synthetic-subway&fromRaw=2026091307&toRaw=2026091307',
        'regionId=synthetic-subway&fromRaw=2026091307&toRaw=2026092008',
        'regionId=synthetic-subway&fromRaw=2026091307&toRaw=2026091308&gps=1',
      ];
      for (const query of invalidQueries) {
        const response = await fetch(`${baseUrl}/v1/subway-observations?${query}`);
        assert.equal(response.status, 400, query);
        assert.equal((await response.json()).error.code, 'invalid_query');
      }

      const other = await fetch(
        `${baseUrl}/v1/subway-observations?regionId=other&fromRaw=2026091307&toRaw=2026091308`,
      );
      assert.equal(other.status, 404);
      assert.equal((await other.json()).error.code, 'region_not_found');
    }, config);
  } finally {
    store.close();
  }
});

test('subway store errors remain request-local and do not stop health or the outdoor source', async () => {
  const failingReader: SubwayObservationReader = {
    identity() { throw new Error('private database detail'); },
    query() { throw new Error('private database detail'); },
  };
  await withServer(failingReader, async (baseUrl) => {
    const healthBefore = await fetch(`${baseUrl}/health`);
    assert.equal(healthBefore.status, 200);
    assert.equal((await healthBefore.json()).subway.database.status, 'unavailable');

    const query = await fetch(
      `${baseUrl}/v1/subway-observations?regionId=synthetic-subway&fromRaw=2026091307&toRaw=2026091308`,
    );
    assert.equal(query.status, 503);
    const queryBody = await query.json();
    assert.equal(queryBody.error.code, 'subway_database_unavailable');
    assert.equal(JSON.stringify(queryBody).includes('private'), false);

    const outdoor = await fetch(
      `${baseUrl}/v1/observations?regionId=x&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z`,
    );
    assert.equal(outdoor.status, 503);
    assert.equal((await outdoor.json()).error.code, 'collection_not_configured');

    const healthAfter = await fetch(`${baseUrl}/health`);
    assert.equal(healthAfter.status, 200);
    assert.equal((await healthAfter.json()).status, 'ok');
  });
});

test('subway unconfigured, unavailable, mismatched, and result-limit states return fixed errors', async () => {
  const unconfigured = createRuntimeConfig({
    AIR_DATA_DB_PATH: 'synthetic-outdoor.sqlite3',
    AIR_DATA_SUBWAY_DB_PATH: ':memory:',
  });
  await withServer(null, async (baseUrl) => {
    const response = await fetch(
      `${baseUrl}/v1/subway-observations?regionId=x&fromRaw=2026091307&toRaw=2026091308`,
    );
    assert.equal(response.status, 503);
    assert.equal((await response.json()).error.code, 'subway_collection_not_configured');
  }, unconfigured);

  await withServer(null, async (baseUrl) => {
    const response = await fetch(
      `${baseUrl}/v1/subway-observations?regionId=synthetic-subway&fromRaw=2026091307&toRaw=2026091308`,
    );
    assert.equal(response.status, 503);
    assert.equal((await response.json()).error.code, 'subway_database_unavailable');
  });

  const config = configured();
  assert.ok(config.subway.identity);
  let mismatchedQueried = false;
  const mismatched: SubwayObservationReader = {
    identity: () => ({ ...config.subway.identity!, branchName: '다른 원문', pointId: config.subway.identity!.pointId }),
    query() {
      mismatchedQueried = true;
      throw new Error('must not query a mismatched point');
    },
  };
  await withServer(mismatched, async (baseUrl) => {
    const health = await fetch(`${baseUrl}/health`);
    assert.equal((await health.json()).subway.database.status, 'configuration_mismatch');
    const response = await fetch(
      `${baseUrl}/v1/subway-observations?regionId=synthetic-subway&fromRaw=2026091307&toRaw=2026091308`,
    );
    assert.equal(response.status, 503);
    assert.equal((await response.json()).error.code, 'subway_configuration_mismatch');
    assert.equal(mismatchedQueried, false);
  }, config);

  const limited: SubwayObservationReader = {
    identity: () => config.subway.identity,
    query() { throw new AirDataError('result_limit_exceeded'); },
  };
  await withServer(limited, async (baseUrl) => {
    const response = await fetch(
      `${baseUrl}/v1/subway-observations?regionId=synthetic-subway&fromRaw=2026091307&toRaw=2026091308`,
    );
    assert.equal(response.status, 400);
    assert.equal((await response.json()).error.code, 'result_limit_exceeded');
  }, config);
});
