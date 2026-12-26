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
runtime.registerMethod('slowAbortable', (params, context) => {
  const label = params && params.label ? params.label : null;
  runtime.emit('handlerStarted', { label }).catch((error) => {
    process.stderr.write(`handler-started-failed: ${error.message}\n`);
  });
  return new Promise((resolve, reject) => {
    const timer = setTimeout(
      () => resolve('late-js-result'),
      params && params.ms ? params.ms : 5000
    );
    context.signal.addEventListener(
      'abort',
      () => {
        clearTimeout(timer);
        const reason = context.signal.reason;
        runtime
          .emit('handlerAborted', {
            label,
            aborted: context.signal.aborted,
            code:
              reason && typeof reason.code === 'string' ? reason.code : null,
          })
          .catch((error) => {
            process.stderr.write(`handler-aborted-failed: ${error.message}\n`);
          });
        reject(reason || new Error('aborted'));
      },
      { once: true }
    );
  });
});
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

async function exerciseHostCancellation() {
  const controller = new AbortController();
  const pending = runtime.call(
    'host.slowAbortable',
    { label: 'from-js' },
    { signal: controller.signal }
  );
  setTimeout(() => controller.abort('js navigated'), 25);
  let outcome;
  try {
    const result = await pending;
    outcome = { ok: true, result };
  } catch (error) {
    outcome = {
      ok: false,
      code: error && typeof error.code === 'string' ? error.code : null,
    };
  }
  await runtime.emit('hostCancelDone', outcome);
}

const ready = runtime.start().then(
  async (session) => {
    const greeting = await runtime.call('host.greet', { name: 'webview' });
    await runtime.emit('greeted', {
      greeting,
      protocol: session.protocol,
      host: session.host,
      capabilities: session.hostCapabilities,
    });
    await exerciseHostCancellation();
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
