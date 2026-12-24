import assert from 'node:assert/strict';
import test from 'node:test';

import {
  normalizeAirKoreaRows,
  parseAirKoreaPage,
  stationId,
} from '../src/airkorea-normalizer.ts';
import { AirDataError } from '../src/errors.ts';

const identity = {
  stationName: '종로구',
  stationId: stationId('종로구'),
  regionId: 'seoul-jongno',
};
const receivedAt = '2026-09-14T00:15:00.000Z';

test('normalization separates pollutants, preserves zero/null/presence, and never infers an interval', () => {
  const items = normalizeAirKoreaRows([
    {
      stationName: '종로구',
      dataTime: '2026-09-14 09:00',
      pm25Value: '0',
      pm10Value: '-',
      pm25Flag: null,
      pm10Flag: '장비점검',
      pm25Value24: '999',
    },
  ], identity, receivedAt);

  const pm25 = items.find((item) => item.pollutant === 'pm25');
  const pm10 = items.find((item) => item.pollutant === 'pm10');
  assert.equal(pm25?.value, 0);
  assert.equal(pm25?.quality, 'value_unverified');
  assert.equal(pm25?.rawValue, '0');
  assert.equal(pm25?.rawFlagPresent, true);
  assert.equal(pm10?.value, null);
  assert.equal(pm10?.quality, 'flagged');
  assert.equal(pm10?.rawValue, '-');
  assert.equal(items.some((item) => item.rawValue === '999'), false);
  assert.equal(pm25?.observedAt, '2026-09-14T00:00:00.000Z');
});

test('missing PM fields remain pollutant-local while non-decimal and whitespace flags are held out', () => {
  const normalized = normalizeAirKoreaRows([
    {
      dataTime: '2026-09-14 24:00',
      pm10Value: '0x10',
      pm10Flag: '   ',
    },
  ], identity, receivedAt);
  const pm10 = normalized.find((item) => item.pollutant === 'pm10');
  const pm25 = normalized.find((item) => item.pollutant === 'pm25');

  assert.equal(pm10?.value, null);
  assert.equal(pm10?.quality, 'flagged');
  assert.equal(pm10?.rawFlag, '   ');
  assert.equal(pm25?.rawValuePresent, false);
  assert.equal(pm25?.quality, 'missing');
  assert.equal(pm25?.qualityReason, 'value_field_missing');
  assert.equal(pm25?.observedAt, '2026-09-14T15:00:00.000Z');
});

test('content digest distinguishes missing, null, and changed raw content but excludes received time', () => {
  const missing = normalizeAirKoreaRows([
    { dataTime: '2026-09-14 10:00', pm10Value: '10' },
  ], identity, receivedAt).find((item) => item.pollutant === 'pm25');
  const explicitNull = normalizeAirKoreaRows([
    { dataTime: '2026-09-14 10:00', pm10Value: '10', pm25Value: null },
  ], identity, '2026-09-14T00:20:00.000Z').find((item) => item.pollutant === 'pm25');
  const repeated = normalizeAirKoreaRows([
    { dataTime: '2026-09-14 10:00', pm10Value: '10' },
  ], identity, '2026-09-14T00:25:00.000Z').find((item) => item.pollutant === 'pm25');

  assert.notEqual(missing?.contentDigest, explicitNull?.contentDigest);
  assert.equal(missing?.contentDigest, repeated?.contentDigest);
  assert.notEqual(missing?.receivedAt, repeated?.receivedAt);
});

test('identity/time structure errors abort while invalid scalar values stay explicit nulls', () => {
  assert.throws(
    () => normalizeAirKoreaRows([
      { dataTime: '2026-02-30 10:00', pm10Value: '1', pm25Value: '2' },
    ], identity, receivedAt),
    (error) => error instanceof AirDataError && error.code === 'upstream_schema_error',
  );
  assert.throws(
    () => normalizeAirKoreaRows([
      { stationName: '다른 곳', dataTime: '2026-09-14 10:00', pm10Value: '1' },
    ], identity, receivedAt),
    (error) => error instanceof AirDataError && error.code === 'upstream_schema_error',
  );
  assert.throws(
    () => normalizeAirKoreaRows([
      { dataTime: '2026-09-14 10:00' },
    ], identity, receivedAt),
    (error) => error instanceof AirDataError && error.code === 'upstream_schema_error',
  );
  assert.throws(
    () => normalizeAirKoreaRows([
      { dataTime: '2026-09-14 10:00', pm10Value: {}, pm25Value: '2' },
    ], identity, receivedAt),
    (error) => error instanceof AirDataError && error.code === 'upstream_schema_error',
  );

  const invalid = normalizeAirKoreaRows([
    { dataTime: '2026-09-14 10:00', pm10Value: '-1', pm25Value: 'not-a-number' },
  ], identity, receivedAt);
  assert.deepEqual(invalid.map((item) => item.value), [null, null]);
  assert.deepEqual(invalid.map((item) => item.quality), ['invalid_value', 'invalid_value']);
});

test('page decoder validates the assumed JSON envelope without retaining service messages', () => {
  const decoded = parseAirKoreaPage({
    response: {
      header: { resultCode: '00', resultMsg: 'synthetic message must not be stored' },
      body: { pageNo: 1, numOfRows: 100, totalCount: 0, items: [] },
    },
  });
  assert.deepEqual(decoded, { pageNo: 1, numOfRows: 100, totalCount: 0, items: [] });
  assert.throws(
    () => parseAirKoreaPage({ response: { header: { resultCode: '30' }, body: {} } }),
    (error) => error instanceof AirDataError && error.code === 'upstream_authentication_failed',
  );
  assert.throws(
    () => parseAirKoreaPage({ response: { header: { resultCode: '00' }, body: { items: {} } } }),
    (error) => error instanceof AirDataError && error.code === 'upstream_schema_error',
  );
});
