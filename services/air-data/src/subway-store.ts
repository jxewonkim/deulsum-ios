import { randomUUID } from 'node:crypto';
import { mkdirSync } from 'node:fs';
import { dirname } from 'node:path';
import { DatabaseSync, type SQLInputValue } from 'node:sqlite';

import { AirDataError } from './errors.ts';
import {
  SUBWAY_SOURCE_ID,
  type NormalizedSubwayObservation,
  type StoredSubwayObservation,
  type SubwayCollectionStatus,
  type SubwayObservationQueryResult,
  type SubwayPointIdentity,
} from './subway-domain.ts';
import { canonicalUtc, utcDay } from './time.ts';

const SUBWAY_SCHEMA_VERSION = 1;
const SUBWAY_APPLICATION_ID = 0x44534D53;
const COOLDOWN_MILLISECONDS = 15 * 60 * 1_000;
const DAILY_REQUEST_TOKEN_LIMIT = 384;
const TOKENS_PER_COLLECTION = 4;

type SqlRow = Record<string, unknown>;

export interface ReservedSubwayCollection {
  attemptId: string;
  startedAt: string;
  rawHour: string;
  reservedRequestTokens: number;
}

export interface SubwayObservationReader {
  identity(): SubwayPointIdentity | null;
  query(regionId: string, fromRaw: string, toRaw: string, limit: number): SubwayObservationQueryResult;
}

export class SubwayObservationStore implements SubwayObservationReader {
  readonly databasePath: string;
  private readonly database: DatabaseSync;

  constructor(databasePath: string) {
    this.databasePath = databasePath;
    if (databasePath !== ':memory:') mkdirSync(dirname(databasePath), { recursive: true });
    try {
      this.database = new DatabaseSync(databasePath);
      this.database.exec('PRAGMA busy_timeout = 5000; PRAGMA foreign_keys = ON;');
      this.configureSchema();
      this.database.exec('PRAGMA journal_mode = WAL;');
    } catch (error) {
      try { this.database?.close(); } catch { /* preserve the fixed open error */ }
      if (error instanceof AirDataError) throw error;
      throw new AirDataError('subway_database_unavailable');
    }
  }

  close(): void {
    this.database.close();
  }

  pinConfiguration(identity: SubwayPointIdentity): void {
    this.transaction(() => this.pinOrMatchConfiguration(identity));
  }

  reserveCollection(
    identity: SubwayPointIdentity,
    rawHour: string,
    startedAt: Date,
    attemptId = randomUUID(),
  ): ReservedSubwayCollection {
    const startedAtIso = canonicalUtc(startedAt);
    this.transaction(() => {
      this.pinOrMatchConfiguration(identity);
      const latest = this.database.prepare(
        'SELECT started_at FROM collection_attempts ORDER BY started_at DESC, id DESC LIMIT 1',
      ).get() as SqlRow | undefined;
      if (latest) {
        const elapsed = startedAt.getTime() - Date.parse(String(latest.started_at));
        if (elapsed < COOLDOWN_MILLISECONDS) throw new AirDataError('subway_collection_cooldown');
      }

      const day = utcDay(startedAt);
      const ledger = this.database.prepare(
        'SELECT reserved_tokens FROM request_budget WHERE utc_day = ?',
      ).get(day) as SqlRow | undefined;
      const current = ledger ? Number(ledger.reserved_tokens) : 0;
      if (current + TOKENS_PER_COLLECTION > DAILY_REQUEST_TOKEN_LIMIT) {
        throw new AirDataError('subway_daily_request_budget_exhausted');
      }
      this.database.prepare(`
        INSERT INTO request_budget(utc_day, reserved_tokens)
        VALUES (?, ?)
        ON CONFLICT(utc_day) DO UPDATE SET reserved_tokens = excluded.reserved_tokens
      `).run(day, current + TOKENS_PER_COLLECTION);
      this.database.prepare(`
        INSERT INTO collection_attempts(
          id, raw_hour, started_at, status, error_code,
          raw_row_count, selected_row_count, normalized_count, reserved_request_tokens
        ) VALUES (?, ?, ?, 'started', NULL, 0, 0, 0, ?)
      `).run(attemptId, rawHour, startedAtIso, TOKENS_PER_COLLECTION);
    });
    return { attemptId, startedAt: startedAtIso, rawHour, reservedRequestTokens: TOKENS_PER_COLLECTION };
  }

  failCollection(attemptId: string, finishedAt: Date, code: string): void {
    const result = this.database.prepare(`
      UPDATE collection_attempts
      SET finished_at = ?, status = 'failed', error_code = ?
      WHERE id = ? AND status = 'started'
    `).run(canonicalUtc(finishedAt), code, attemptId);
    if (Number(result.changes) !== 1) throw new AirDataError('subway_database_unavailable');
  }

  completeEmpty(attemptId: string, finishedAt: Date): void {
    this.transaction(() => {
      this.assertCurrentAttempt(attemptId);
      const result = this.database.prepare(`
        UPDATE collection_attempts
        SET finished_at = ?, status = 'empty', error_code = NULL,
            raw_row_count = 0, selected_row_count = 0, normalized_count = 0
        WHERE id = ? AND status = 'started'
      `).run(canonicalUtc(finishedAt), attemptId);
      if (Number(result.changes) !== 1) throw new AirDataError('subway_database_unavailable');
    });
  }

  commitCollection(
    attemptId: string,
    finishedAt: Date,
    rawRowCount: number,
    selectedRowCount: number,
    observations: NormalizedSubwayObservation[],
  ): { insertedRevisions: number; exactDuplicates: number; batchDuplicates: number } {
    const unique = new Map<string, NormalizedSubwayObservation>();
    let batchDuplicates = 0;
    for (const observation of observations) {
      const existing = unique.get(observation.logicalId);
      if (existing && existing.contentDigest !== observation.contentDigest) {
        throw new AirDataError('batch_conflict');
      }
      if (existing) {
        batchDuplicates += 1;
      } else {
        unique.set(observation.logicalId, observation);
      }
    }

    let insertedRevisions = 0;
    let exactDuplicates = 0;
    this.transaction(() => {
      this.assertCurrentAttempt(attemptId);
      const identity = this.configuredIdentity();
      if (!identity) throw new AirDataError('subway_configuration_mismatch');

      for (const observation of unique.values()) {
        if (observation.pointId !== identity.pointId || observation.regionId !== identity.regionId) {
          throw new AirDataError('subway_configuration_mismatch');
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
            raw_row_count = ?, selected_row_count = ?, normalized_count = ?
        WHERE id = ? AND status = 'started'
      `).run(canonicalUtc(finishedAt), rawRowCount, selectedRowCount, unique.size, attemptId);
      if (Number(result.changes) !== 1) throw new AirDataError('subway_database_unavailable');
    });
    return { insertedRevisions, exactDuplicates, batchDuplicates };
  }

  identity(): SubwayPointIdentity | null {
    return this.configuredIdentity();
  }

  query(regionId: string, fromRaw: string, toRaw: string, limit: number): SubwayObservationQueryResult {
    const identity = this.identity();
    if (!identity) throw new AirDataError('subway_collection_not_configured');
    if (identity.regionId !== regionId) throw new AirDataError('region_not_found');
    const rows = this.database.prepare(`
      SELECT r.*, h.last_received_at, h.seen_count
      FROM observation_heads h
      JOIN observation_revisions r
        ON r.logical_id = h.logical_id AND r.revision = h.current_revision
      WHERE r.region_id = ? AND r.raw_time >= ? AND r.raw_time < ?
      ORDER BY r.raw_time ASC, r.logical_id ASC
      LIMIT ?
    `).all(regionId, fromRaw, toRaw, limit + 1) as SqlRow[];
    if (rows.length > limit) throw new AirDataError('result_limit_exceeded');
    return {
      identity,
      items: rows.map(rowToSubwayObservation),
      collection: this.collectionStatus(),
    };
  }

  collectionStatus(): SubwayCollectionStatus {
    const latest = this.database.prepare(`
      SELECT raw_hour, started_at, status, error_code
      FROM collection_attempts ORDER BY started_at DESC, id DESC LIMIT 1
    `).get() as SqlRow | undefined;
    const completed = this.database.prepare(`
      SELECT finished_at FROM collection_attempts
      WHERE finished_at IS NOT NULL ORDER BY finished_at DESC, id DESC LIMIT 1
    `).get() as SqlRow | undefined;
    const success = this.database.prepare(`
      SELECT finished_at FROM collection_attempts
      WHERE status = 'succeeded' ORDER BY finished_at DESC, id DESC LIMIT 1
    `).get() as SqlRow | undefined;
    return {
      lastAttemptAt: latest ? String(latest.started_at) : null,
      lastCompletedAt: completed ? String(completed.finished_at) : null,
      lastSuccessAt: success ? String(success.finished_at) : null,
      lastStatus: latest
        ? String(latest.status) as SubwayCollectionStatus['lastStatus']
        : 'never',
      lastErrorCode: latest?.error_code === null || latest?.error_code === undefined
        ? null
        : String(latest.error_code),
      rawHour: latest ? String(latest.raw_hour) : null,
    };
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

  private assertCurrentAttempt(attemptId: string): void {
    const attempt = this.database.prepare(
      "SELECT status FROM collection_attempts WHERE id = ?",
    ).get(attemptId) as SqlRow | undefined;
    if (!attempt || attempt.status !== 'started') {
      throw new AirDataError('subway_database_unavailable');
    }
    const latest = this.database.prepare(`
      SELECT id FROM collection_attempts ORDER BY started_at DESC, id DESC LIMIT 1
    `).get() as SqlRow | undefined;
    if (!latest || latest.id !== attemptId) {
      throw new AirDataError('subway_stale_collection_attempt');
    }
  }

  private insertRevision(observation: NormalizedSubwayObservation, revision: number): void {
    const values: SQLInputValue[] = [
      observation.logicalId,
      revision,
      observation.sourceId,
      observation.adapterVersion,
      observation.pointId,
      observation.regionId,
      observation.rawTime,
      observation.rawValuePresent ? 1 : 0,
      observation.rawValueType,
      observation.rawValue,
      observation.rawStatusPresent ? 1 : 0,
      observation.rawStatus,
      observation.numericValue,
      observation.quality,
      observation.qualityReason,
      observation.receivedAt,
      observation.contentDigest,
    ];
    this.database.prepare(`
      INSERT INTO observation_revisions(
        logical_id, revision, source_id, adapter_version, point_id, region_id, raw_time,
        raw_value_present, raw_value_type, raw_value, raw_status_present, raw_status,
        numeric_value, quality, quality_reason, received_at, content_digest
      ) VALUES (${values.map(() => '?').join(', ')})
    `).run(...values);
  }

  private configuredIdentity(): SubwayPointIdentity | null {
    const row = this.database.prepare(`
      SELECT location_name, line_name, branch_name, operator_name, point_id, region_id
      FROM collection_configuration WHERE singleton = 1
    `).get() as SqlRow | undefined;
    return row ? {
      locationName: String(row.location_name),
      lineName: String(row.line_name),
      branchName: String(row.branch_name),
      operatorName: String(row.operator_name),
      pointId: String(row.point_id),
      regionId: String(row.region_id),
    } : null;
  }

  private pinOrMatchConfiguration(identity: SubwayPointIdentity): void {
    const pinned = this.configuredIdentity();
    if (!pinned) {
      this.database.prepare(`
        INSERT INTO collection_configuration(
          singleton, location_name, line_name, branch_name, operator_name, point_id, region_id
        ) VALUES (1, ?, ?, ?, ?, ?, ?)
      `).run(
        identity.locationName,
        identity.lineName,
        identity.branchName,
        identity.operatorName,
        identity.pointId,
        identity.regionId,
      );
      return;
    }
    if (
      pinned.locationName !== identity.locationName
      || pinned.lineName !== identity.lineName
      || pinned.branchName !== identity.branchName
      || pinned.operatorName !== identity.operatorName
      || pinned.pointId !== identity.pointId
      || pinned.regionId !== identity.regionId
    ) {
      throw new AirDataError('subway_configuration_mismatch');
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
      const applicationRow = this.database.prepare('PRAGMA application_id').get() as SqlRow;
      const versionRow = this.database.prepare('PRAGMA user_version').get() as SqlRow;
      const applicationId = Number(applicationRow.application_id);
      const version = Number(versionRow.user_version);
      if (applicationId === SUBWAY_APPLICATION_ID && version === SUBWAY_SCHEMA_VERSION) {
        const marker = this.database.prepare(`
          SELECT source_id FROM subway_database_marker WHERE singleton = 1
        `).get() as SqlRow | undefined;
        if (!marker || marker.source_id !== SUBWAY_SOURCE_ID) {
          throw new AirDataError('unknown_subway_database_schema');
        }
        return;
      }
      if (applicationId !== 0 || version !== 0) {
        throw new AirDataError('unknown_subway_database_schema');
      }
      const existing = this.database.prepare(`
        SELECT COUNT(*) AS count FROM sqlite_master
        WHERE type IN ('table', 'index', 'view', 'trigger') AND name NOT LIKE 'sqlite_%'
      `).get() as SqlRow;
      if (Number(existing.count) !== 0) {
        throw new AirDataError('unknown_subway_database_schema');
      }

      this.database.exec(`
        CREATE TABLE subway_database_marker(
          singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
          source_id TEXT NOT NULL
        );
        INSERT INTO subway_database_marker(singleton, source_id)
        VALUES (1, '${SUBWAY_SOURCE_ID}');
        CREATE TABLE collection_configuration(
          singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
          location_name TEXT NOT NULL,
          line_name TEXT NOT NULL,
          branch_name TEXT NOT NULL,
          operator_name TEXT NOT NULL,
          point_id TEXT NOT NULL,
          region_id TEXT NOT NULL
        );
        CREATE TABLE request_budget(
          utc_day TEXT PRIMARY KEY,
          reserved_tokens INTEGER NOT NULL CHECK(reserved_tokens >= 0)
        );
        CREATE TABLE collection_attempts(
          id TEXT PRIMARY KEY,
          raw_hour TEXT NOT NULL,
          started_at TEXT NOT NULL,
          finished_at TEXT,
          status TEXT NOT NULL CHECK(status IN ('started','succeeded','empty','failed')),
          error_code TEXT,
          raw_row_count INTEGER NOT NULL,
          selected_row_count INTEGER NOT NULL,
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
          adapter_version TEXT NOT NULL,
          point_id TEXT NOT NULL,
          region_id TEXT NOT NULL,
          raw_time TEXT NOT NULL,
          raw_value_present INTEGER NOT NULL CHECK(raw_value_present IN (0, 1)),
          raw_value_type TEXT NOT NULL CHECK(raw_value_type IN ('missing','null','number','string')),
          raw_value TEXT,
          raw_status_present INTEGER NOT NULL CHECK(raw_status_present IN (0, 1)),
          raw_status TEXT,
          numeric_value REAL,
          quality TEXT NOT NULL CHECK(quality IN ('numeric_unverified','missing','invalid_type','invalid_value')),
          quality_reason TEXT NOT NULL,
          received_at TEXT NOT NULL,
          content_digest TEXT NOT NULL,
          PRIMARY KEY(logical_id, revision),
          FOREIGN KEY(logical_id) REFERENCES observation_heads(logical_id)
            DEFERRABLE INITIALLY DEFERRED
        );
        CREATE INDEX observation_query_idx
          ON observation_revisions(region_id, raw_time, logical_id, revision);
        PRAGMA application_id = ${SUBWAY_APPLICATION_ID};
        PRAGMA user_version = ${SUBWAY_SCHEMA_VERSION};
      `);
    });
  }
}

function rowToSubwayObservation(row: SqlRow): StoredSubwayObservation {
  return {
    logicalId: String(row.logical_id),
    revision: Number(row.revision),
    sourceId: String(row.source_id) as StoredSubwayObservation['sourceId'],
    adapterVersion: String(row.adapter_version) as StoredSubwayObservation['adapterVersion'],
    pointId: String(row.point_id),
    regionId: String(row.region_id),
    rawTime: String(row.raw_time),
    rawValuePresent: Number(row.raw_value_present) === 1,
    rawValueType: String(row.raw_value_type) as StoredSubwayObservation['rawValueType'],
    rawValue: row.raw_value === null ? null : String(row.raw_value),
    rawStatusPresent: Number(row.raw_status_present) === 1,
    rawStatus: row.raw_status === null ? null : String(row.raw_status),
    numericValue: row.numeric_value === null ? null : Number(row.numeric_value),
    quality: String(row.quality) as StoredSubwayObservation['quality'],
    qualityReason: String(row.quality_reason),
    receivedAt: String(row.received_at),
    lastReceivedAt: String(row.last_received_at),
    seenCount: Number(row.seen_count),
    contentDigest: String(row.content_digest),
    environment: 'subway_platform',
    pollutant: 'pm25',
    observedAt: null,
    timeZone: null,
    unit: null,
    unitStatus: 'pending',
    statusValidation: 'pending',
    semanticValidation: 'pending',
    exposureEligible: false,
    intervalStart: null,
    intervalEnd: null,
  };
}
