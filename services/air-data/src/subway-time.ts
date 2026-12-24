import { AirDataError } from './errors.ts';

const RAW_HOUR_PATTERN = /^(\d{4})(\d{2})(\d{2})(\d{2})$/;

function calendarHour(rawHour: string, errorCode: 'invalid_configuration' | 'invalid_query' | 'upstream_schema_error'): number {
  const match = RAW_HOUR_PATTERN.exec(rawHour);
  if (!match) throw new AirDataError(errorCode);
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = Number(match[4]);
  if (year < 1 || year > 9_999 || month < 1 || month > 12 || hour < 0 || hour > 23) {
    throw new AirDataError(errorCode);
  }

  const date = new Date(0);
  date.setUTCFullYear(year, month - 1, day);
  date.setUTCHours(hour, 0, 0, 0);
  if (
    date.getUTCFullYear() !== year
    || date.getUTCMonth() !== month - 1
    || date.getUTCDate() !== day
    || date.getUTCHours() !== hour
  ) {
    throw new AirDataError(errorCode);
  }
  return date.getTime();
}

export function parseSubwayRawHourInput(rawHour: string): string {
  calendarHour(rawHour, 'invalid_configuration');
  return rawHour;
}

export function parseSubwayRawHourQuery(rawHour: string): string {
  calendarHour(rawHour, 'invalid_query');
  return rawHour;
}

export function parseSubwayRawHourUpstream(rawHour: string): string {
  calendarHour(rawHour, 'upstream_schema_error');
  return rawHour;
}

export function rawHourDistance(fromRaw: string, toRaw: string): number {
  return (calendarHour(toRaw, 'invalid_query') - calendarHour(fromRaw, 'invalid_query')) / 3_600_000;
}
