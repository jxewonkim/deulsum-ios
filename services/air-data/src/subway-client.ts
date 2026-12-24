import { AirDataError } from './errors.ts';
import { parseSubwayPage, type ParsedSubwayPage } from './subway-normalizer.ts';
import type { SubwayPointIdentity } from './subway-domain.ts';

export const SUBWAY_ENDPOINT =
  'https://apis.data.go.kr/B552584/udgdScnAutoMntnwRltmUlfdInfoService/getUlfdInfo';
export const SUBWAY_PAGE_SIZE = 100;
export const SUBWAY_MAX_PAGES = 2;
export const SUBWAY_MAX_ROWS = SUBWAY_PAGE_SIZE * SUBWAY_MAX_PAGES;
export const SUBWAY_MAX_BODY_BYTES = 1024 * 1024;
export const SUBWAY_REQUEST_TIMEOUT_MILLISECONDS = 10_000;
export const SUBWAY_RETRY_BACKOFF_MILLISECONDS = 100;

export interface SubwayCollectionResult {
  rows: Record<string, unknown>[];
  totalCount: number;
  requestCount: number;
}

export interface SubwayClientOptions {
  fetchImplementation?: typeof fetch;
  sleep?: (milliseconds: number) => Promise<void>;
  timeoutMilliseconds?: number;
  bodyLimitBytes?: number;
}

export class SubwayClient {
  private readonly fetchImplementation: typeof fetch;
  private readonly sleep: (milliseconds: number) => Promise<void>;
  private readonly timeoutMilliseconds: number;
  private readonly bodyLimitBytes: number;
  private requestCount = 0;

  constructor(options: SubwayClientOptions = {}) {
    this.fetchImplementation = options.fetchImplementation ?? fetch;
    this.sleep = options.sleep ?? ((milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds)));
    this.timeoutMilliseconds = options.timeoutMilliseconds ?? SUBWAY_REQUEST_TIMEOUT_MILLISECONDS;
    this.bodyLimitBytes = options.bodyLimitBytes ?? SUBWAY_MAX_BODY_BYTES;
  }

  async collect(
    identity: SubwayPointIdentity,
    rawHour: string,
    decodedServiceKey: string,
  ): Promise<SubwayCollectionResult> {
    this.requestCount = 0;
    const first = await this.fetchPageWithRetry(1, identity, rawHour, decodedServiceKey);
    this.validatePage(first, 1, first.totalCount);
    if (first.totalCount > SUBWAY_MAX_ROWS) throw new AirDataError('upstream_schema_error');
    const pageCount = Math.max(1, Math.ceil(first.totalCount / SUBWAY_PAGE_SIZE));
    if (pageCount > SUBWAY_MAX_PAGES) throw new AirDataError('upstream_schema_error');

    const pages = [first];
    if (pageCount === 2) {
      const second = await this.fetchPageWithRetry(2, identity, rawHour, decodedServiceKey);
      this.validatePage(second, 2, first.totalCount);
      pages.push(second);
    }
    const rows = pages.flatMap((page) => page.items);
    if (rows.length !== first.totalCount) throw new AirDataError('upstream_schema_error');
    return { rows, totalCount: first.totalCount, requestCount: this.requestCount };
  }

  private validatePage(page: ParsedSubwayPage, expectedPage: number, expectedTotal: number): void {
    if (
      page.pageNo !== expectedPage
      || page.numOfRows !== SUBWAY_PAGE_SIZE
      || page.totalCount !== expectedTotal
    ) {
      throw new AirDataError('upstream_schema_error');
    }
    const expectedRows = Math.max(
      0,
      Math.min(SUBWAY_PAGE_SIZE, expectedTotal - (expectedPage - 1) * SUBWAY_PAGE_SIZE),
    );
    if (page.items.length !== expectedRows) throw new AirDataError('upstream_schema_error');
  }

  private async fetchPageWithRetry(
    pageNo: number,
    identity: SubwayPointIdentity,
    rawHour: string,
    decodedServiceKey: string,
  ): Promise<ParsedSubwayPage> {
    for (let attempt = 0; attempt < 2; attempt += 1) {
      try {
        return await this.fetchPage(pageNo, identity, rawHour, decodedServiceKey);
      } catch (error) {
        if (!(error instanceof AirDataError) || !error.retryable || attempt === 1) throw error;
        await this.sleep(SUBWAY_RETRY_BACKOFF_MILLISECONDS);
      }
    }
    throw new AirDataError('upstream_network_error');
  }

  private async fetchPage(
    pageNo: number,
    identity: SubwayPointIdentity,
    rawHour: string,
    decodedServiceKey: string,
  ): Promise<ParsedSubwayPage> {
    const url = new URL(SUBWAY_ENDPOINT);
    url.search = new URLSearchParams({
      serviceKey: decodedServiceKey,
      returnType: 'json',
      pageNo: String(pageNo),
      numOfRows: String(SUBWAY_PAGE_SIZE),
      slineNm: identity.lineName,
      pstnNm: identity.locationName,
      msrmtDt: rawHour,
    }).toString();

    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), this.timeoutMilliseconds);
    try {
      this.requestCount += 1;
      const response = await this.fetchImplementation(url, {
        method: 'GET',
        redirect: 'manual',
        signal: controller.signal,
        headers: { accept: 'application/json' },
      });
      if (response.status >= 300 && response.status < 400) {
        cancelResponseBody(response);
        throw new AirDataError('upstream_redirect_rejected');
      }
      if (response.status === 429) {
        cancelResponseBody(response);
        throw new AirDataError('upstream_rate_limited');
      }
      if (response.status === 401 || response.status === 403) {
        cancelResponseBody(response);
        throw new AirDataError('upstream_authentication_failed');
      }
      if (response.status >= 500) {
        cancelResponseBody(response);
        throw new AirDataError('upstream_server_error', true);
      }
      if (!response.ok) {
        cancelResponseBody(response);
        throw new AirDataError('upstream_service_error');
      }

      const bytes = await readBoundedBody(response, this.bodyLimitBytes);
      let payload: unknown;
      try {
        payload = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
      } catch {
        throw new AirDataError('upstream_schema_error');
      }
      return parseSubwayPage(payload);
    } catch (error) {
      if (error instanceof AirDataError) throw error;
      if (controller.signal.aborted) throw new AirDataError('upstream_timeout', true);
      throw new AirDataError('upstream_network_error', true);
    } finally {
      clearTimeout(timeout);
    }
  }
}

function cancelResponseBody(response: Response): void {
  try {
    void response.body?.cancel().catch(() => undefined);
  } catch {
    // Cancellation is cleanup; preserve the already classified upstream result.
  }
}

function cancelReader(reader: ReadableStreamDefaultReader<Uint8Array>): void {
  try {
    void reader.cancel().catch(() => undefined);
  } catch {
    // Cancellation is cleanup; preserve the bounded read result.
  }
}

async function readBoundedBody(response: Response, maximumBytes: number): Promise<Uint8Array> {
  const contentLength = response.headers.get('content-length');
  if (contentLength !== null) {
    const parsed = Number(contentLength);
    if (!Number.isSafeInteger(parsed) || parsed < 0) {
      cancelResponseBody(response);
      throw new AirDataError('upstream_schema_error');
    }
    if (parsed > maximumBytes) {
      cancelResponseBody(response);
      throw new AirDataError('upstream_response_too_large');
    }
  }
  if (!response.body) throw new AirDataError('upstream_schema_error');

  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let byteCount = 0;
  try {
    while (true) {
      const chunk = await reader.read();
      if (chunk.done) break;
      byteCount += chunk.value.byteLength;
      if (byteCount > maximumBytes) {
        cancelReader(reader);
        throw new AirDataError('upstream_response_too_large');
      }
      chunks.push(chunk.value);
    }
  } catch (error) {
    cancelReader(reader);
    throw error;
  } finally {
    reader.releaseLock();
  }

  const joined = new Uint8Array(byteCount);
  let offset = 0;
  for (const chunk of chunks) {
    joined.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return joined;
}
