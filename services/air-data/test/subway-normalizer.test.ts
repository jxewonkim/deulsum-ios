import assert from 'node:assert/strict';
import test from 'node:test';

import { AirDataError } from '../src/errors.ts';
import {
  normalizeSubwayRows,
  parseSubwayPage,
} from '../src/subway-normalizer.ts';
import {
  subwayPointId,
  type SubwayPointIdentity,
} from '../src/subway-domain.ts';

const identity: SubwayPointIdentity = {
  locationName: '서울',
  lineName: '2호선',
  branchName: '합성대상역',
  operatorName: '합성운영기관',
  pointId: subwayPointId('서울', '2호선', '합성대상역', '합성운영기관'),
  regionId: 'seoul-line-2-synthetic',
};
const receivedAt = '2026-09-14T03:00:00.000Z';

function row(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    msrmtDt: '2026091307',
    slineNm: identity.lineName,
    pstnNm: identity.locationName,
    brnchNm: identity.branchName,
    operInstNm: identity.operatorName,
    artclNm: 'PM2.5',
    msinSttsIndctSeNm: '정상',
    msrmtVlNumv: 0,
    ...overrides,
  };
}

function assertCode(code: string): (error: unknown) => boolean {
  return (error) => error instanceof AirDataError && error.code === code;
}

test('raw calendar labels accept years 0001/0099 and Gregorian leap days without deriving an instant', () => {
  for (const rawTime of ['0001010100', '0099123123', '2000022923', '2024022900']) {
    const result = normalizeSubwayRows([row({ msrmtDt: rawTime })], identity, rawTime, receivedAt);
    assert.equal(result.observations.length, 1);
    assert.equal(result.observations[0].rawTime, rawTime);
  }

  for (const rawTime of [
    '0000010100', '10000010100', '1900022900', '2023022900', '2026043100',
    '2026130100', '2026091324', '202609130', '20260913070', '2026091307tail',
  ]) {
    assert.throws(
      () => normalizeSubwayRows([row({ msrmtDt: rawTime })], identity, rawTime, receivedAt),
      assertCode('upstream_schema_error'),
      rawTime,
    );
  }
});

test('number zero is retained as an unverified numeric while presence and original type stay distinct', () => {
  const cases: Array<{
    name: string;
    mutate: (value: Record<string, unknown>) => void;
    expected: [boolean, string, string | null, number | null, string, string];
  }> = [
    {
      name: 'missing',
      mutate: (value) => { delete value.msrmtVlNumv; },
      expected: [false, 'missing', null, null, 'missing', 'missing_field'],
    },
    { name: 'null', mutate: (value) => { value.msrmtVlNumv = null; }, expected: [true, 'null', null, null, 'missing', 'null_value'] },
    { name: 'number zero', mutate: (value) => { value.msrmtVlNumv = 0; }, expected: [true, 'number', '0', 0, 'numeric_unverified', 'numeric_format_only'] },
    { name: 'number decimal', mutate: (value) => { value.msrmtVlNumv = 12.5; }, expected: [true, 'number', '12.5', 12.5, 'numeric_unverified', 'numeric_format_only'] },
    { name: 'empty string', mutate: (value) => { value.msrmtVlNumv = ''; }, expected: [true, 'string', '', null, 'missing', 'blank_value'] },
    { name: 'space string', mutate: (value) => { value.msrmtVlNumv = '  '; }, expected: [true, 'string', '  ', null, 'missing', 'blank_value'] },
    { name: 'marker', mutate: (value) => { value.msrmtVlNumv = '-'; }, expected: [true, 'string', '-', null, 'missing', 'missing_marker'] },
    { name: 'numeric-looking string', mutate: (value) => { value.msrmtVlNumv = '0'; }, expected: [true, 'string', '0', null, 'invalid_type', 'unexpected_string_value'] },
    { name: 'negative', mutate: (value) => { value.msrmtVlNumv = -1; }, expected: [true, 'number', '-1', null, 'invalid_value', 'negative_value'] },
    { name: 'infinity', mutate: (value) => { value.msrmtVlNumv = Infinity; }, expected: [true, 'number', 'Infinity', null, 'invalid_value', 'non_finite_value'] },
  ];

  for (const item of cases) {
    const input = row();
    item.mutate(input);
    const observation = normalizeSubwayRows([input], identity, '2026091307', receivedAt).observations[0];
    assert.deepEqual([
      observation.rawValuePresent,
      observation.rawValueType,
      observation.rawValue,
      observation.numericValue,
      observation.quality,
      observation.qualityReason,
    ], item.expected, item.name);
  }

  for (const invalid of [true, {}, [], 1n]) {
    assert.throws(
      () => normalizeSubwayRows([row({ msrmtVlNumv: invalid })], identity, '2026091307', receivedAt),
      assertCode('upstream_schema_error'),
    );
  }
  assert.throws(
    () => normalizeSubwayRows([row({ msrmtVlNumv: 'x'.repeat(101) })], identity, '2026091307', receivedAt),
    assertCode('upstream_schema_error'),
  );
});

test('raw device status remains pending evidence and Unicode content is not NFC-normalized before hashing', () => {
  const composed = normalizeSubwayRows([
    row({ msinSttsIndctSeNm: 'é', msrmtVlNumv: 3 }),
  ], identity, '2026091307', receivedAt).observations[0];
  const decomposed = normalizeSubwayRows([
    row({ msinSttsIndctSeNm: 'e\u0301', msrmtVlNumv: 3 }),
  ], identity, '2026091307', receivedAt).observations[0];
  assert.equal(composed.rawStatusPresent, true);
  assert.equal(composed.rawStatus, 'é');
  assert.equal(decomposed.rawStatus, 'e\u0301');
  assert.notEqual(composed.contentDigest, decomposed.contentDigest);
  assert.notEqual(
    subwayPointId('서울', '2호선', 'Café', '합성운영기관'),
    subwayPointId('서울', '2호선', 'Cafe\u0301', '합성운영기관'),
  );
  assert.equal(composed.quality, 'numeric_unverified');

  const absent = row();
  delete absent.msinSttsIndctSeNm;
  const [missing, explicitNull, empty, unknown, controlText] = [
    absent,
    row({ msinSttsIndctSeNm: null }),
    row({ msinSttsIndctSeNm: '' }),
    row({ msinSttsIndctSeNm: '공식코드표없음' }),
    row({ msinSttsIndctSeNm: '정상\n원문' }),
  ].map((input) => normalizeSubwayRows([input], identity, '2026091307', receivedAt).observations[0]);
  assert.deepEqual([missing.rawStatusPresent, missing.rawStatus], [false, null]);
  assert.deepEqual([explicitNull.rawStatusPresent, explicitNull.rawStatus], [true, null]);
  assert.deepEqual([empty.rawStatusPresent, empty.rawStatus], [true, '']);
  assert.deepEqual([unknown.rawStatusPresent, unknown.rawStatus], [true, '공식코드표없음']);
  assert.equal(controlText.rawStatus, '정상\n원문');
  assert.equal(JSON.parse(JSON.stringify({ value: controlText.rawStatus })).value, '정상\n원문');
  assert.equal(new Set([missing, explicitNull, empty, unknown, controlText].map((item) => item.contentDigest)).size, 5);

  for (const invalid of [0, false, {}, [], 'x'.repeat(101)]) {
    assert.throws(
      () => normalizeSubwayRows([row({ msinSttsIndctSeNm: invalid })], identity, '2026091307', receivedAt),
      assertCode('upstream_schema_error'),
    );
  }
});

test('request scope is exact before point selection, and an unrelated point cannot be relabelled', () => {
  const mismatches = [
    { msrmtDt: '2026091308' },
    { pstnNm: '부산' },
    { slineNm: '1호선' },
    { artclNm: 'PM10' },
  ];
  for (const mismatch of mismatches) {
    assert.throws(
      () => normalizeSubwayRows([row(mismatch)], identity, '2026091307', receivedAt),
      assertCode('upstream_schema_error'),
    );
  }
  assert.throws(
    () => normalizeSubwayRows([row({ brnchNm: '합성대상역\n' })], identity, '2026091307', receivedAt),
    assertCode('upstream_schema_error'),
  );

  const batch = normalizeSubwayRows([
    row(),
    row({ brnchNm: '다른역', msrmtVlNumv: 99 }),
    row({ operInstNm: '다른기관', msrmtVlNumv: 88 }),
  ], identity, '2026091307', receivedAt);
  assert.equal(batch.observations.length, 1);
  assert.equal(batch.observations[0].rawValue, '0');
  assert.equal(batch.excludedPointRows, 2);
});

test('same logical row yields stable digest evidence for store-level duplicate and conflict handling', () => {
  const exact = normalizeSubwayRows([row(), row()], identity, '2026091307', receivedAt);
  assert.equal(exact.observations.length, 2);
  assert.equal(exact.excludedPointRows, 0);
  assert.equal(exact.observations[0].logicalId, exact.observations[1].logicalId);
  assert.equal(exact.observations[0].contentDigest, exact.observations[1].contentDigest);

  const changed = normalizeSubwayRows([
    row({ msrmtVlNumv: 0 }),
    row({ msrmtVlNumv: 1 }),
  ], identity, '2026091307', receivedAt).observations;
  assert.equal(changed[0].logicalId, changed[1].logicalId);
  assert.notEqual(changed[0].contentDigest, changed[1].contentDigest);
});

test('page decoder accepts only the observed direct JSON envelope and strict wire types', () => {
  assert.deepEqual(parseSubwayPage({
    header: { resultCode: '200', resultMsg: 'not retained' },
    body: { pageNo: 1, numOfRows: 100, totalCount: 0, items: [] },
  }), { pageNo: 1, numOfRows: 100, totalCount: 0, items: [] });

  const schemaFailures = [
    { response: { header: { resultCode: '200' }, body: { pageNo: 1, numOfRows: 100, totalCount: 0, items: [] } } },
    { header: { resultCode: 200 }, body: { pageNo: 1, numOfRows: 100, totalCount: 0, items: [] } },
    { header: { resultCode: '200' }, body: { pageNo: '1', numOfRows: 100, totalCount: 0, items: [] } },
    { header: { resultCode: '200' }, body: { pageNo: 1, numOfRows: 100, totalCount: 0, items: { item: [] } } },
    { header: { resultCode: '00' }, body: { pageNo: 1, numOfRows: 100, totalCount: 0, items: [] } },
  ];
  for (const payload of schemaFailures) {
    assert.throws(() => parseSubwayPage(payload), assertCode(
      (payload as { header?: { resultCode?: unknown } }).header?.resultCode === '00'
        ? 'upstream_service_error'
        : 'upstream_schema_error',
    ));
  }
  assert.throws(
    () => parseSubwayPage({ header: { resultCode: '30' }, body: {} }),
    assertCode('upstream_authentication_failed'),
  );
});
