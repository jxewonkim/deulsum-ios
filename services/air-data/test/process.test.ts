import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import test from 'node:test';

import { stationId } from '../src/airkorea-normalizer.ts';
import { ObservationStore } from '../src/observation-store.ts';

test('server and collector startup failures emit fixed codes without keys or stacks', () => {
  const secret = 'never-print-this-key';
  const invalidServer = spawnSync(process.execPath, ['src/index.ts'], {
    cwd: new URL('..', import.meta.url),
    encoding: 'utf8',
    env: {
      ...process.env,
      AIR_DATA_PORT: 'invalid',
      AIR_DATA_PUBLIC_API_KEY: secret,
    },
  });
  assert.equal(invalidServer.status, 1);
  assert.match(invalidServer.stderr, /"code":"invalid_configuration"/);
  assert.equal(invalidServer.stderr.includes(secret), false);
  assert.equal(invalidServer.stderr.includes('    at '), false);

  const directory = mkdtempSync(join(tmpdir(), 'deulsum-air-process-'));
  try {
    const path = join(directory, 'missing-key.sqlite3');
    const missingKey = spawnSync(process.execPath, ['src/collect.ts'], {
      cwd: new URL('..', import.meta.url),
      encoding: 'utf8',
      env: {
        ...process.env,
        AIR_DATA_DB_PATH: path,
        AIR_DATA_STATION_NAME: '종로구',
        AIR_DATA_REGION_ID: 'seoul-jongno',
        AIR_DATA_PUBLIC_API_KEY: '',
      },
    });
    assert.equal(missingKey.status, 1);
    assert.match(missingKey.stderr, /"code":"collection_not_configured"/);
    assert.equal(missingKey.stderr.includes('    at '), false);
    const store = new ObservationStore(path);
    assert.equal(store.storageCounts().collection_attempts, 0);
    store.close();
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
});

test('collector rejects a database pinned to another station before any upstream request', () => {
  const directory = mkdtempSync(join(tmpdir(), 'deulsum-air-mismatch-'));
  try {
    const path = join(directory, 'mismatch.sqlite3');
    const store = new ObservationStore(path);
    store.pinConfiguration({
      stationName: '종로구',
      stationId: stationId('종로구'),
      regionId: 'seoul-jongno',
    });
    store.close();

    const processResult = spawnSync(process.execPath, ['src/collect.ts'], {
      cwd: new URL('..', import.meta.url),
      encoding: 'utf8',
      env: {
        ...process.env,
        AIR_DATA_DB_PATH: path,
        AIR_DATA_STATION_NAME: '강남구',
        AIR_DATA_REGION_ID: 'seoul-gangnam',
        AIR_DATA_PUBLIC_API_KEY: 'synthetic-key',
      },
    });
    assert.equal(processResult.status, 1);
    assert.match(processResult.stderr, /"code":"configuration_mismatch"/);
    assert.equal(processResult.stderr.includes('    at '), false);
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
});
