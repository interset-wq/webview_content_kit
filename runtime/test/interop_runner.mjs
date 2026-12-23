import { createRequire } from 'node:module';
import readline from 'node:readline';

const require = createRequire(import.meta.url);
const Kit = require('../webview-content-kit.js');

const runtime = Kit.createRuntime({
  name: 'interop-js/0.1.0',
  capabilities: ['events', 'interop'],
  defaultTimeoutMs: 2000,
  send(raw) {
    process.stdout.write(`${raw}\n`);
  },
  onProtocolError(error) {
    process.stderr.write(`protocol-error: ${error.message}\n`);
  },
});

let lastPing = null;

runtime.registerMethod('echo', (params) => params);
runtime.registerMethod('add', (params) => params.a + params.b);
runtime.registerMethod('fail', () => {
  throw new Kit.BridgeError('teapot', 'short and stout', { status: 418 });
});
runtime.registerMethod(
  'slow',
  (params) =>
    new Promise((resolve) => {
      setTimeout(() => resolve('late'), params && params.ms ? params.ms : 0);
    })
);
runtime.registerMethod('triggerEvent', async (params) => {
  await runtime.emit('progress', {
    value: 1,
    label: params && params.label ? params.label : null,
  });
  return true;
});
runtime.registerMethod('getPing', () => lastPing);
runtime.on('ping', (data) => {
  lastPing = data;
  runtime.emit('pong', data).catch((error) => {
    process.stderr.write(`pong-failed: ${error.message}\n`);
  });
});

const ready = runtime.start().then(
  async (session) => {
    const greeting = await runtime.call('host.greet', { name: 'pullread' });
    await runtime.emit('greeted', {
      greeting,
      protocol: session.protocol,
      host: session.host,
    });
  },
  (error) => {
    process.stderr.write(`handshake-failed: ${error.message}\n`);
  }
);
void ready;

const lines = readline.createInterface({
  input: process.stdin,
  crlfDelay: Infinity,
});
lines.on('line', (line) => {
  if (!line.trim()) return;
  runtime.handleMessage(line);
});
lines.on('close', () => {
  runtime.dispose();
  process.exit(0);
});
