import { SubwayClient } from './subway-client.ts';
import { runAndClose } from './cli-result.ts';
import { collectSubwayOnce } from './subway-collector.ts';
import { createRuntimeConfig } from './config.ts';
import { AirDataError } from './errors.ts';
import { SubwayObservationStore } from './subway-store.ts';
import { parseSubwayRawHourInput } from './subway-time.ts';

function parseArguments(arguments_: string[]): string {
  if (arguments_.length !== 2 || arguments_[0] !== '--raw-hour') {
    throw new AirDataError('invalid_configuration');
  }
  return parseSubwayRawHourInput(arguments_[1]);
}

let store: SubwayObservationStore | null = null;
const outcome = await runAndClose(async () => {
  const rawHour = parseArguments(process.argv.slice(2));
  const config = createRuntimeConfig();
  store = new SubwayObservationStore(config.subway.databasePath);
  return collectSubwayOnce(
    config.subway,
    store,
    new SubwayClient(),
    rawHour,
  );
}, () => store?.close(), 'subway_database_unavailable');

if (!outcome.ok) {
  console.error(JSON.stringify({ status: 'failed', code: outcome.code }));
  process.exitCode = 1;
} else {
  console.info(JSON.stringify({ status: outcome.value.outcome, ...outcome.value }));
}
