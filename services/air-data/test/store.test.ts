import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';

import { normalizeAirKoreaRows, stationId } from '../src/airkorea-normalizer.ts';
import { AirDataError } from '../src/errors.ts';
import { ObservationStore } from '../src/observation-store.ts';

const identity = {
  stationName: '종로구',
  stationId: stationId('종로구'),
  regionId: 'seoul-jongno',
};
const base = new Date('2026-09-14T00:00:00.000Z');

function temporaryDatabase(): { path: string; cleanup: () => void } {
  const directory = mkdtempSync(join(tmpdir(), 'deulsum-air-store-'));
  return {
    path: join(directory, 'observations.sqlite3'),
    cleanup: () => rmSync(directory, { recursive: true, force: true }),
  };
}

function observations(value: string, receivedAt: string) {
  return normalizeAirKoreaRows([
    { dataTime: '2026-09-14 09:00', pm10Value: value, pm25Value: null },
  ], identity, receivedAt);
}

test('SQLite reopen keeps exact receipts out of revisions and records A-B-A history', () => {
  const fixture = temporaryDatabase();
  try {
    let store = new ObservationStore(fixture.path);
    const first = store.reserveCollection(identity, base, 'first');
    assert.deepEqual(first, {
      attemptId: 'first',
      startedAt: base.toISOString(),
      reservedRequestTokens: 4,
    });
    assert.deepEqual(
      store.commitCollection('first', new Date(base.getTime() + 1_000), 1, observations('10', '2026-09-14T00:00:01.000Z')),
      { insertedRevisions: 2, exactDuplicates: 0 },
    );
    store.close();

    store = new ObservationStore(fixture.path);
    store.reserveCollection(identity, new Date(base.getTime() + 15 * 60_000), 'repeat');
    assert.deepEqual(
      store.commitCollection('repeat', new Date(base.getTime() + 15 * 60_000 + 1_000), 1, observations('10', '2026-09-14T00:15:01.000Z')),
      { insertedRevisions: 0, exactDuplicates: 2 },
    );
    store.reserveCollection(identity, new Date(base.getTime() + 30 * 60_000), 'changed');
    store.commitCollection('changed', new Date(base.getTime() + 30 * 60_000 + 1_000), 1, observations('11', '2026-09-14T00:30:01.000Z'));
    store.reserveCollection(identity, new Date(base.getTime() + 45 * 60_000), 'changed-back');
    store.commitCollection('changed-back', new Date(base.getTime() + 45 * 60_000 + 1_000), 1, observations('10', '2026-09-14T00:45:01.000Z'));

    const result = store.query(
      identity.regionId,
      '2026-09-14T00:00:00.000Z',
      '2026-09-15T00:00:00.000Z',
      1_000,
    );
    const pm10 = result.items.find((item) => item.pollutant === 'pm10');
    assert.equal(pm10?.revision, 3);
    assert.equal(pm10?.value, 10);
    assert.equal(pm10?.receivedAt, '2026-09-14T00:45:01.000Z');
    assert.equal(pm10?.lastReceivedAt, '2026-09-14T00:45:01.000Z');
    assert.equal(pm10?.seenCount, 4);
    assert.equal(store.storageCounts().observation_revisions, 4);
    store.close();
  } finally {
    fixture.cleanup();
  }
});

test('conflicting batch rolls back and a stale collector cannot overwrite a newer run', () => {
  const fixture = temporaryDatabase();
  try {
    const store = new ObservationStore(fixture.path);
    store.reserveCollection(identity, base, 'older');
    store.reserveCollection(identity, new Date(base.getTime() + 16 * 60_000), 'newer');
    store.commitCollection(
      'newer',
      new Date(base.getTime() + 16 * 60_000 + 1_000),
      1,
      observations('20', '2026-09-14T00:16:01.000Z'),
    );
    assert.throws(
      () => store.commitCollection(
        'older',
        new Date(base.getTime() + 16 * 60_000 + 2_000),
        1,
        observations('10', '2026-09-14T00:16:02.000Z'),
      ),
      (error) => error instanceof AirDataError,
    );
    let pm10 = store.query(
      identity.regionId,
      '2026-09-14T00:00:00.000Z',
      '2026-09-15T00:00:00.000Z',
      1_000,
    ).items.find((item) => item.pollutant === 'pm10');
    assert.equal(pm10?.value, 20);

    store.reserveCollection(identity, new Date(base.getTime() + 32 * 60_000), 'conflict');
    const left = observations('30', '2026-09-14T00:32:01.000Z').find((item) => item.pollutant === 'pm10');
    const right = observations('31', '2026-09-14T00:32:01.000Z').find((item) => item.pollutant === 'pm10');
    assert.ok(left && right);
    assert.throws(
      () => store.commitCollection('conflict', new Date(base.getTime() + 32 * 60_000 + 1_000), 2, [left, right]),
      (error) => error instanceof AirDataError && error.code === 'batch_conflict',
    );
    pm10 = store.query(
      identity.regionId,
      '2026-09-14T00:00:00.000Z',
      '2026-09-15T00:00:00.000Z',
      1_000,
    ).items.find((item) => item.pollutant === 'pm10');
    assert.equal(pm10?.value, 20);
    store.close();
  } finally {
    fixture.cleanup();
  }
});

test('reservation cooldown, UTC request-token ledger, and pinned configuration survive reopen', () => {
  const fixture = temporaryDatabase();
  try {
    let store = new ObservationStore(fixture.path);
    store.reserveCollection(identity, base, 'reservation');
    assert.throws(
      () => store.reserveCollection(identity, new Date(base.getTime() + 14 * 60_000), 'too-soon'),
      (error) => error instanceof AirDataError && error.code === 'collection_cooldown',
    );
    store.close();

    const raw = new DatabaseSync(fixture.path);
    const ledger = raw.prepare('SELECT utc_day, reserved_tokens FROM request_budget').get();
    assert.deepEqual({ ...ledger }, { utc_day: '2026-09-14', reserved_tokens: 4 });
    raw.prepare('UPDATE request_budget SET reserved_tokens = 384 WHERE utc_day = ?').run('2026-09-14');
    raw.close();

    store = new ObservationStore(fixture.path);
    assert.throws(
      () => store.reserveCollection(identity, new Date(base.getTime() + 16 * 60_000), 'over-daily-budget'),
      (error) => error instanceof AirDataError && error.code === 'daily_request_budget_exhausted',
    );
    assert.throws(
      () => store.reserveCollection(
        { ...identity, stationName: '다른 측정소', stationId: stationId('다른 측정소') },
        new Date(base.getTime() + 16 * 60_000),
      ),
      (error) => error instanceof AirDataError && error.code === 'configuration_mismatch',
    );
    store.close();
  } finally {
    fixture.cleanup();
  }
});

test('unknown schema fails closed without replacing the database', () => {
  const fixture = temporaryDatabase();
  try {
    const raw = new DatabaseSync(fixture.path);
    raw.exec('CREATE TABLE sentinel(value TEXT); INSERT INTO sentinel VALUES (\'keep\'); PRAGMA user_version = 99;');
    raw.close();
    assert.throws(
      () => new ObservationStore(fixture.path),
      (error) => error instanceof AirDataError && error.code === 'unknown_database_schema',
    );
    const check = new DatabaseSync(fixture.path);
    assert.equal((check.prepare('SELECT value FROM sentinel').get() as { value: string }).value, 'keep');
    check.close();
  } finally {
    fixture.cleanup();
  }
});

test('user_version zero with unrelated objects is not mistaken for a new empty database', () => {
  const fixture = temporaryDatabase();
  try {
    const raw = new DatabaseSync(fixture.path);
    raw.exec('CREATE TABLE unrelated(value TEXT); INSERT INTO unrelated VALUES (\'preserve\');');
    raw.close();
    assert.throws(
      () => new ObservationStore(fixture.path),
      (error) => error instanceof AirDataError && error.code === 'unknown_database_schema',
    );
    const check = new DatabaseSync(fixture.path);
    assert.equal((check.prepare('SELECT value FROM unrelated').get() as { value: string }).value, 'preserve');
    check.close();
  } finally {
    fixture.cleanup();
  }
});
