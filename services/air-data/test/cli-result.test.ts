import assert from 'node:assert/strict';
import test from 'node:test';

import { runAndClose } from '../src/cli-result.ts';
import { AirDataError } from '../src/errors.ts';

test('CLI result is published only after close succeeds', async () => {
  assert.deepEqual(
    await runAndClose(async () => ({ count: 1 }), () => {}, 'subway_database_unavailable'),
    { ok: true, value: { count: 1 } },
  );

  const canary = 'sensitive close detail';
  const failedClose = await runAndClose(
    async () => ({ count: 1 }),
    () => { throw new Error(canary); },
    'subway_database_unavailable',
  );
  assert.deepEqual(failedClose, { ok: false, code: 'subway_database_unavailable' });
  assert.equal(JSON.stringify(failedClose).includes(canary), false);
});

test('CLI close failure replaces an earlier result or error with one fixed database code', async () => {
  const failedOperation = await runAndClose(
    async () => { throw new AirDataError('upstream_timeout'); },
    () => {},
    'database_unavailable',
  );
  assert.deepEqual(failedOperation, { ok: false, code: 'upstream_timeout' });

  const failedBoth = await runAndClose(
    async () => { throw new AirDataError('upstream_timeout'); },
    () => { throw new Error('private path'); },
    'database_unavailable',
  );
  assert.deepEqual(failedBoth, { ok: false, code: 'database_unavailable' });
});
