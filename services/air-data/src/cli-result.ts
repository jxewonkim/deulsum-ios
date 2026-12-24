import { errorCode, type AirDataErrorCode } from './errors.ts';

export type CliResult<T> =
  | { ok: true; value: T }
  | { ok: false; code: AirDataErrorCode };

export async function runAndClose<T>(
  operation: () => Promise<T>,
  close: () => void,
  closeFailureCode: AirDataErrorCode,
): Promise<CliResult<T>> {
  let value: T | undefined;
  let failureCode: AirDataErrorCode | null = null;
  try {
    value = await operation();
  } catch (error) {
    failureCode = errorCode(error);
  }
  try {
    close();
  } catch {
    failureCode = closeFailureCode;
  }
  return failureCode === null
    ? { ok: true, value: value as T }
    : { ok: false, code: failureCode };
}
