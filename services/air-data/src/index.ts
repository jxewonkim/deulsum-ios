import { createAirDataServer } from './app.ts';
import { createRuntimeConfig } from './config.ts';
import { AirDataError, errorCode } from './errors.ts';
import { ObservationStore } from './observation-store.ts';
import { SubwayObservationStore } from './subway-store.ts';

let store: ObservationStore | null = null;
let subwayStore: SubwayObservationStore | null = null;
try {
  const config = createRuntimeConfig();
  try {
    store = new ObservationStore(config.databasePath);
  } catch {
    try { store?.close(); } catch { /* keep the source unavailable */ }
    store = null;
  }
  if (store && config.identity) {
    try {
      store.pinConfiguration(config.identity);
    } catch (error) {
      if (!(error instanceof AirDataError && error.code === 'configuration_mismatch')) {
        try { store.close(); } catch { /* keep the source unavailable */ }
        store = null;
      }
    }
  }
  try {
    subwayStore = new SubwayObservationStore(config.subway.databasePath);
  } catch {
    try { subwayStore?.close(); } catch { /* keep the source unavailable */ }
    subwayStore = null;
  }
  if (subwayStore && config.subway.identity) {
    try {
      subwayStore.pinConfiguration(config.subway.identity);
    } catch (error) {
      if (!(error instanceof AirDataError && error.code === 'subway_configuration_mismatch')) {
        try { subwayStore.close(); } catch { /* keep the source unavailable */ }
        subwayStore = null;
      }
    }
  }
  const server = createAirDataServer(config, store, subwayStore);
  const closeStores = () => {
    try { store?.close(); } catch { /* allow the other store to close */ }
    try { subwayStore?.close(); } catch { /* process is already shutting down */ }
    store = null;
    subwayStore = null;
  };
  server.once('close', closeStores);
  server.once('error', () => {
    closeStores();
    console.error(JSON.stringify({ status: 'failed', code: 'server_listen_failed' }));
    process.exitCode = 1;
  });
  server.listen(config.port, config.host, () => {
    console.info(`air-data listening on http://${config.host}:${config.port}`);
  });
} catch (error) {
  console.error(JSON.stringify({ status: 'failed', code: errorCode(error) }));
  process.exitCode = 1;
  try { store?.close(); } catch { /* preserve the fixed startup error */ }
  try { subwayStore?.close(); } catch { /* preserve the fixed startup error */ }
}
