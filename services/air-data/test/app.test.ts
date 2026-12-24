import assert from 'node:assert/strict';
import { request } from 'node:http';
import test from 'node:test';

import { createAirDataServer } from '../src/app.ts';
import { createRuntimeConfig } from '../src/config.ts';
import { normalizeAirKoreaRows } from '../src/airkorea-normalizer.ts';
import { AirDataError } from '../src/errors.ts';
import { ObservationStore, type ObservationReader } from '../src/observation-store.ts';

async function withServer(
  config: ReturnType<typeof createRuntimeConfig>,
  run: (baseUrl: string) => Promise<void>,
  reader: ObservationReader | null = null,
): Promise<void> {
  const server = createAirDataServer(config, reader);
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

async function rawGet(
  baseUrl: string,
  path: string,
): Promise<{
  statusCode: number | undefined;
  cacheControl: string | string[] | undefined;
  body: string;
}> {
  return new Promise((resolve, reject) => {
    const outgoingRequest = request(baseUrl, { method: 'GET', path }, (response) => {
      let body = '';
      response.setEncoding('utf8');
      response.on('data', (chunk) => {
        body += chunk;
      });
      response.on('end', () => {
        resolve({
          statusCode: response.statusCode,
          cacheControl: response.headers['cache-control'],
          body,
        });
      });
    });
    outgoingRequest.once('error', reject);
    outgoingRequest.end();
  });
}

test('health is live while clearly reporting that no data is available', async () => {
  await withServer(createRuntimeConfig({}), async (baseUrl) => {
    const response = await fetch(`${baseUrl}/health`);
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    assert.deepEqual(await response.json(), {
      service: 'air-data',
      status: 'ok',
      publicApi: {
        status: 'not_configured',
        message: 'AIR_DATA_PUBLIC_API_KEY is not configured; no public data collection is active.',
      },
      database: { status: 'unavailable' },
      data: {
        status: 'semantic_validation_pending',
        message: 'Stored observations are not yet eligible for exposure calculation.',
      },
      subway: {
        publicApi: {
          status: 'not_configured',
          message: 'AIR_DATA_PUBLIC_SUBWAY_API_KEY is not configured; no subway collection is active.',
        },
        database: { status: 'unavailable' },
        data: {
          status: 'semantic_validation_pending',
          message: 'Subway observations have unverified time, unit, and status meanings.',
        },
      },
    });
  });
});

test('readiness remains unavailable when a key exists because semantic validation is pending', async () => {
  await withServer(createRuntimeConfig({ AIR_DATA_PUBLIC_API_KEY: 'test-key' }), async (baseUrl) => {
    const response = await fetch(`${baseUrl}/readiness`);
    assert.equal(response.status, 503);
    const body = await response.json();
    assert.equal(body.status, 'not_ready');
    assert.equal(body.reason, 'semantic_validation_pending');
    assert.equal(body.checks.publicApi.status, 'configured');
    assert.equal(body.checks.semanticValidation.status, 'pending');
    assert.equal(JSON.stringify(body).includes('test-key'), false);
  });
});

test('the HTTP contract returns explicit errors for unsupported requests', async () => {
  await withServer(createRuntimeConfig({}), async (baseUrl) => {
    const missingRoute = await fetch(`${baseUrl}/observations`);
    assert.equal(missingRoute.status, 404);
    assert.deepEqual(await missingRoute.json(), {
      error: {
        code: 'route_not_found',
        message: 'Use GET /health, GET /readiness, GET /v1/observations, or GET /v1/subway-observations.',
      },
    });

    const wrongMethod = await fetch(`${baseUrl}/health`, { method: 'POST' });
    assert.equal(wrongMethod.status, 405);
    assert.equal(wrongMethod.headers.get('allow'), 'GET');
    assert.deepEqual(await wrongMethod.json(), {
      error: { code: 'method_not_allowed', message: 'Only GET is supported.' },
    });
  });
});

test('a malformed request target returns JSON 400 and leaves the server healthy', async () => {
  await withServer(createRuntimeConfig({}), async (baseUrl) => {
    const malformed = await rawGet(baseUrl, '//[/');
    assert.equal(malformed.statusCode, 400);
    assert.equal(malformed.cacheControl, 'no-store');
    assert.deepEqual(JSON.parse(malformed.body), {
      error: {
        code: 'invalid_request_target',
        message: 'Request target must be a valid URL path.',
      },
    });

    const health = await fetch(`${baseUrl}/health`);
    assert.equal(health.status, 200);
    assert.equal((await health.json()).status, 'ok');
  });
});

test('runtime configuration uses loopback and rejects invalid ports', () => {
  const unconfigured = createRuntimeConfig({ AIR_DATA_PORT: '4111', AIR_DATA_DB_PATH: ':memory:' });
  assert.equal(unconfigured.host, '127.0.0.1');
  assert.equal(unconfigured.port, 4111);
  assert.equal(unconfigured.databasePath, ':memory:');
  assert.equal(unconfigured.identity, null);
  assert.equal(unconfigured.publicApiKey, null);
  assert.equal(unconfigured.publicApiKeyState, 'not_configured');
  assert.equal(createRuntimeConfig({ AIR_DATA_DB_PATH: '' }).databasePath.endsWith('/.data/air-data.sqlite3'), true);

  const configured = createRuntimeConfig({
    AIR_DATA_DB_PATH: ':memory:',
    AIR_DATA_STATION_NAME: '종로구',
    AIR_DATA_REGION_ID: 'seoul-jongno',
    AIR_DATA_PUBLIC_API_KEY: 'decoded+/key=',
  });
  assert.equal(configured.identity?.stationName, '종로구');
  assert.equal(configured.identity?.regionId, 'seoul-jongno');
  assert.equal(configured.publicApiKey, 'decoded+/key=');
  assert.throws(
    () => createRuntimeConfig({ AIR_DATA_STATION_NAME: '종로구' }),
    (error) => error instanceof AirDataError && error.code === 'invalid_configuration',
  );
  assert.throws(
    () => createRuntimeConfig({ AIR_DATA_PORT: '0' }),
    (error) => error instanceof AirDataError && error.code === 'invalid_configuration',
  );
  assert.throws(
    () => createRuntimeConfig({ AIR_DATA_PUBLIC_API_KEY: ' key' }),
    (error) => error instanceof AirDataError && error.code === 'invalid_configuration',
  );
});

test('observation query is read-only, strict, region-scoped, and keeps pending semantics explicit', async () => {
  const config = createRuntimeConfig({
    AIR_DATA_DB_PATH: ':memory:',
    AIR_DATA_STATION_NAME: '종로구',
    AIR_DATA_REGION_ID: 'seoul-jongno',
    AIR_DATA_PUBLIC_API_KEY: 'canary-outdoor',
  });
  const store = new ObservationStore(':memory:');
  assert.ok(config.identity);
  store.reserveCollection(config.identity, new Date('2026-09-14T00:00:00Z'), 'http-fixture');
  const rows = normalizeAirKoreaRows([
    { dataTime: '2026-09-14 09:00', pm25Value: '0', pm10Value: null },
  ], config.identity, '2026-09-14T00:01:00.000Z');
  store.commitCollection('http-fixture', new Date('2026-09-14T00:02:00Z'), 1, rows);

  try {
    await withServer(config, async (baseUrl) => {
      const parameters = new URLSearchParams({
        regionId: 'seoul-jongno',
        from: '2026-09-14T00:00:00Z',
        to: '2026-09-14T01:00:00Z',
      });
      const response = await fetch(`${baseUrl}/v1/observations?${parameters}`);
      assert.equal(response.status, 200);
      assert.equal(response.headers.get('cache-control'), 'no-store');
      const body = await response.json();
      assert.equal(body.status, 'available');
      assert.equal(body.range.semantics, '[from,to)');
      assert.equal(body.semanticValidation, 'pending');
      assert.equal(body.exposureEligible, false);
      assert.equal(body.intervalStart, null);
      assert.equal(body.items.length, 2);
      assert.equal(body.items.find((item: { pollutant: string }) => item.pollutant === 'pm25').value, 0);
      assert.equal(body.items.every((item: { intervalStart: null }) => item.intervalStart === null), true);
      assert.equal(JSON.stringify(body).includes('canary-outdoor'), false);

      const emptyParameters = new URLSearchParams({
        regionId: 'seoul-jongno',
        from: '2026-09-15T00:00:00Z',
        to: '2026-09-15T01:00:00Z',
      });
      const empty = await fetch(`${baseUrl}/v1/observations?${emptyParameters}`);
      assert.equal(empty.status, 200);
      assert.equal((await empty.json()).status, 'empty');

      for (const query of [
        'regionId=seoul-jongno&regionId=again&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z',
        'regionId=&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z',
        'regionId=bad%20value&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z',
        `regionId=${'a'.repeat(65)}&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z`,
        'regionId=seoul-jongno&from=2026-09-14T00:00:00%2B09:00&to=2026-09-14T01:00:00Z',
        'regionId=seoul-jongno&from=2026-09-14T00:00:00Z&to=2026-09-22T00:00:00Z',
        'regionId=seoul-jongno&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z&gps=1',
      ]) {
        const invalid = await fetch(`${baseUrl}/v1/observations?${query}`);
        assert.equal(invalid.status, 400);
        assert.equal((await invalid.json()).error.code, 'invalid_query');
      }
      const other = await fetch(
        `${baseUrl}/v1/observations?regionId=other&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z`,
      );
      assert.equal(other.status, 404);
    }, store);
  } finally {
    store.close();
  }
});

test('unconfigured and unavailable observation stores return fixed safe 503 errors', async () => {
  const unconfigured = createRuntimeConfig({ AIR_DATA_DB_PATH: ':memory:' });
  await withServer(unconfigured, async (baseUrl) => {
    const response = await fetch(
      `${baseUrl}/v1/observations?regionId=x&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z`,
    );
    assert.equal(response.status, 503);
    assert.equal((await response.json()).error.code, 'collection_not_configured');
  });

  const configured = createRuntimeConfig({
    AIR_DATA_DB_PATH: ':memory:',
    AIR_DATA_STATION_NAME: '종로구',
    AIR_DATA_REGION_ID: 'seoul-jongno',
  });
  await withServer(configured, async (baseUrl) => {
    const response = await fetch(
      `${baseUrl}/v1/observations?regionId=seoul-jongno&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z`,
    );
    assert.equal(response.status, 503);
    assert.equal((await response.json()).error.code, 'database_unavailable');
  });
});

test('a configured empty database returns explicit empty observations without collecting', async () => {
  const config = createRuntimeConfig({
    AIR_DATA_DB_PATH: ':memory:',
    AIR_DATA_STATION_NAME: '종로구',
    AIR_DATA_REGION_ID: 'seoul-jongno',
  });
  const store = new ObservationStore(':memory:');
  assert.ok(config.identity);
  store.pinConfiguration(config.identity);
  try {
    await withServer(config, async (baseUrl) => {
      const response = await fetch(
        `${baseUrl}/v1/observations?regionId=seoul-jongno&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z`,
      );
      assert.equal(response.status, 200);
      const body = await response.json();
      assert.equal(body.status, 'empty');
      assert.deepEqual(body.items, []);
      assert.equal(body.collection.lastStatus, 'never');
    }, store);
  } finally {
    store.close();
  }
});

test('database accessor failures stay request-local and health remains alive afterward', async () => {
  const config = createRuntimeConfig({
    AIR_DATA_DB_PATH: ':memory:',
    AIR_DATA_STATION_NAME: '종로구',
    AIR_DATA_REGION_ID: 'seoul-jongno',
  });
  const failingReader: ObservationReader = {
    identity() { throw new Error('sensitive synthetic database detail'); },
    query() { throw new Error('sensitive synthetic database detail'); },
  };
  await withServer(config, async (baseUrl) => {
    const healthBefore = await fetch(`${baseUrl}/health`);
    assert.equal(healthBefore.status, 200);
    assert.equal((await healthBefore.json()).database.status, 'unavailable');

    const query = await fetch(
      `${baseUrl}/v1/observations?regionId=seoul-jongno&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z`,
    );
    assert.equal(query.status, 503);
    const queryBody = await query.json();
    assert.equal(queryBody.error.code, 'database_unavailable');
    assert.equal(JSON.stringify(queryBody).includes('sensitive'), false);

    const healthAfter = await fetch(`${baseUrl}/health`);
    assert.equal(healthAfter.status, 200);
    assert.equal((await healthAfter.json()).status, 'ok');
  }, failingReader);
});

test('result limit errors are explicit and never return a truncated success', async () => {
  const config = createRuntimeConfig({
    AIR_DATA_DB_PATH: ':memory:',
    AIR_DATA_STATION_NAME: '종로구',
    AIR_DATA_REGION_ID: 'seoul-jongno',
  });
  assert.ok(config.identity);
  const limitedReader: ObservationReader = {
    identity: () => config.identity,
    query() { throw new AirDataError('result_limit_exceeded'); },
  };
  await withServer(config, async (baseUrl) => {
    const response = await fetch(
      `${baseUrl}/v1/observations?regionId=seoul-jongno&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z`,
    );
    assert.equal(response.status, 400);
    assert.deepEqual(await response.json(), {
      error: { code: 'result_limit_exceeded', message: 'Reduce the requested time range.' },
    });
  }, limitedReader);
});

test('outdoor identity guard compares the stored station name as well as stable IDs', async () => {
  const config = createRuntimeConfig({
    AIR_DATA_DB_PATH: ':memory:',
    AIR_DATA_STATION_NAME: '종로구',
    AIR_DATA_REGION_ID: 'seoul-jongno',
  });
  assert.ok(config.identity);
  let queried = false;
  const mismatchedReader: ObservationReader = {
    identity: () => ({ ...config.identity!, stationName: '다른 원문' }),
    query() {
      queried = true;
      throw new Error('must not query mismatched identity');
    },
  };
  await withServer(config, async (baseUrl) => {
    const health = await fetch(`${baseUrl}/health`);
    assert.equal((await health.json()).database.status, 'configuration_mismatch');
    const response = await fetch(
      `${baseUrl}/v1/observations?regionId=seoul-jongno&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z`,
    );
    assert.equal(response.status, 503);
    assert.equal((await response.json()).error.code, 'configuration_mismatch');
    assert.equal(queried, false);
  }, mismatchedReader);
});
