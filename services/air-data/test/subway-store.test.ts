import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { linkSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';

import { stationId } from '../src/airkorea-normalizer.ts';
import { AirDataError } from '../src/errors.ts';
import { ObservationStore } from '../src/observation-store.ts';
import { subwayPointId, type SubwayPointIdentity } from '../src/subway-domain.ts';
import { normalizeSubwayRows } from '../src/subway-normalizer.ts';
import { SubwayObservationStore } from '../src/subway-store.ts';

const identity: SubwayPointIdentity = {
  locationName: '합성도시',
  lineName: '합성1호선',
  branchName: '합성역',
  operatorName: '합성기관',
  pointId: subwayPointId('합성도시', '합성1호선', '합성역', '합성기관'),
  regionId: 'synthetic-subway',
};
const base = new Date('2026-09-14T00:00:00.000Z');

function temporaryDatabase(name = 'subway.sqlite3'): { path: string; directory: string; cleanup: () => void } {
  const directory = mkdtempSync(join(tmpdir(), 'deulsum-subway-store-'));
  return {
    path: join(directory, name),
    directory,
    cleanup: () => rmSync(directory, { recursive: true, force: true }),
  };
}

function observation(value: number | string | null, receivedAt: string, status: string | null = '정상') {
  return normalizeSubwayRows([{
    msrmtDt: '2026091307',
    slineNm: identity.lineName,
    pstnNm: identity.locationName,
    brnchNm: identity.branchName,
    operInstNm: identity.operatorName,
    artclNm: 'PM2.5',
    msrmtVlNumv: value,
    msinSttsIndctSeNm: status,
  }], identity, '2026091307', receivedAt).observations[0];
}

function fileDigest(path: string): string {
  return createHash('sha256').update(readFileSync(path)).digest('hex');
}

test('subway store deduplicates exact batch rows and preserves immutable A-B-A revisions across reopen', () => {
  const fixture = temporaryDatabase();
  try {
    let store = new SubwayObservationStore(fixture.path);
    const first = observation(0, '2026-09-14T00:00:01.000Z', '정상\n원문');
    store.reserveCollection(identity, '2026091307', base, 'first');
    assert.deepEqual(
      store.commitCollection('first', new Date(base.getTime() + 2_000), 2, 2, [first, first]),
      { insertedRevisions: 1, exactDuplicates: 0, batchDuplicates: 1 },
    );
    store.close();

    store = new SubwayObservationStore(fixture.path);
    store.reserveCollection(identity, '2026091307', new Date(base.getTime() + 15 * 60_000), 'repeat');
    assert.deepEqual(
      store.commitCollection(
        'repeat',
        new Date(base.getTime() + 15 * 60_000 + 2_000),
        1,
        1,
        [observation(0, '2026-09-14T00:15:01.000Z', '정상\n원문')],
      ),
      { insertedRevisions: 0, exactDuplicates: 1, batchDuplicates: 0 },
    );
    store.reserveCollection(identity, '2026091307', new Date(base.getTime() + 30 * 60_000), 'changed');
    store.commitCollection(
      'changed',
      new Date(base.getTime() + 30 * 60_000 + 2_000),
      1,
      1,
      [observation(4.5, '2026-09-14T00:30:01.000Z')],
    );
    store.reserveCollection(identity, '2026091307', new Date(base.getTime() + 45 * 60_000), 'changed-back');
    store.commitCollection(
      'changed-back',
      new Date(base.getTime() + 45 * 60_000 + 2_000),
      1,
      1,
      [observation(0, '2026-09-14T00:45:01.000Z', '정상\n원문')],
    );

    const result = store.query(identity.regionId, '2026091307', '2026091308', 1_000);
    assert.equal(result.items.length, 1);
    assert.equal(result.items[0].revision, 3);
    assert.equal(result.items[0].numericValue, 0);
    assert.equal(result.items[0].rawStatus, '정상\n원문');
    assert.equal(result.items[0].receivedAt, '2026-09-14T00:45:01.000Z');
    assert.equal(result.items[0].lastReceivedAt, '2026-09-14T00:45:01.000Z');
    assert.equal(result.items[0].seenCount, 4);
    assert.equal(store.storageCounts().observation_revisions, 3);
    store.close();
  } finally {
    fixture.cleanup();
  }
});

test('subway store rolls back conflicting batches and fences a stale collector', () => {
  const fixture = temporaryDatabase();
  try {
    const store = new SubwayObservationStore(fixture.path);
    store.reserveCollection(identity, '2026091307', base, 'older');
    store.reserveCollection(identity, '2026091307', new Date(base.getTime() + 16 * 60_000), 'newer');
    store.commitCollection(
      'newer',
      new Date(base.getTime() + 16 * 60_000 + 1_000),
      1,
      1,
      [observation(20, '2026-09-14T00:16:01.000Z')],
    );
    assert.throws(
      () => store.commitCollection(
        'older',
        new Date(base.getTime() + 16 * 60_000 + 2_000),
        1,
        1,
        [observation(10, '2026-09-14T00:16:02.000Z')],
      ),
      (error) => error instanceof AirDataError && error.code === 'subway_stale_collection_attempt',
    );
    assert.equal(store.query(identity.regionId, '2026091307', '2026091308', 1_000).items[0].numericValue, 20);

    store.reserveCollection(identity, '2026091307', new Date(base.getTime() + 32 * 60_000), 'conflict');
    assert.throws(
      () => store.commitCollection(
        'conflict',
        new Date(base.getTime() + 32 * 60_000 + 1_000),
        2,
        2,
        [
          observation(30, '2026-09-14T00:32:01.000Z'),
          observation(31, '2026-09-14T00:32:01.000Z'),
        ],
      ),
      (error) => error instanceof AirDataError && error.code === 'batch_conflict',
    );
    assert.equal(store.query(identity.regionId, '2026091307', '2026091308', 1_000).items[0].numericValue, 20);
    assert.equal(store.storageCounts().observation_revisions, 1);
    store.close();
  } finally {
    fixture.cleanup();
  }
});

test('empty collection preserves cached data and the previous data success time', () => {
  const store = new SubwayObservationStore(':memory:');
  try {
    store.reserveCollection(identity, '2026091307', base, 'success');
    store.commitCollection(
      'success',
      new Date(base.getTime() + 1_000),
      1,
      1,
      [observation(8, '2026-09-14T00:00:00.500Z')],
    );
    store.reserveCollection(identity, '2020010100', new Date(base.getTime() + 15 * 60_000), 'empty');
    store.completeEmpty('empty', new Date(base.getTime() + 15 * 60_000 + 1_000));

    const result = store.query(identity.regionId, '2026091307', '2026091308', 1_000);
    assert.equal(result.items.length, 1);
    assert.equal(result.collection.lastStatus, 'empty');
    assert.equal(result.collection.rawHour, '2020010100');
    assert.equal(result.collection.lastCompletedAt, '2026-09-14T00:15:01.000Z');
    assert.equal(result.collection.lastSuccessAt, '2026-09-14T00:00:01.000Z');
    assert.equal(result.items[0].lastReceivedAt, '2026-09-14T00:00:00.500Z');
  } finally {
    store.close();
  }
});

test('subway cooldown, token ledger, pinned point, and stored adapter version survive reopen', () => {
  const fixture = temporaryDatabase();
  try {
    let store = new SubwayObservationStore(fixture.path);
    store.reserveCollection(identity, '2026091307', base, 'reservation');
    assert.throws(
      () => store.reserveCollection(identity, '2026091307', new Date(base.getTime() + 14 * 60_000), 'early'),
      (error) => error instanceof AirDataError && error.code === 'subway_collection_cooldown',
    );
    store.failCollection('reservation', new Date(base.getTime() + 1_000), 'upstream_timeout');
    store.close();

    const raw = new DatabaseSync(fixture.path);
    raw.prepare('UPDATE request_budget SET reserved_tokens = 384 WHERE utc_day = ?').run('2026-09-14');
    raw.close();
    store = new SubwayObservationStore(fixture.path);
    assert.throws(
      () => store.reserveCollection(identity, '2026091307', new Date(base.getTime() + 16 * 60_000), 'exhausted'),
      (error) => error instanceof AirDataError && error.code === 'subway_daily_request_budget_exhausted',
    );
    assert.throws(
      () => store.pinConfiguration({ ...identity, branchName: '다른역' }),
      (error) => error instanceof AirDataError && error.code === 'subway_configuration_mismatch',
    );
    store.close();

    const versions = new DatabaseSync(fixture.path);
    versions.exec("UPDATE request_budget SET reserved_tokens = 0; DELETE FROM collection_attempts;");
    versions.close();
    store = new SubwayObservationStore(fixture.path);
    store.reserveCollection(identity, '2026091307', new Date('2026-09-15T00:00:00Z'), 'version');
    store.commitCollection(
      'version', new Date('2026-09-15T00:00:01Z'), 1, 1,
      [observation(2, '2026-09-15T00:00:00.500Z')],
    );
    store.close();
    const mutateVersion = new DatabaseSync(fixture.path);
    mutateVersion.prepare("UPDATE observation_revisions SET adapter_version = 'synthetic-legacy-v0'").run();
    mutateVersion.close();
    store = new SubwayObservationStore(fixture.path);
    assert.equal(
      store.query(identity.regionId, '2026091307', '2026091308', 1_000).items[0].adapterVersion,
      'synthetic-legacy-v0',
    );
    store.close();
  } finally {
    fixture.cleanup();
  }
});

test('subway store rejects an outdoor alias and unrelated version-zero database without changing either file', () => {
  const fixture = temporaryDatabase('outdoor.sqlite3');
  try {
    const outdoor = new ObservationStore(fixture.path);
    outdoor.pinConfiguration({
      stationName: '합성측정소',
      stationId: stationId('합성측정소'),
      regionId: 'synthetic-outdoor',
    });
    outdoor.close();
    const alias = join(fixture.directory, 'subway-alias.sqlite3');
    linkSync(fixture.path, alias);
    const beforeOutdoor = fileDigest(fixture.path);
    assert.throws(
      () => new SubwayObservationStore(alias),
      (error) => error instanceof AirDataError && error.code === 'unknown_subway_database_schema',
    );
    assert.equal(fileDigest(fixture.path), beforeOutdoor);
    const outdoorCheck = new ObservationStore(fixture.path);
    assert.equal(outdoorCheck.identity()?.regionId, 'synthetic-outdoor');
    outdoorCheck.close();

    const unknownPath = join(fixture.directory, 'unknown.sqlite3');
    const raw = new DatabaseSync(unknownPath);
    raw.exec("CREATE TABLE sentinel(value TEXT); INSERT INTO sentinel VALUES ('preserve');");
    raw.close();
    const beforeUnknown = fileDigest(unknownPath);
    assert.throws(
      () => new SubwayObservationStore(unknownPath),
      (error) => error instanceof AirDataError && error.code === 'unknown_subway_database_schema',
    );
    assert.equal(fileDigest(unknownPath), beforeUnknown);
    const check = new DatabaseSync(unknownPath, { readOnly: true });
    assert.equal((check.prepare('SELECT value FROM sentinel').get() as { value: string }).value, 'preserve');
    check.close();
  } finally {
    fixture.cleanup();
  }
});
