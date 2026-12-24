import { randomUUID } from 'node:crypto';
import { mkdirSync } from 'node:fs';
import { dirname } from 'node:path';
import { DatabaseSync, type SQLInputValue } from 'node:sqlite';

import {
  ADAPTER_VERSION,
  SOURCE_ID,
  TIME_ZONE_ASSUMPTION,
  UNIT,
  type CollectionAttemptStatus,
  type CollectionIdentity,
  type NormalizedObservation,
  type ObservationQueryResult,
  type StoredObservation,
} from './domain.ts';
import { AirDataError } from './errors.ts';
import { canonicalUtc, utcDay } from './time.ts';

const SCHEMA_VERSION = 1;
const COOLDOWN_MILLISECONDS = 15 * 60 * 1_000;
const DAILY_REQUEST_TOKEN_LIMIT = 384;
const TOKENS_PER_COLLECTION = 4;

type SqlRow = Record<string, unknown>;

export interface ReservedCollection {
  attemptId: string;
  startedAt: string;
  reservedRequestTokens: number;
}

export interface ObservationReader {
  identity(): CollectionIdentity | null;
  query(regionId: string, from: string, to: string, limit: number): ObservationQueryResult;
}

export class ObservationStore implements ObservationReader {
  readonly databasePath: string;
  private readonly database: DatabaseSync;

  constructor(databasePath: string) {
    this.databasePath = databasePath;
    if (databasePath !== ':memory:') mkdirSync(dirname(databasePath), { recursive: true });
    try {
      this.database = new DatabaseSync(databasePath);
      this.database.exec('PRAGMA busy_timeout = 5000; PRAGMA foreign_keys = ON; PRAGMA journal_mode = WAL;');
      this.configureSchema();
    } catch (error) {
      try { this.database?.close(); } catch { /* preserve the fixed open error */ }
      if (error instanceof AirDataError) throw error;
      throw new AirDataError('database_unavailable');
    }
  }

  close(): void {
    this.database.close();
  }

  pinConfiguration(identity: CollectionIdentity): void {
    this.transaction(() => this.pinOrMatchConfiguration(identity));
  }

  reserveCollection(identity: CollectionIdentity, startedAt: Date, attemptId = randomUUID()): ReservedCollection {
    const startedAtIso = canonicalUtc(startedAt);
    this.transaction(() => {
      this.pinOrMatchConfiguration(identity);
      const latest = this.database.prepare(
        'SELECT started_at FROM collection_attempts ORDER BY started_at DESC, id DESC LIMIT 1',
      ).get() as SqlRow | undefined;
      if (latest) {
        const elapsed = startedAt.getTime() - Date.parse(String(latest.started_at));
        if (elapsed < COOLDOWN_MILLISECONDS) throw new AirDataError('collection_cooldown');
      }

      const day = utcDay(startedAt);
      const ledger = this.database.prepare(
        'SELECT reserved_tokens FROM request_budget WHERE utc_day = ?',
      ).get(day) as SqlRow | undefined;
      const current = ledger ? Number(ledger.reserved_tokens) : 0;
      if (current + TOKENS_PER_COLLECTION > DAILY_REQUEST_TOKEN_LIMIT) {
        throw new AirDataError('daily_request_budget_exhausted');
      }
      this.database.prepare(`
        INSERT INTO request_budget(utc_day, reserved_tokens)
        VALUES (?, ?)
        ON CONFLICT(utc_day) DO UPDATE SET reserved_tokens = excluded.reserved_tokens
      `).run(day, current + TOKENS_PER_COLLECTION);
      this.database.prepare(`
        INSERT INTO collection_attempts(
          id, started_at, status, error_code, raw_row_count, normalized_count, reserved_request_tokens
        ) VALUES (?, ?, 'started', NULL, 0, 0, ?)
      `).run(attemptId, startedAtIso, TOKENS_PER_COLLECTION);
    });
    return { attemptId, startedAt: startedAtIso, reservedRequestTokens: TOKENS_PER_COLLECTION };
  }

  failCollection(attemptId: string, finishedAt: Date, code: string): void {
    const result = this.database.prepare(`
      UPDATE collection_attempts
      SET finished_at = ?, status = 'failed', error_code = ?
      WHERE id = ? AND status = 'started'
    `).run(canonicalUtc(finishedAt), code, attemptId);
    if (Number(result.changes) !== 1) throw new AirDataError('database_unavailable');
  }

  commitCollection(
    attemptId: string,
    finishedAt: Date,
    rawRowCount: number,
    observations: NormalizedObservation[],
  ): { insertedRevisions: number; exactDuplicates: number } {
    const unique = new Map<string, NormalizedObservation>();
    for (const observation of observations) {
      const existing = unique.get(observation.logicalId);
      if (existing && existing.contentDigest !== observation.contentDigest) {
        throw new AirDataError('batch_conflict');
      }
      if (!existing) unique.set(observation.logicalId, observation);
    }

    let insertedRevisions = 0;
    let exactDuplicates = 0;
    this.transaction(() => {
      const attempt = this.database.prepare(
        "SELECT status FROM collection_attempts WHERE id = ?",
      ).get(attemptId) as SqlRow | undefined;
      if (!attempt || attempt.status !== 'started') throw new AirDataError('database_unavailable');
      const latestAttempt = this.database.prepare(`
        SELECT id FROM collection_attempts ORDER BY started_at DESC, id DESC LIMIT 1
      `).get() as SqlRow | undefined;
      if (!latestAttempt || latestAttempt.id !== attemptId) {
        throw new AirDataError('stale_collection_attempt');
      }
      const pinned = this.configuredIdentity();
      if (!pinned) throw new AirDataError('configuration_mismatch');

      for (const observation of unique.values()) {
        if (
          observation.stationId !== pinned.stationId
          || observation.stationName !== pinned.stationName
          || observation.regionId !== pinned.regionId
        ) {
          throw new AirDataError('configuration_mismatch');
        }
        const head = this.database.prepare(`
          SELECT current_revision, current_digest
          FROM observation_heads WHERE logical_id = ?
        `).get(observation.logicalId) as SqlRow | undefined;
        if (head && String(head.current_digest) === observation.contentDigest) {
          this.database.prepare(`
            UPDATE observation_heads
            SET last_received_at = ?, seen_count = seen_count + 1
            WHERE logical_id = ?
          `).run(observation.receivedAt, observation.logicalId);
          exactDuplicates += 1;
          continue;
        }

        const revision = head ? Number(head.current_revision) + 1 : 1;
        this.insertRevision(observation, revision);
        if (head) {
          this.database.prepare(`
            UPDATE observation_heads
            SET current_revision = ?, current_digest = ?, last_received_at = ?, seen_count = seen_count + 1
            WHERE logical_id = ?
          `).run(revision, observation.contentDigest, observation.receivedAt, observation.logicalId);
        } else {
          this.database.prepare(`
            INSERT INTO observation_heads(
              logical_id, current_revision, current_digest, last_received_at, seen_count
            ) VALUES (?, ?, ?, ?, 1)
          `).run(observation.logicalId, revision, observation.contentDigest, observation.receivedAt);
        }
        insertedRevisions += 1;
      }

      const result = this.database.prepare(`
        UPDATE collection_attempts
        SET finished_at = ?, status = 'succeeded', error_code = NULL,
            raw_row_count = ?, normalized_count = ?
        WHERE id = ? AND status = 'started'
      `).run(canonicalUtc(finishedAt), rawRowCount, unique.size, attemptId);
      if (Number(result.changes) !== 1) throw new AirDataError('database_unavailable');
    });
    return { insertedRevisions, exactDuplicates };
  }

  query(regionId: string, from: string, to: string, limit: number): ObservationQueryResult {
    const identity = this.identity();
    if (!identity) throw new AirDataError('collection_not_configured');
    if (identity.regionId !== regionId) throw new AirDataError('region_not_found');
    const rows = this.database.prepare(`
      SELECT r.*, h.last_received_at, h.seen_count
      FROM observation_heads h
      JOIN observation_revisions r
        ON r.logical_id = h.logical_id AND r.revision = h.current_revision
      WHERE r.region_id = ? AND r.observed_at >= ? AND r.observed_at < ?
      ORDER BY r.observed_at ASC, r.pollutant ASC, r.logical_id ASC
      LIMIT ?
    `).all(regionId, from, to, limit + 1) as SqlRow[];
    if (rows.length > limit) throw new AirDataError('result_limit_exceeded');
    return {
      identity,
      items: rows.map(rowToObservation),
      collection: this.collectionStatus(),
    };
  }

  collectionStatus(): CollectionAttemptStatus {
    const latest = this.database.prepare(`
      SELECT started_at, status, error_code
      FROM collection_attempts ORDER BY started_at DESC, id DESC LIMIT 1
    `).get() as SqlRow | undefined;
    const success = this.database.prepare(`
      SELECT finished_at FROM collection_attempts
      WHERE status = 'succeeded' ORDER BY finished_at DESC, id DESC LIMIT 1
    `).get() as SqlRow | undefined;
    return {
      lastAttemptAt: latest ? String(latest.started_at) : null,
      lastSuccessAt: success ? String(success.finished_at) : null,
      lastStatus: latest ? String(latest.status) as CollectionAttemptStatus['lastStatus'] : 'never',
      lastErrorCode: latest?.error_code === null || latest?.error_code === undefined
        ? null
        : String(latest.error_code),
    };
  }

  identity(): CollectionIdentity | null {
    return this.configuredIdentity();
  }

  storageCounts(): Record<string, number> {
    const names = [
      'collection_attempts',
      'request_budget',
      'observation_heads',
      'observation_revisions',
    ];
    return Object.fromEntries(names.map((name) => {
      const row = this.database.prepare(`SELECT COUNT(*) AS count FROM ${name}`).get() as SqlRow;
      return [name, Number(row.count)];
    }));
  }

  private insertRevision(observation: NormalizedObservation, revision: number): void {
    const values: SQLInputValue[] = [
      observation.logicalId,
      revision,
      observation.sourceId,
      observation.stationId,
      observation.stationName,
      observation.stationNameOrigin,
      observation.regionId,
      observation.pollutant,
      observation.rawTime,
      observation.observedAt,
      observation.timeZoneAssumption,
      observation.rawValuePresent ? 1 : 0,
      observation.rawValue,
      observation.rawFlagPresent ? 1 : 0,
      observation.rawFlag,
      observation.value,
      observation.quality,
      observation.qualityReason,
      observation.receivedAt,
      observation.contentDigest,
      observation.adapterVersion,
    ];
    this.database.prepare(`
      INSERT INTO observation_revisions(
        logical_id, revision, source_id, station_id, station_name, station_name_origin,
        region_id, pollutant, raw_time, observed_at, time_zone_assumption,
        raw_value_present, raw_value, raw_flag_present, raw_flag, normalized_value,
        quality, quality_reason, received_at, content_digest, adapter_version
      ) VALUES (${values.map(() => '?').join(', ')})
    `).run(...values);
  }

  private configuredIdentity(): CollectionIdentity | null {
    const row = this.database.prepare(`
      SELECT station_name, station_id, region_id FROM collection_configuration WHERE singleton = 1
    `).get() as SqlRow | undefined;
    return row ? {
      stationName: String(row.station_name),
      stationId: String(row.station_id),
      regionId: String(row.region_id),
    } : null;
  }

  private pinOrMatchConfiguration(identity: CollectionIdentity): void {
    const pinned = this.configuredIdentity();
    if (!pinned) {
      this.database.prepare(`
        INSERT INTO collection_configuration(singleton, station_name, station_id, region_id)
        VALUES (1, ?, ?, ?)
      `).run(identity.stationName, identity.stationId, identity.regionId);
      return;
    }
    if (
      pinned.stationName !== identity.stationName
      || pinned.stationId !== identity.stationId
      || pinned.regionId !== identity.regionId
    ) {
      throw new AirDataError('configuration_mismatch');
    }
  }

  private transaction<T>(operation: () => T): T {
    this.database.exec('BEGIN IMMEDIATE');
    try {
      const result = operation();
      this.database.exec('COMMIT');
      return result;
    } catch (error) {
      try { this.database.exec('ROLLBACK'); } catch { /* preserve the original safe error */ }
      throw error;
    }
  }

  private configureSchema(): void {
    this.transaction(() => {
      const row = this.database.prepare('PRAGMA user_version').get() as SqlRow;
      const version = Number(row.user_version);
      if (version !== 0 && version !== SCHEMA_VERSION) {
        throw new AirDataError('unknown_database_schema');
      }
      if (version === SCHEMA_VERSION) return;
      const existing = this.database.prepare(`
        SELECT COUNT(*) AS count FROM sqlite_master
        WHERE type IN ('table', 'index', 'view', 'trigger') AND name NOT LIKE 'sqlite_%'
      `).get() as SqlRow;
      if (Number(existing.count) !== 0) throw new AirDataError('unknown_database_schema');
      this.database.exec(`
        CREATE TABLE collection_configuration(
          singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
          station_name TEXT NOT NULL,
          station_id TEXT NOT NULL,
          region_id TEXT NOT NULL
        );
        CREATE TABLE request_budget(
          utc_day TEXT PRIMARY KEY,
          reserved_tokens INTEGER NOT NULL CHECK(reserved_tokens >= 0)
        );
        CREATE TABLE collection_attempts(
          id TEXT PRIMARY KEY,
          started_at TEXT NOT NULL,
          finished_at TEXT,
          status TEXT NOT NULL CHECK(status IN ('started', 'succeeded', 'failed')),
          error_code TEXT,
          raw_row_count INTEGER NOT NULL,
          normalized_count INTEGER NOT NULL,
          reserved_request_tokens INTEGER NOT NULL
        );
        CREATE TABLE observation_heads(
          logical_id TEXT PRIMARY KEY,
          current_revision INTEGER NOT NULL CHECK(current_revision > 0),
          current_digest TEXT NOT NULL,
          last_received_at TEXT NOT NULL,
          seen_count INTEGER NOT NULL CHECK(seen_count > 0)
        );
        CREATE TABLE observation_revisions(
          logical_id TEXT NOT NULL,
          revision INTEGER NOT NULL CHECK(revision > 0),
          source_id TEXT NOT NULL,
          station_id TEXT NOT NULL,
          station_name TEXT NOT NULL,
          station_name_origin TEXT NOT NULL,
          region_id TEXT NOT NULL,
          pollutant TEXT NOT NULL CHECK(pollutant IN ('pm25', 'pm10')),
          raw_time TEXT NOT NULL,
          observed_at TEXT NOT NULL,
          time_zone_assumption TEXT NOT NULL,
          raw_value_present INTEGER NOT NULL CHECK(raw_value_present IN (0, 1)),
          raw_value TEXT,
          raw_flag_present INTEGER NOT NULL CHECK(raw_flag_present IN (0, 1)),
          raw_flag TEXT,
          normalized_value REAL,
          quality TEXT NOT NULL,
          quality_reason TEXT NOT NULL,
          received_at TEXT NOT NULL,
          content_digest TEXT NOT NULL,
          adapter_version TEXT NOT NULL,
          PRIMARY KEY(logical_id, revision),
          FOREIGN KEY(logical_id) REFERENCES observation_heads(logical_id)
            DEFERRABLE INITIALLY DEFERRED
        );
        CREATE INDEX observation_query_idx
          ON observation_revisions(region_id, observed_at, pollutant, logical_id, revision);
        PRAGMA user_version = 1;
      `);
    });
  }
}

function rowToObservation(row: SqlRow): StoredObservation {
  return {
    logicalId: String(row.logical_id),
    revision: Number(row.revision),
    sourceId: String(row.source_id),
    stationId: String(row.station_id),
    stationName: String(row.station_name),
    stationNameOrigin: String(row.station_name_origin) as StoredObservation['stationNameOrigin'],
    regionId: String(row.region_id),
    pollutant: String(row.pollutant) as StoredObservation['pollutant'],
    rawTime: String(row.raw_time),
    observedAt: String(row.observed_at),
    timeZoneAssumption: String(row.time_zone_assumption),
    rawValuePresent: Number(row.raw_value_present) === 1,
    rawValue: row.raw_value === null ? null : String(row.raw_value),
    rawFlagPresent: Number(row.raw_flag_present) === 1,
    rawFlag: row.raw_flag === null ? null : String(row.raw_flag),
    value: row.normalized_value === null ? null : Number(row.normalized_value),
    quality: String(row.quality) as StoredObservation['quality'],
    qualityReason: String(row.quality_reason),
    receivedAt: String(row.received_at),
    lastReceivedAt: String(row.last_received_at),
    seenCount: Number(row.seen_count),
    contentDigest: String(row.content_digest),
    adapterVersion: String(row.adapter_version),
    unit: UNIT,
    environment: 'outdoor',
    semanticValidation: 'pending',
    exposureEligible: false,
    intervalStart: null,
    intervalEnd: null,
  };
}
