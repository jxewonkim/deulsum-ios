import assert from 'node:assert/strict';
import test from 'node:test';

import {
  SUBWAY_ENDPOINT,
  SUBWAY_PAGE_SIZE,
  SubwayClient,
} from '../src/subway-client.ts';
import { subwayPointId, type SubwayPointIdentity } from '../src/subway-domain.ts';
import { AirDataError } from '../src/errors.ts';

const identity: SubwayPointIdentity = {
  locationName: '서울', lineName: '2호선', branchName: '합성대상역', operatorName: '합성운영기관',
  pointId: subwayPointId('서울', '2호선', '합성대상역', '합성운영기관'), regionId: 'seoul-line-2-synthetic',
};

function page(pageNo: number, totalCount: number, items: object[], numOfRows = 100): object {
  return { header: { resultCode: '200', resultMsg: 'synthetic' }, body: { pageNo, numOfRows, totalCount, items } };
}

function json(value: unknown, status = 200, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(value), { status, headers: { 'content-type': 'application/json', ...headers } });
}

function rejectsCode(code: string): (error: unknown) => boolean {
  return (error) => error instanceof AirDataError && error.code === code;
}

test('request fixes endpoint, exact upstream filters, manual redirect, and one URLSearchParams encoding pass', async () => {
  const seen: Array<{ url: URL; init?: RequestInit }> = [];
  const key = 'synthetic+/= key';
  const client = new SubwayClient({
    fetchImplementation: (async (input, init) => {
      seen.push({ url: new URL(String(input)), init });
      return json(page(1, 0, []));
    }) as typeof fetch,
  });
  assert.deepEqual(await client.collect(identity, '2026091307', key), { rows: [], totalCount: 0, requestCount: 1 });
  assert.equal(seen.length, 1);
  assert.equal(`${seen[0].url.origin}${seen[0].url.pathname}`, SUBWAY_ENDPOINT);
  assert.deepEqual(Object.fromEntries(seen[0].url.searchParams), {
    serviceKey: key,
    returnType: 'json',
    pageNo: '1',
    numOfRows: String(SUBWAY_PAGE_SIZE),
    slineNm: identity.lineName,
    pstnNm: identity.locationName,
    msrmtDt: '2026091307',
  });
  assert.equal(seen[0].url.href.includes(key), false);
  assert.equal(seen[0].url.searchParams.has('brnchNm'), false);
  assert.equal(seen[0].url.searchParams.has('operInstNm'), false);
  assert.equal(seen[0].init?.method, 'GET');
  assert.equal(seen[0].init?.redirect, 'manual');
  assert.equal((seen[0].init?.headers as Record<string, string>).accept, 'application/json');
});

test('101 rows require a strict second page and preserve source order without assuming recency', async () => {
  const calls: number[] = [];
  const first = Array.from({ length: 100 }, (_, index) => ({ sourceOrder: index }));
  const client = new SubwayClient({
    fetchImplementation: (async (input) => {
      const requested = Number(new URL(String(input)).searchParams.get('pageNo'));
      calls.push(requested);
      return json(page(requested, 101, requested === 1 ? first : [{ sourceOrder: 100 }]));
    }) as typeof fetch,
  });
  const result = await client.collect(identity, '2026091307', 'fake');
  assert.deepEqual(calls, [1, 2]);
  assert.equal(result.requestCount, 2);
  assert.equal(result.totalCount, 101);
  assert.deepEqual(result.rows.map((item) => item.sourceOrder), Array.from({ length: 101 }, (_, index) => index));
});

test('page metadata, expected item counts, direct-array shape, and the 200-row cap fail closed', async (t) => {
  const cases: Array<{ name: string; responder: (pageNo: number) => unknown }> = [
    { name: 'string page number', responder: () => ({ header: { resultCode: '200' }, body: { pageNo: '1', numOfRows: 100, totalCount: 0, items: [] } }) },
    { name: 'nested item wrapper', responder: () => ({ header: { resultCode: '200' }, body: { pageNo: 1, numOfRows: 100, totalCount: 0, items: { item: [] } } }) },
    { name: 'missing row', responder: () => page(1, 2, [{}]) },
    { name: 'oversized total', responder: () => page(1, 201, Array.from({ length: 100 }, () => ({}))) },
    { name: 'wrong second page number', responder: (number) => page(number === 1 ? 1 : 1, 101, number === 1 ? Array.from({ length: 100 }, () => ({})) : [{}]) },
    { name: 'changed total on page two', responder: (number) => page(number, number === 1 ? 101 : 102, number === 1 ? Array.from({ length: 100 }, () => ({})) : [{}, {}]) },
    { name: 'wrong configured page size', responder: () => page(1, 0, [], 10) },
  ];
  for (const item of cases) {
    await t.test(item.name, async () => {
      let calls = 0;
      const client = new SubwayClient({ fetchImplementation: (async (input) => {
        calls += 1;
        return json(item.responder(Number(new URL(String(input)).searchParams.get('pageNo'))));
      }) as typeof fetch });
      await assert.rejects(() => client.collect(identity, '2026091307', 'fake'), rejectsCode('upstream_schema_error'));
      assert.ok(calls === 1 || calls === 2);
    });
  }
});

test('only network, timeout, and 5xx are retried once with the fixed backoff', async (t) => {
  const transientCases: Array<{ name: string; response: () => Promise<Response>; code: string }> = [
    { name: 'network', response: async () => { throw new Error('synthetic network'); }, code: 'upstream_network_error' },
    { name: 'server', response: async () => new Response('', { status: 503 }), code: 'upstream_server_error' },
  ];
  for (const item of transientCases) {
    await t.test(item.name, async () => {
      let calls = 0; const sleeps: number[] = [];
      const client = new SubwayClient({
        sleep: async (milliseconds) => { sleeps.push(milliseconds); },
        fetchImplementation: (async () => { calls += 1; return item.response(); }) as typeof fetch,
      });
      await assert.rejects(() => client.collect(identity, '2026091307', 'fake'), rejectsCode(item.code));
      assert.equal(calls, 2);
      assert.deepEqual(sleeps, [100]);
    });
  }

  await t.test('timeout includes an unfinished body', async () => {
    let calls = 0;
    const client = new SubwayClient({
      timeoutMilliseconds: 5,
      sleep: async () => {},
      fetchImplementation: (async (_input, init) => {
        calls += 1;
        let bodyController: ReadableStreamDefaultController<Uint8Array>;
        const body = new ReadableStream<Uint8Array>({ start(controller) { bodyController = controller; } });
        init?.signal?.addEventListener('abort', () => bodyController.error(new Error('synthetic body abort')), { once: true });
        return new Response(body);
      }) as typeof fetch,
    });
    await assert.rejects(() => client.collect(identity, '2026091307', 'fake'), rejectsCode('upstream_timeout'));
    assert.equal(calls, 2);
  });
});

test('redirect, rate limit, authentication, other 4xx, schema, and size errors never retry or expose the key', async (t) => {
  const fakeKey = 'D06C_SECRET_CANARY_+/=';
  const cases: Array<{ name: string; response: () => Response; code: string; bodyLimitBytes?: number }> = [
    { name: 'redirect', response: () => new Response('', { status: 302 }), code: 'upstream_redirect_rejected' },
    { name: 'rate', response: () => new Response('', { status: 429 }), code: 'upstream_rate_limited' },
    { name: 'http auth', response: () => new Response('', { status: 403 }), code: 'upstream_authentication_failed' },
    { name: 'other client error', response: () => new Response('', { status: 422 }), code: 'upstream_service_error' },
    { name: 'body auth', response: () => json({ header: { resultCode: '30' }, body: {} }), code: 'upstream_authentication_failed' },
    { name: 'body service', response: () => json({ header: { resultCode: '999' }, body: {} }), code: 'upstream_service_error' },
    { name: 'schema', response: () => json({ header: { resultCode: '200' }, body: {} }), code: 'upstream_schema_error' },
    { name: 'declared size', response: () => new Response('x', { headers: { 'content-length': '5' } }), code: 'upstream_response_too_large', bodyLimitBytes: 4 },
    { name: 'invalid length', response: () => new Response('x', { headers: { 'content-length': 'NaN' } }), code: 'upstream_schema_error' },
  ];
  for (const item of cases) {
    await t.test(item.name, async () => {
      let calls = 0;
      const client = new SubwayClient({
        bodyLimitBytes: item.bodyLimitBytes,
        fetchImplementation: (async () => { calls += 1; return item.response(); }) as typeof fetch,
      });
      let caught: unknown;
      try { await client.collect(identity, '2026091307', fakeKey); } catch (error) { caught = error; }
      assert.ok(caught instanceof AirDataError);
      assert.equal(caught.code, item.code);
      assert.equal(calls, 1);
      assert.equal(`${caught.name}:${caught.message}:${caught.stack ?? ''}`.includes(fakeKey), false);
    });
  }
});

test('body cancellation failures cannot replace fixed non-retry errors', async (t) => {
  const cases: Array<{
    name: string;
    status: number;
    code: string;
    cancel: () => Promise<void>;
    headers?: Headers;
    bodyLimitBytes?: number;
  }> = [
    {
      name: 'redirect with throwing cancel', status: 302, code: 'upstream_redirect_rejected',
      cancel: () => { throw new Error('synthetic cancel throw'); },
    },
    {
      name: 'rate limit with rejected cancel', status: 429, code: 'upstream_rate_limited',
      cancel: async () => { throw new Error('synthetic cancel rejection'); },
    },
    {
      name: 'authentication with throwing cancel', status: 403, code: 'upstream_authentication_failed',
      cancel: () => { throw new Error('synthetic cancel throw'); },
    },
    {
      name: 'other 4xx with rejected cancel', status: 422, code: 'upstream_service_error',
      cancel: async () => { throw new Error('synthetic cancel rejection'); },
    },
    {
      name: 'declared oversize with rejected cancel', status: 200, code: 'upstream_response_too_large',
      headers: new Headers({ 'content-length': '5' }), bodyLimitBytes: 4,
      cancel: async () => { throw new Error('synthetic cancel rejection'); },
    },
  ];

  for (const item of cases) {
    await t.test(item.name, async () => {
      let calls = 0;
      const response = {
        status: item.status,
        ok: item.status >= 200 && item.status < 300,
        headers: item.headers ?? new Headers(),
        body: { cancel: item.cancel },
      } as unknown as Response;
      const client = new SubwayClient({
        bodyLimitBytes: item.bodyLimitBytes,
        fetchImplementation: (async () => { calls += 1; return response; }) as typeof fetch,
      });
      await assert.rejects(() => client.collect(identity, '2026091307', 'fake'), rejectsCode(item.code));
      assert.equal(calls, 1);
    });
  }

  await t.test('stream limit with rejected reader cancel', async () => {
    let calls = 0;
    const stream = new ReadableStream<Uint8Array>({
      start(controller) { controller.enqueue(new TextEncoder().encode('12345')); },
      cancel() { throw new Error('synthetic reader cancel rejection'); },
    });
    const client = new SubwayClient({
      bodyLimitBytes: 4,
      fetchImplementation: (async () => { calls += 1; return new Response(stream); }) as typeof fetch,
    });
    await assert.rejects(
      () => client.collect(identity, '2026091307', 'fake'),
      rejectsCode('upstream_response_too_large'),
    );
    assert.equal(calls, 1);
  });

  await t.test('never-settling cancel cannot defeat the attempt time boundary', async () => {
    let calls = 0;
    const response = {
      status: 429,
      ok: false,
      headers: new Headers(),
      body: { cancel: () => new Promise<void>(() => {}) },
    } as unknown as Response;
    const client = new SubwayClient({
      timeoutMilliseconds: 5,
      fetchImplementation: (async () => { calls += 1; return response; }) as typeof fetch,
    });
    const outcome = await Promise.race([
      client.collect(identity, '2026091307', 'fake').then(
        () => ({ kind: 'resolved' as const }),
        (error: unknown) => ({ kind: 'rejected' as const, error }),
      ),
      new Promise<{ kind: 'deadline' }>((resolve) => setTimeout(() => resolve({ kind: 'deadline' }), 50)),
    ]);
    assert.equal(outcome.kind, 'rejected');
    assert.ok(outcome.kind === 'rejected' && rejectsCode('upstream_rate_limited')(outcome.error));
    assert.equal(calls, 1);
  });
});

test('streaming byte cap cancels the body and malformed UTF-8 is a schema error', async () => {
  let cancelled = false;
  const oversized = new ReadableStream<Uint8Array>({
    start(controller) { controller.enqueue(new TextEncoder().encode('12345')); },
    cancel() { cancelled = true; },
  });
  const capped = new SubwayClient({ bodyLimitBytes: 4, fetchImplementation: (async () => new Response(oversized)) as typeof fetch });
  await assert.rejects(() => capped.collect(identity, '2026091307', 'fake'), rejectsCode('upstream_response_too_large'));
  assert.equal(cancelled, true);

  const malformed = new SubwayClient({
    fetchImplementation: (async () => new Response(new Uint8Array([0xc3, 0x28]))) as typeof fetch,
  });
  await assert.rejects(() => malformed.collect(identity, '2026091307', 'fake'), rejectsCode('upstream_schema_error'));
});
