import assert from 'node:assert/strict';
import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process';
import { once } from 'node:events';
import { mkdtempSync, rmSync } from 'node:fs';
import { createServer as createNetServer } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';

import { stationId } from '../src/airkorea-normalizer.ts';
import { ObservationStore } from '../src/observation-store.ts';
import { subwayPointId, type SubwayPointIdentity } from '../src/subway-domain.ts';
import { SubwayObservationStore } from '../src/subway-store.ts';

const subwayIdentity: SubwayPointIdentity = {
  locationName: '합성도시',
  lineName: '합성1호선',
  branchName: '합성역',
  operatorName: '합성기관',
  pointId: subwayPointId('합성도시', '합성1호선', '합성역', '합성기관'),
  regionId: 'synthetic-subway',
};

async function availablePort(): Promise<number> {
  const server = createNetServer();
  await new Promise<void>((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', resolve);
  });
  const address = server.address();
  assert.ok(address && typeof address !== 'string');
  const port = address.port;
  await new Promise<void>((resolve, reject) => server.close((error) => (error ? reject(error) : resolve())));
  return port;
}

function cleanEnvironment(extra: Record<string, string>): NodeJS.ProcessEnv {
  const environment = Object.fromEntries(
    Object.entries(process.env).filter(([key]) => !key.startsWith('AIR_DATA_')),
  );
  return { ...environment, ...extra };
}

async function startServer(environment: NodeJS.ProcessEnv): Promise<{
  child: ChildProcessWithoutNullStreams;
  stderr: () => string;
}> {
  const child = spawn(process.execPath, ['src/index.ts'], {
    cwd: new URL('..', import.meta.url),
    env: environment,
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  let stdout = '';
  let stderr = '';
  child.stdout.setEncoding('utf8');
  child.stderr.setEncoding('utf8');
  child.stdout.on('data', (chunk) => { stdout += chunk; });
  child.stderr.on('data', (chunk) => { stderr += chunk; });

  await new Promise<void>((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('server start timeout')), 3_000);
    const poll = setInterval(() => {
      if (stdout.includes('air-data listening on ')) {
        clearTimeout(timeout);
        clearInterval(poll);
        resolve();
      }
    }, 10);
    child.once('exit', (code) => {
      clearTimeout(timeout);
      clearInterval(poll);
      reject(new Error(`server exited before listening: ${code}`));
    });
  });
  return { child, stderr: () => stderr };
}

async function stopServer(child: ChildProcessWithoutNullStreams): Promise<void> {
  if (child.exitCode !== null || child.signalCode !== null) return;
  const exited = once(child, 'exit');
  child.kill('SIGTERM');
  await exited;
}

function createUnknownDatabase(path: string): void {
  const database = new DatabaseSync(path);
  database.exec("CREATE TABLE sentinel(value TEXT); INSERT INTO sentinel VALUES ('preserve');");
  database.close();
}

test('server process keeps subway queries available when the outdoor database is foreign', async () => {
  const directory = mkdtempSync(join(tmpdir(), 'deulsum-source-isolation-subway-'));
  const outdoorPath = join(directory, 'foreign-outdoor.sqlite3');
  const subwayPath = join(directory, 'subway.sqlite3');
  createUnknownDatabase(outdoorPath);
  const subway = new SubwayObservationStore(subwayPath);
  subway.pinConfiguration(subwayIdentity);
  subway.close();
  const port = await availablePort();
  let processHandle: Awaited<ReturnType<typeof startServer>> | null = null;
  try {
    processHandle = await startServer(cleanEnvironment({
      AIR_DATA_PORT: String(port),
      AIR_DATA_DB_PATH: outdoorPath,
      AIR_DATA_STATION_NAME: '합성측정소',
      AIR_DATA_REGION_ID: 'synthetic-outdoor',
      AIR_DATA_SUBWAY_DB_PATH: subwayPath,
      AIR_DATA_SUBWAY_LOCATION_NAME: subwayIdentity.locationName,
      AIR_DATA_SUBWAY_LINE_NAME: subwayIdentity.lineName,
      AIR_DATA_SUBWAY_BRANCH_NAME: subwayIdentity.branchName,
      AIR_DATA_SUBWAY_OPERATOR_NAME: subwayIdentity.operatorName,
      AIR_DATA_SUBWAY_REGION_ID: subwayIdentity.regionId,
    }));
    const subwayResponse = await fetch(
      `http://127.0.0.1:${port}/v1/subway-observations?regionId=synthetic-subway&fromRaw=2026091307&toRaw=2026091308`,
    );
    assert.equal(subwayResponse.status, 200);
    assert.equal((await subwayResponse.json()).status, 'empty');
    const outdoorResponse = await fetch(
      `http://127.0.0.1:${port}/v1/observations?regionId=synthetic-outdoor&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z`,
    );
    assert.equal(outdoorResponse.status, 503);
    assert.equal((await outdoorResponse.json()).error.code, 'database_unavailable');
    assert.equal(processHandle.stderr(), '');
  } finally {
    if (processHandle) await stopServer(processHandle.child);
    rmSync(directory, { recursive: true, force: true });
  }
});

test('server process keeps outdoor queries available while a subway point mismatch stays isolated', async () => {
  const directory = mkdtempSync(join(tmpdir(), 'deulsum-source-isolation-outdoor-'));
  const outdoorPath = join(directory, 'outdoor.sqlite3');
  const subwayPath = join(directory, 'mismatched-subway.sqlite3');
  const outdoor = new ObservationStore(outdoorPath);
  outdoor.pinConfiguration({
    stationName: '합성측정소',
    stationId: stationId('합성측정소'),
    regionId: 'synthetic-outdoor',
  });
  outdoor.close();
  const subway = new SubwayObservationStore(subwayPath);
  subway.pinConfiguration(subwayIdentity);
  subway.close();
  const port = await availablePort();
  let processHandle: Awaited<ReturnType<typeof startServer>> | null = null;
  try {
    processHandle = await startServer(cleanEnvironment({
      AIR_DATA_PORT: String(port),
      AIR_DATA_DB_PATH: outdoorPath,
      AIR_DATA_STATION_NAME: '합성측정소',
      AIR_DATA_REGION_ID: 'synthetic-outdoor',
      AIR_DATA_SUBWAY_DB_PATH: subwayPath,
      AIR_DATA_SUBWAY_LOCATION_NAME: subwayIdentity.locationName,
      AIR_DATA_SUBWAY_LINE_NAME: subwayIdentity.lineName,
      AIR_DATA_SUBWAY_BRANCH_NAME: '다른 합성역',
      AIR_DATA_SUBWAY_OPERATOR_NAME: subwayIdentity.operatorName,
      AIR_DATA_SUBWAY_REGION_ID: subwayIdentity.regionId,
    }));
    const outdoorResponse = await fetch(
      `http://127.0.0.1:${port}/v1/observations?regionId=synthetic-outdoor&from=2026-09-14T00:00:00Z&to=2026-09-14T01:00:00Z`,
    );
    assert.equal(outdoorResponse.status, 200);
    assert.equal((await outdoorResponse.json()).status, 'empty');
    const subwayResponse = await fetch(
      `http://127.0.0.1:${port}/v1/subway-observations?regionId=synthetic-subway&fromRaw=2026091307&toRaw=2026091308`,
    );
    assert.equal(subwayResponse.status, 503);
    assert.equal((await subwayResponse.json()).error.code, 'subway_configuration_mismatch');
    assert.equal(processHandle.stderr(), '');
  } finally {
    if (processHandle) await stopServer(processHandle.child);
    rmSync(directory, { recursive: true, force: true });
  }
});
