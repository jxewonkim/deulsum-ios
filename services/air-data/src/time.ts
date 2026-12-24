import { AirDataError } from './errors.ts';

const UTC_ISO_PATTERN = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,3}))?Z$/;
const AIRKOREA_PATTERN = /^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$/;

function validUtcParts(
  year: number,
  month: number,
  day: number,
  hour: number,
  minute: number,
  second: number,
  millisecond: number,
): boolean {
  const date = new Date(Date.UTC(year, month - 1, day, hour, minute, second, millisecond));
  return date.getUTCFullYear() === year
    && date.getUTCMonth() === month - 1
    && date.getUTCDate() === day
    && date.getUTCHours() === hour
    && date.getUTCMinutes() === minute
    && date.getUTCSeconds() === second
    && date.getUTCMilliseconds() === millisecond;
}

export function parseStrictUtcIso(value: string): Date {
  const match = UTC_ISO_PATTERN.exec(value);
  if (!match) throw new AirDataError('invalid_query');
  const [, y, mo, d, h, mi, s, fraction] = match;
  const millisecond = Number((fraction ?? '').padEnd(3, '0'));
  const parts = [y, mo, d, h, mi, s].map(Number);
  if (!validUtcParts(parts[0], parts[1], parts[2], parts[3], parts[4], parts[5], millisecond)) {
    throw new AirDataError('invalid_query');
  }
  return new Date(Date.UTC(parts[0], parts[1] - 1, parts[2], parts[3], parts[4], parts[5], millisecond));
}

export function parseAirKoreaTime(rawTime: string): string {
  const match = AIRKOREA_PATTERN.exec(rawTime);
  if (!match) throw new AirDataError('upstream_schema_error');
  const [, y, mo, d, h, mi] = match;
  const year = Number(y);
  const month = Number(mo);
  const day = Number(d);
  const hour = Number(h);
  const minute = Number(mi);
  if (!validUtcParts(year, month, day, hour === 24 ? 0 : hour, minute, 0, 0)) {
    throw new AirDataError('upstream_schema_error');
  }
  if (hour > 24 || (hour === 24 && minute !== 0)) {
    throw new AirDataError('upstream_schema_error');
  }
  const localAsUtc = Date.UTC(year, month - 1, day, hour === 24 ? 24 : hour, minute);
  return new Date(localAsUtc - 9 * 60 * 60 * 1_000).toISOString();
}

export function canonicalUtc(value: Date): string {
  if (!Number.isFinite(value.getTime())) throw new AirDataError('invalid_configuration');
  return value.toISOString();
}

export function utcDay(value: Date): string {
  return canonicalUtc(value).slice(0, 10);
}
