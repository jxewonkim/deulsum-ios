import { AirKoreaClient } from './airkorea-client.ts';
import { runAndClose } from './cli-result.ts';
import { collectOnce } from './collector.ts';
import { createRuntimeConfig } from './config.ts';
import { ObservationStore } from './observation-store.ts';

let store: ObservationStore | null = null;
const outcome = await runAndClose(async () => {
  const config = createRuntimeConfig();
  store = new ObservationStore(config.databasePath);
  return collectOnce(config, store, new AirKoreaClient());
}, () => store?.close(), 'database_unavailable');

if (!outcome.ok) {
  console.error(JSON.stringify({ status: 'failed', code: outcome.code }));
  process.exitCode = 1;
} else {
  console.info(JSON.stringify({ status: 'succeeded', ...outcome.value }));
}
