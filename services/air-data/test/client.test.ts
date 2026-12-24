import assert from 'node:assert/strict';
import test from 'node:test';

import { AirKoreaClient } from '../src/airkorea-client.ts';
import { AirDataError } from '../src/errors.ts';

function page(pageNo: number, totalCount: number, items: object[]): object {
  return {
    response: {
      header: { resultCode: '00', resultMsg: 'synthetic' },
      body: { pageNo, numOfRows: 100, totalCount, items },
    },
  };
}

function jsonResponse(value: object, status = 200): Response {
  return new Response(JSON.stringify(value), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

test('client fixes official parameters and URLSearchParams encodes a decoded key once', async () => {
  const urls: URL[] = [];
  const key = 'abc+/=';
  const client = new AirKoreaClient({
    fetchImplementation: (async (input) => {
      urls.push(new URL(String(input)));
      return jsonResponse(page(1, 0, []));
    }) as typeof fetch,
  });

  const result = await client.collect('종로구', key);
  assert.deepEqual(result, { rows: [], requestCount: 1 });
  assert.equal(urls[0].searchParams.get('serviceKey'), key);
  assert.equal(urls[0].searchParams.get('stationName'), '종로구');
  assert.equal(urls[0].searchParams.get('dataTerm'), 'DAILY');
  assert.equal(urls[0].searchParams.get('returnType'), 'json');
  assert.equal(urls[0].searchParams.get('ver'), '1.3');
  assert.equal(urls[0].searchParams.get('numOfRows'), '100');
  assert.equal(urls[0].href.includes(key), false);
});

test('client retries one transient failure and validates both pages as one bounded result', async () => {
  let calls = 0;
  const firstItems = Array.from({ length: 100 }, (_, index) => ({ index }));
  const secondItems = [{ index: 100 }];
  const client = new AirKoreaClient({
    sleep: async () => {},
    fetchImplementation: (async (input) => {
      calls += 1;
      if (calls === 1) return new Response('', { status: 503 });
      const requestedPage = Number(new URL(String(input)).searchParams.get('pageNo'));
      return jsonResponse(page(requestedPage, 101, requestedPage === 1 ? firstItems : secondItems));
    }) as typeof fetch,
  });

  const result = await client.collect('종로구', 'decoded-key');
  assert.equal(result.rows.length, 101);
  assert.equal(result.requestCount, 3);
  assert.equal(calls, 3);
});

test('rate limits, redirects, authentication, schema errors, and response caps do not retry', async (t) => {
  const cases: Array<{ name: string; response: () => Response; code: string }> = [
    { name: 'rate', response: () => new Response('', { status: 429 }), code: 'upstream_rate_limited' },
    { name: 'redirect', response: () => new Response('', { status: 302 }), code: 'upstream_redirect_rejected' },
    { name: 'auth', response: () => new Response('', { status: 403 }), code: 'upstream_authentication_failed' },
    { name: 'schema', response: () => jsonResponse({ response: {} }), code: 'upstream_schema_error' },
    { name: 'cap', response: () => new Response('12345'), code: 'upstream_response_too_large' },
  ];
  for (const item of cases) {
    await t.test(item.name, async () => {
      let calls = 0;
      const client = new AirKoreaClient({
        bodyLimitBytes: item.name === 'cap' ? 4 : undefined,
        fetchImplementation: (async () => {
          calls += 1;
          return item.response();
        }) as typeof fetch,
      });
      await assert.rejects(
        () => client.collect('종로구', 'decoded-key'),
        (error) => error instanceof AirDataError && error.code === item.code,
      );
      assert.equal(calls, 1);
    });
  }
});

test('timeout covers the fetch through body boundary and only retries once', async () => {
  let calls = 0;
  const client = new AirKoreaClient({
    timeoutMilliseconds: 5,
    sleep: async () => {},
    fetchImplementation: ((_, init) => {
      calls += 1;
      return new Promise<Response>((_resolve, reject) => {
        init?.signal?.addEventListener('abort', () => reject(new Error('synthetic abort')), { once: true });
      });
    }) as typeof fetch,
  });
  await assert.rejects(
    () => client.collect('종로구', 'decoded-key'),
    (error) => error instanceof AirDataError && error.code === 'upstream_timeout',
  );
  assert.equal(calls, 2);
});

test('streaming body cap cancels the response reader', async () => {
  let cancelled = false;
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      controller.enqueue(new TextEncoder().encode('12345'));
    },
    cancel() {
      cancelled = true;
    },
  });
  const client = new AirKoreaClient({
    bodyLimitBytes: 4,
    fetchImplementation: (async () => new Response(stream)) as typeof fetch,
  });
  await assert.rejects(
    () => client.collect('종로구', 'decoded-key'),
    (error) => error instanceof AirDataError && error.code === 'upstream_response_too_large',
  );
  assert.equal(cancelled, true);
});

test('a rejecting cleanup does not turn a fixed non-retry response into a network retry', async () => {
  let calls = 0;
  const stream = new ReadableStream<Uint8Array>({
    cancel() {
      return Promise.reject(new Error('private cleanup detail'));
    },
  });
  const client = new AirKoreaClient({
    fetchImplementation: (async () => {
      calls += 1;
      return new Response(stream, { status: 429 });
    }) as typeof fetch,
  });
  await assert.rejects(
    () => client.collect('종로구', 'decoded-key'),
    (error) => error instanceof AirDataError && error.code === 'upstream_rate_limited',
  );
  assert.equal(calls, 1);
});

test('inconsistent pagination and more than 200 source rows fail closed', async () => {
  const inconsistent = new AirKoreaClient({
    fetchImplementation: (async () => jsonResponse(page(1, 2, [{}]))) as typeof fetch,
  });
  await assert.rejects(
    () => inconsistent.collect('종로구', 'decoded-key'),
    (error) => error instanceof AirDataError && error.code === 'upstream_schema_error',
  );

  const oversized = new AirKoreaClient({
    fetchImplementation: (async () => jsonResponse(page(1, 201, Array.from({ length: 100 }, () => ({}))))) as typeof fetch,
  });
  await assert.rejects(
    () => oversized.collect('종로구', 'decoded-key'),
    (error) => error instanceof AirDataError && error.code === 'upstream_schema_error',
  );
});
