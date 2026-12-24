export type AirDataErrorCode =
  | 'collection_not_configured'
  | 'invalid_configuration'
  | 'configuration_mismatch'
  | 'database_unavailable'
  | 'unknown_database_schema'
  | 'collection_cooldown'
  | 'stale_collection_attempt'
  | 'daily_request_budget_exhausted'
  | 'upstream_timeout'
  | 'upstream_network_error'
  | 'upstream_server_error'
  | 'upstream_rate_limited'
  | 'upstream_authentication_failed'
  | 'upstream_service_error'
  | 'upstream_redirect_rejected'
  | 'upstream_response_too_large'
  | 'upstream_schema_error'
  | 'batch_conflict'
  | 'invalid_query'
  | 'region_not_found'
  | 'result_limit_exceeded'
  | 'subway_collection_not_configured'
  | 'subway_configuration_mismatch'
  | 'subway_database_unavailable'
  | 'unknown_subway_database_schema'
  | 'subway_collection_cooldown'
  | 'subway_stale_collection_attempt'
  | 'subway_daily_request_budget_exhausted'
  | 'configured_point_not_found';

export class AirDataError extends Error {
  readonly code: AirDataErrorCode;
  readonly retryable: boolean;

  constructor(code: AirDataErrorCode, retryable = false) {
    super(code);
    this.name = 'AirDataError';
    this.code = code;
    this.retryable = retryable;
  }
}

export function errorCode(error: unknown): AirDataErrorCode {
  return error instanceof AirDataError ? error.code : 'database_unavailable';
}
