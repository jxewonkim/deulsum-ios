import assert from 'node:assert/strict';
import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer, request } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

const keyCanary = 'D16_KEY_CANARY_NEVER_LOG';
const stationCanary = 'D16_STATION_CANARY_NEVER_LOG';
const malformedCanary = 'D16_MALFORMED_CANARY_NEVER_LOG';
const serviceDirectory = new URL('..', import.meta.url);
const childTimeoutMilliseconds = 5_000;

function cleanEnvironment(extra: Record<string, string>): NodeJS.ProcessEnv {
  const environment = Object.fromEntries(
    Object.entries(process.env).filter(([key]) => !key.startsWith('AIR_DATA_')),
  );
  return { ...environment, ...extra };
}

function assertNoCanaries(label: string, text: string): void {
  for (const canary of [keyCanary, stationCanary, malformedCanary]) {
    assert.equal(text.includes(canary), false, `${label} exposed ${canary}`);
  }
}

function writeFetchPreload(directory: string): string {
  const path = join(directory, 'fetch-preload.mjs');
  writeFileSync(path, `
import { appendFileSync } from 'node:fs';
const eventPath = process.env.D16_EVENT_PATH;
const mode = process.env.D16_FETCH_MODE;
globalThis.fetch = async (input, init = {}) => {
  const url = new URL(typeof input === 'string' || input instanceof URL ? input : input.url);
  const expected = new Set(['serviceKey', 'stationName', 'dataTerm', 'pageNo', 'numOfRows', 'returnType', 'ver']);
  if (url.origin !== 'https://apis.data.go.kr'
      || url.pathname !== '/B552584/ArpltnInforInqireSvc/getMsrstnAcctoRltmMesureDnsty'
      || [...url.searchParams.keys()].some((key) => !expected.has(key))
      || url.searchParams.get('serviceKey') !== process.env.AIR_DATA_PUBLIC_API_KEY
      || url.searchParams.get('stationName') !== process.env.AIR_DATA_STATION_NAME
      || url.searchParams.get('dataTerm') !== 'DAILY'
      || url.searchParams.get('pageNo') !== '1'
      || url.searchParams.get('numOfRows') !== '100'
      || url.searchParams.get('returnType') !== 'json'
      || url.searchParams.get('ver') !== '1.3'
      || init.method !== 'GET' || init.redirect !== 'manual'
      || init.headers?.accept !== 'application/json') {
    appendFileSync(eventPath, JSON.stringify({ kind: 'scopeViolation' }) + '\\n');
    throw new Error('D16 upstream request scope mismatch');
  }
  appendFileSync(eventPath, JSON.stringify({ kind: 'fetch', names: [...url.searchParams.keys()].sort() }) + '\\n');
  if (mode === 'failure') throw new Error('D16 synthetic failure: ' + process.env.AIR_DATA_PUBLIC_API_KEY + ':' + process.env.AIR_DATA_STATION_NAME);
  return new Response(JSON.stringify({ response: { header: { resultCode: '00', resultMsg: 'synthetic' }, body: { items: [{ dataTime: '2026-09-15 10:00', stationName: process.env.AIR_DATA_STATION_NAME, pm10Value: '12', pm25Value: '7', pm10Flag: '', pm25Flag: '' }], numOfRows: 100, pageNo: 1, totalCount: 1 } } }), { status: 200, headers: { 'content-type': 'application/json' } });
};
`, 'utf8');
  return path;
}

async function runProcess(args: string[], environment: NodeJS.ProcessEnv): Promise<{
  status: number | null;
  stdout: string;
  stderr: string;
}> {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, args, {
      cwd: serviceDirectory,
      env: environment,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    let stdout = '';
    let stderr = '';
    child.stdout.setEncoding('utf8');
    child.stderr.setEncoding('utf8');
    child.stdout.on('data', (chunk) => { stdout += chunk; });
    child.stderr.on('data', (chunk) => { stderr += chunk; });
    let timeout: NodeJS.Timeout | null = setTimeout(() => {
      timeout = null;
      child.kill('SIGKILL');
      reject(new Error('child process timeout'));
    }, childTimeoutMilliseconds);
    child.once('error', (error) => {
      if (timeout) clearTimeout(timeout);
      timeout = null;
      child.kill('SIGKILL');
      reject(error);
    });
    child.once('close', (status) => {
      if (!timeout) return;
      clearTimeout(timeout);
      timeout = null;
      resolve({ status, stdout, stderr });
    });
  });
}

async function availablePort(): Promise<number> {
  const server = createServer();
  await new Promise<void>((resolve, reject) => server.listen(0, '127.0.0.1', resolve).once('error', reject));
  const address = server.address();
  assert.ok(address && typeof address !== 'string');
  await new Promise<void>((resolve, reject) => server.close((error) => error ? reject(error) : resolve()));
  return address.port;
}

async function httpGet(port: number, path: string): Promise<{ status: number | undefined; body: string }> {
  return new Promise((resolve, reject) => {
    const outgoing = request({ hostname: '127.0.0.1', port, method: 'GET', path }, (response) => {
      let body = '';
      response.setEncoding('utf8');
      response.on('data', (chunk) => { body += chunk; });
      response.on('end', () => resolve({ status: response.statusCode, body }));
    });
    outgoing.once('error', reject);
    outgoing.setTimeout(3_000, () => outgoing.destroy(new Error('HTTP request timeout')));
    outgoing.end();
  });
}

async function startServer(args: string[], environment: NodeJS.ProcessEnv): Promise<{
  child: ChildProcessWithoutNullStreams;
  output: () => { stdout: string; stderr: string };
}> {
  const child = spawn(process.execPath, args, { cwd: serviceDirectory, env: environment, stdio: ['ignore', 'pipe', 'pipe'] });
  let stdout = '';
  let stderr = '';
  child.stdout.setEncoding('utf8');
  child.stderr.setEncoding('utf8');
  child.stdout.on('data', (chunk) => { stdout += chunk; });
  child.stderr.on('data', (chunk) => { stderr += chunk; });
  await new Promise<void>((resolve, reject) => {
    let completed = false;
    const finish = (error?: Error) => {
      if (completed) return;
      completed = true;
      clearTimeout(timeout);
      clearInterval(polling);
      if (error) {
        child.kill('SIGKILL');
        reject(error);
      } else {
        resolve();
      }
    };
    const timeout = setTimeout(() => finish(new Error('server start timeout')), 3_000);
    const polling = setInterval(() => {
      if (stdout.includes('air-data listening on ')) {
        finish();
      }
    }, 10);
    child.once('exit', (code) => {
      finish(new Error(`server exited before listening: ${code}`));
    });
    child.once('error', (error) => finish(error));
  });
  return { child, output: () => ({ stdout, stderr }) };
}

async function stopServer(child: ChildProcessWithoutNullStreams): Promise<void> {
  if (child.exitCode !== null || child.signalCode !== null) return;
  await new Promise<void>((resolve) => {
    const timeout = setTimeout(() => {
      child.kill('SIGKILL');
      resolve();
    }, childTimeoutMilliseconds);
    child.once('exit', () => {
      clearTimeout(timeout);
      resolve();
    });
    child.kill('SIGTERM');
    child.once('close', () => clearTimeout(timeout));
  });
}

test('D16 synthetic canaries stay out of CLI/server output while upstream scope stays fixed', async () => {
  const directory = mkdtempSync(join(tmpdir(), 'deulsum-d16-privacy-'));
  try {
    const eventPath = join(directory, 'events.ndjson');
    writeFileSync(eventPath, '', 'utf8');
    const preload = writeFetchPreload(directory);
    const base = {
      AIR_DATA_DB_PATH: join(directory, 'air.sqlite3'),
      AIR_DATA_SUBWAY_DB_PATH: join(directory, 'subway.sqlite3'),
      AIR_DATA_STATION_NAME: stationCanary,
      AIR_DATA_REGION_ID: 'd16-synthetic',
      AIR_DATA_PUBLIC_API_KEY: keyCanary,
      D16_EVENT_PATH: eventPath,
    };

    const success = await runProcess(['--import', preload, 'src/collect.ts'], cleanEnvironment({ ...base, D16_FETCH_MODE: 'success' }));
    assert.equal(success.status, 0);
    assert.deepEqual(JSON.parse(success.stdout), {
      status: 'succeeded', rawRows: 1, normalizedObservations: 2,
      insertedRevisions: 2, exactDuplicates: 0, upstreamRequests: 1,
    });
    assert.equal(success.stderr, '');
    assertNoCanaries('successful CLI stdout', success.stdout);
    assertNoCanaries('successful CLI stderr', success.stderr);

    const failure = await runProcess(['--import', preload, 'src/collect.ts'], cleanEnvironment({
      ...base, AIR_DATA_DB_PATH: join(directory, 'failed.sqlite3'), D16_FETCH_MODE: 'failure',
    }));
    assert.equal(failure.status, 1);
    assert.equal(failure.stdout, '');
    assert.deepEqual(JSON.parse(failure.stderr), { status: 'failed', code: 'upstream_network_error' });
    assertNoCanaries('failed CLI stdout', failure.stdout);
    assertNoCanaries('failed CLI stderr', failure.stderr);
    const events = readFileSync(eventPath, 'utf8');
    assert.equal(events.split('\n').filter(Boolean).length, 3, 'the failed CLI retries its one retryable network error');
    assertNoCanaries('sanitized test event log', events);

    const port = await availablePort();
    const server = await startServer(['--import', preload, 'src/index.ts'], cleanEnvironment({
      ...base, AIR_DATA_PORT: String(port), D16_FETCH_MODE: 'failure',
    }));
    try {
      const valid = await httpGet(
        port,
        '/v1/observations?regionId=d16-synthetic&from=2026-09-15T00%3A00%3A00.000Z&to=2026-09-16T00%3A00%3A00.000Z',
      );
      assert.equal(valid.status, 200);
      const validBody = JSON.parse(valid.body);
      assert.equal(validBody.status, 'available');
      assert.deepEqual(validBody.range, {
        from: '2026-09-15T00:00:00.000Z', to: '2026-09-16T00:00:00.000Z', semantics: '[from,to)',
      });
      assert.equal(validBody.items.length, 2);
      assert.equal(valid.body.includes(keyCanary), false, 'public response must not contain an API key');
      assert.equal(validBody.region.stationName, stationCanary, 'synthetic station is an intentional public response field');

      const malformed = await httpGet(port, `/v1/observations?${malformedCanary}=1`);
      assert.equal(malformed.status, 400);
      assert.deepEqual(JSON.parse(malformed.body), {
        error: { code: 'invalid_query', message: 'Use one regionId, from, and to value with strict UTC Z timestamps.' },
      });
      assertNoCanaries('malformed HTTP body', malformed.body);
    } finally {
      await stopServer(server.child);
    }
    const serverOutput = server.output();
    assertNoCanaries('server stdout', serverOutput.stdout);
    assertNoCanaries('server stderr', serverOutput.stderr);
    const finalEvents = readFileSync(eventPath, 'utf8');
    const parsedEvents = finalEvents.trim().split('\n').map((line) => JSON.parse(line) as { kind: string; names?: string[] });
    assert.equal(parsedEvents.length, 3, 'HTTP queries must not trigger collection');
    assert.deepEqual(parsedEvents, Array.from({ length: 3 }, () => ({
      kind: 'fetch', names: ['dataTerm', 'numOfRows', 'pageNo', 'returnType', 'serviceKey', 'stationName', 'ver'],
    })));
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
});
