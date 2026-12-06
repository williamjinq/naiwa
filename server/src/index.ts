import { serve } from '@hono/node-server';
import { createApp } from './app.js';
import { AgentStore, getServerLLMDefaults } from './db.js';
import { CloudEventBus } from './events.js';
import { CloudRoutineScheduler } from './scheduler.js';

const port = Number(process.env.PORT || 8787);
const hostname = process.env.HOST || '0.0.0.0';

const store = new AgentStore();
const bus = new CloudEventBus();
const scheduler = new CloudRoutineScheduler(store, bus);
const app = createApp({ store, bus, scheduler });

scheduler.start();

const defaults = getServerLLMDefaults();

const server = serve(
  {
    fetch: app.fetch,
    port,
    hostname,
  },
  (info) => {
    console.log(`🐸 Naiwa Cloud Agent awake at http://${info.address}:${info.port}`);
    console.log(
      defaults.provider === 'demo'
        ? '🌿 Cloud LLM default: Demo Frog mode (set LLM_API_KEY + LLM_PROVIDER for live cloud brain)'
        : `✨ Cloud LLM default: ${defaults.provider} (${defaults.model})`,
    );
  },
);

function shutdown() {
  scheduler.stop();
  store.close();
  server.close();
  process.exit(0);
}

process.on('SIGINT', shutdown);
process.on('SIGTERM', shutdown);
