import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import test from 'node:test';

const require = createRequire(import.meta.url);
const Kit = require('../webview-content-kit.js');

function flush() {
  return new Promise((resolve) => setImmediate(resolve));
}

function createFakeRuntime(overrides = {}) {
  const sent = [];
  const errors = [];
  const runtime = Kit.createRuntime({
    name: 'test-runtime',
    capabilities: ['events'],
    send(message) {
      sent.push(message);
    },
    onProtocolError(error) {
      errors.push(error);
    },
    ...overrides,
  });
  return { runtime, sent, errors };
}

function sentMaps(sent) {
  return sent.map((raw) => JSON.parse(raw));
}

async function handshake(runtime, sent, hostCapabilities = ['host-cap']) {
  const ready = runtime.start();
  assert.equal(sentMaps(sent)[0].kind, 'hello');
  runtime.handleMessage(
    JSON.stringify({
      kind: 'welcome',
      v: 1,
      protocol: 1,
      host: 'test-host',
      capabilities: hostCapabilities,
    })
  );
  return ready;
}

test('exports protocol metadata', () => {
  assert.equal(Kit.VERSION, '0.4.1');
  assert.equal(Kit.PROTOCOL_VERSION, 1);
  assert.equal(Kit.PROTOCOL_MIN, 1);
  assert.equal(Kit.PROTOCOL_MAX, 1);
  assert.equal(Kit.DEFAULT_CHANNEL, 'WebViewContentKit');
  assert.equal(Kit.CANCEL_CAPABILITY, 'cancel');
  assert.equal(typeof Kit.createRuntime, 'function');
  assert.equal(typeof Kit.attach, 'function');
  assert.equal(typeof Kit.BridgeError, 'function');
});

test('createRuntime validates options', () => {
  assert.throws(() => Kit.createRuntime({}), /send/);
  assert.throws(
    () => Kit.createRuntime({ send() {}, protocolMin: 2, protocolMax: 1 }),
    /protocolMin/
  );
});

test('handshake resolves ready and sends hello', async () => {
  const { runtime, sent } = createFakeRuntime();
  const readyPromise = runtime.ready;
  const started = runtime.start();
  assert.equal(started, readyPromise);
  assert.equal(runtime.isReady, false);
  assert.equal(runtime.protocol, null);
  const hello = sentMaps(sent)[0];
  assert.deepEqual(hello, {
    kind: 'hello',
    runtime: 'test-runtime',
    protocolMin: 1,
    protocolMax: 1,
    capabilities: ['events', 'cancel'],
  });

  runtime.handleMessage(
    JSON.stringify({
      kind: 'welcome',
      v: 1,
      protocol: 1,
      host: 'host/1.0',
      capabilities: ['host-cap'],
    })
  );
  const session = await readyPromise;
  assert.equal(session.protocol, 1);
  assert.equal(session.runtime, 'test-runtime');
  assert.equal(session.host, 'host/1.0');
  assert.deepEqual(session.hostCapabilities, ['host-cap']);
  assert.equal(runtime.protocol, 1);
  assert.equal(runtime.isReady, true);
  assert.equal(runtime.start(), readyPromise);
});

test('rejects incompatible or malformed welcome messages', async () => {
  {
    const { runtime, errors } = createFakeRuntime();
    const ready = runtime.start();
    runtime.handleMessage(
      JSON.stringify({ kind: 'welcome', v: 2, protocol: 2 })
    );
    await assert.rejects(ready, (error) => {
      assert.equal(error.code, 'unsupported-protocol');
      return true;
    });
    assert.equal(runtime.isReady, false);
    assert.equal(errors[0].code, 'unsupported-protocol');
  }
  {
    const { runtime, errors } = createFakeRuntime();
    const ready = runtime.start();
    runtime.handleMessage(
      JSON.stringify({ kind: 'welcome', v: 1, protocol: 1 })
    );
    await ready;
    runtime.handleMessage(
      JSON.stringify({ kind: 'welcome', v: 1, protocol: 1 })
    );
    assert.equal(errors[0].code, 'protocol-error');
  }
  {
    const { runtime, errors } = createFakeRuntime();
    const ready = runtime.start();
    runtime.handleMessage(
      JSON.stringify({ kind: 'welcome', v: 1, protocol: 1, host: 'x' })
    );
    await ready;
    runtime.handleMessage(
      JSON.stringify({ kind: 'reject', reason: 'late', message: 'late' })
    );
    assert.equal(errors.at(-1).code, 'protocol-error');
  }
});

test('reports a host handshake rejection', async () => {
  const { runtime, errors } = createFakeRuntime();
  const ready = runtime.start();
  runtime.handleMessage(
    JSON.stringify({
      kind: 'reject',
      v: 1,
      reason: 'unsupported-protocol',
      message: 'no overlap',
    })
  );
  await assert.rejects(ready, (error) => {
    assert.ok(error instanceof Kit.BridgeError);
    assert.equal(error.code, 'unsupported-protocol');
    assert.equal(error.message, 'no overlap');
    return true;
  });
  assert.equal(runtime.isReady, false);
  assert.equal(errors[0].code, 'unsupported-protocol');
});

test('runtime call sends requests and resolves typed JSON results', async () => {
  const { runtime, sent } = createFakeRuntime();
  await handshake(runtime, sent);
  sent.length = 0;
  const promise = runtime.call('echo', { text: 'hello / world' });
  const request = sentMaps(sent)[0];
  assert.equal(request.kind, 'request');
  assert.equal(request.v, 1);
  assert.equal(request.method, 'echo');
  assert.deepEqual(request.params, { text: 'hello / world' });
  runtime.handleMessage(
    JSON.stringify({
      kind: 'response',
      v: 1,
      id: request.id,
      ok: true,
      result: { reply: 'ok' },
    })
  );
  assert.deepEqual(await promise, { reply: 'ok' });
});

test('runtime call maps remote errors and protocol errors', async () => {
  const { runtime, sent } = createFakeRuntime();
  await handshake(runtime, sent);
  sent.length = 0;

  const failing = runtime.call('fail');
  const failRequest = sentMaps(sent)[0];
  runtime.handleMessage(
    JSON.stringify({
      kind: 'response',
      v: 1,
      id: failRequest.id,
      ok: false,
      error: { code: 'teapot', message: 'short', data: 418 },
    })
  );
  await assert.rejects(failing, (error) => {
    assert.ok(error instanceof Kit.BridgeError);
    assert.equal(error.code, 'teapot');
    assert.equal(error.message, 'short');
    assert.equal(error.data, 418);
    return true;
  });

  const mismatched = runtime.call('echo');
  const mismatchRequest = sentMaps(sent)[1];
  runtime.handleMessage(
    JSON.stringify({
      kind: 'response',
      v: 99,
      id: mismatchRequest.id,
      ok: true,
      result: 1,
    })
  );
  await assert.rejects(mismatched, (error) => {
    assert.equal(error.code, 'protocol-error');
    return true;
  });

  const malformed = runtime.call('echo');
  const malformedRequest = sentMaps(sent)[2];
  runtime.handleMessage(
    JSON.stringify({
      kind: 'response',
      v: 1,
      id: malformedRequest.id,
      ok: false,
    })
  );
  await assert.rejects(malformed, (error) => {
    assert.equal(error.code, 'protocol-error');
    return true;
  });
});

test('runtime call times out, ignores late responses and validates state', async () => {
  const { runtime, sent } = createFakeRuntime();
  await assert.rejects(runtime.call('echo'), (error) => {
    assert.equal(error.code, 'not-ready');
    return true;
  });
  await assert.rejects(runtime.emit('event'), (error) => {
    assert.equal(error.code, 'not-ready');
    return true;
  });
  await handshake(runtime, sent);
  sent.length = 0;

  await assert.rejects(
    runtime.call('slow', null, { timeoutMs: 20 }),
    (error) => {
      assert.equal(error.code, 'timeout');
      return true;
    }
  );
  const late = sentMaps(sent)[0];
  runtime.handleMessage(
    JSON.stringify({
      kind: 'response',
      v: 1,
      id: late.id,
      ok: true,
      result: 'late',
    })
  );
  assert.equal(runtime.isReady, true);

  await assert.rejects(
    runtime.call('', null),
    (error) => {
      assert.equal(error.code, 'protocol-error');
      return true;
    }
  );
  await assert.rejects(
    runtime.call('bad', undefined, { timeoutMs: 0 }),
    (error) => {
      assert.equal(error.code, 'invalid-argument');
      return true;
    }
  );
  await assert.rejects(
    runtime.call('bad', { value: 1n }),
    (error) => {
      assert.equal(error.code, 'invalid-params');
      return true;
    }
  );
});

test('runtime call rejects on transport failure', async () => {
  let shouldFail = false;
  const { runtime, sent } = createFakeRuntime({
    send(message) {
      if (shouldFail) throw new Error('channel closed');
      sent.push(message);
    },
  });
  await handshake(runtime, sent);
  shouldFail = true;
  await assert.rejects(runtime.call('echo'), (error) => {
    assert.equal(error.code, 'transport-error');
    return true;
  });
});

test('runtime handles incoming requests and errors', async () => {
  const { runtime, sent, errors } = createFakeRuntime();
  await handshake(runtime, sent);
  sent.length = 0;

  runtime.registerMethod('add', async (params) => params.a + params.b);
  runtime.registerMethod('explode', () => {
    throw new Kit.BridgeError('custom', 'custom message', { detail: 1 });
  });
  runtime.registerMethod('crash', () => {
    throw new Error('boom');
  });
  runtime.registerMethod('badResult', () => 1n);

  // Before-ready request gets a structured error.
  const early = createFakeRuntime();
  early.runtime.start();
  early.runtime.handleMessage(
    JSON.stringify({
      kind: 'request',
      v: 1,
      id: 'early',
      method: 'add',
      params: { a: 1, b: 2 },
    })
  );
  await flush();
  const earlyResponse = sentMaps(early.sent).find(
    (message) => message.kind === 'response'
  );
  assert.equal(earlyResponse.ok, false);
  assert.equal(earlyResponse.error.code, 'not-ready');
  early.runtime.dispose();

  runtime.handleMessage(
    JSON.stringify({
      kind: 'request',
      v: 1,
      id: 'r1',
      method: 'add',
      params: { a: 2, b: 3 },
    })
  );
  await flush();
  assert.deepEqual(sentMaps(sent)[0], {
    kind: 'response',
    v: 1,
    id: 'r1',
    ok: true,
    result: 5,
  });

  const cases = [
    ['r2', 'explode', null, 'custom'],
    ['r3', 'crash', null, 'handler-error'],
    ['r4', 'missing', null, 'method-not-found'],
    ['r5', 'badResult', null, 'handler-error'],
  ];
  for (const [id, method, params, code] of cases) {
    runtime.handleMessage(
      JSON.stringify({
        kind: 'request',
        v: 1,
        id,
        method,
        params,
      })
    );
    await flush();
    const response = sentMaps(sent).at(-1);
    assert.equal(response.id, id);
    assert.equal(response.ok, false);
    assert.equal(response.error.code, code);
    if (id === 'r2') assert.deepEqual(response.error.data, { detail: 1 });
    if (id === 'r3') assert.match(response.error.message, /boom/);
  }

  runtime.handleMessage(
    JSON.stringify({
      kind: 'request',
      v: 9,
      id: 'r6',
      method: 'add',
      params: { a: 1, b: 1 },
    })
  );
  await flush();
  assert.equal(sentMaps(sent).at(-1).error.code, 'protocol-error');

  runtime.handleMessage(
    JSON.stringify({ kind: 'request', v: 1, id: 'r7', method: 'add' })
  );
  await flush();
  assert.equal(sentMaps(sent).at(-1).error.code, 'handler-error');

  runtime.handleMessage(
    JSON.stringify({ kind: 'request', v: 1, id: 'r8', method: '' })
  );
  await flush();
  assert.equal(sentMaps(sent).at(-1).error.code, 'invalid-request');

  runtime.handleMessage(JSON.stringify({ kind: 'request', v: 1, id: '' }));
  assert.equal(errors.at(-1).code, 'protocol-error');
});

test('runtime events: receive, subscribe, unsubscribe, emit and failures', async () => {
  const { runtime, sent, errors } = createFakeRuntime();
  await handshake(runtime, sent);
  sent.length = 0;
  const received = [];
  const unsubscribe = runtime.on('progress', (data) => received.push(data));
  runtime.handleMessage(
    JSON.stringify({
      kind: 'event',
      v: 1,
      event: 'progress',
      data: { percent: 50 },
    })
  );
  assert.deepEqual(received, [{ percent: 50 }]);
  unsubscribe();
  runtime.handleMessage(
    JSON.stringify({
      kind: 'event',
      v: 1,
      event: 'progress',
      data: { percent: 75 },
    })
  );
  assert.equal(received.length, 1);

  runtime.on('broken', () => {
    throw new Error('listener boom');
  });
  runtime.handleMessage(
    JSON.stringify({ kind: 'event', v: 1, event: 'broken', data: null })
  );
  assert.ok(errors.at(-1) instanceof Error);

  runtime.handleMessage(
    JSON.stringify({ kind: 'event', v: 9, event: 'progress', data: null })
  );
  assert.equal(errors.at(-1).code, 'protocol-error');

  await runtime.emit('hostEvent', { value: 1 });
  assert.deepEqual(sentMaps(sent)[0], {
    kind: 'event',
    v: 1,
    event: 'hostEvent',
    data: { value: 1 },
  });
  await assert.rejects(runtime.emit('', 1), (error) => {
    assert.equal(error.code, 'protocol-error');
    return true;
  });
  await assert.rejects(runtime.emit('bad', 1n), (error) => {
    assert.equal(error.code, 'invalid-data');
    return true;
  });
});

test('runtime reports malformed messages without throwing', async () => {
  const { runtime, errors } = createFakeRuntime();
  runtime.handleMessage('not json');
  runtime.handleMessage('[]');
  runtime.handleMessage(JSON.stringify({ kind: 'mystery' }));
  runtime.handleMessage(JSON.stringify({ kind: 'response', v: 1, id: '' }));
  await flush();
  assert.equal(errors.length, 4);
  assert.ok(errors.every((error) => error instanceof Kit.BridgeError));
});

test('runtime dispose rejects pending requests and ignores messages', async () => {
  const { runtime, sent } = createFakeRuntime();
  await handshake(runtime, sent);
  runtime.registerMethod('echo', (params) => params);
  const pending = runtime.call('never');
  runtime.dispose();
  await assert.rejects(pending, (error) => {
    assert.equal(error.code, 'disposed');
    return true;
  });
  assert.equal(runtime.isReady, false);
  assert.equal(runtime.protocol, null);
  await assert.rejects(runtime.call('echo'), (error) => {
    assert.equal(error.code, 'disposed');
    return true;
  });
  await assert.rejects(runtime.emit('event'), (error) => {
    assert.equal(error.code, 'disposed');
    return true;
  });
  const before = sent.length;
  runtime.handleMessage(JSON.stringify({ kind: 'event', v: 1, event: 'x' }));
  assert.equal(sent.length, before);
  runtime.dispose();
});


test('runtime call cancellation sends cancel and ignores late response', async () => {
  const { runtime, sent, errors } = createFakeRuntime();
  await handshake(runtime, sent, ['host-cap', 'cancel']);
  sent.length = 0;
  const controller = new AbortController();
  const pending = runtime.call('slow', null, {
    timeoutMs: 5000,
    signal: controller.signal,
  });
  const request = sentMaps(sent)[0];
  assert.equal(request.kind, 'request');
  controller.abort('user navigated');
  await assert.rejects(pending, (error) => {
    assert.ok(error instanceof Kit.BridgeError);
    assert.equal(error.code, 'cancelled');
    return true;
  });
  await flush();
  const cancel = sentMaps(sent).find((message) => message.kind === 'cancel');
  assert.deepEqual(cancel, {
    kind: 'cancel',
    v: 1,
    id: request.id,
    reason: 'user navigated',
  });

  // A late response for the cancelled request is ignored safely.
  runtime.handleMessage(
    JSON.stringify({
      kind: 'response',
      v: 1,
      id: request.id,
      ok: true,
      result: 'late',
    })
  );
  assert.equal(runtime.isReady, true);
  assert.equal(errors.length, 0);

  const next = runtime.call('echo');
  const nextRequest = sentMaps(sent).at(-1);
  runtime.handleMessage(
    JSON.stringify({
      kind: 'response',
      v: 1,
      id: nextRequest.id,
      ok: true,
      result: 'after cancel',
    })
  );
  assert.equal(await next, 'after cancel');
});

test('runtime call cancellation stays local for legacy hosts', async () => {
  const { runtime, sent } = createFakeRuntime();
  await handshake(runtime, sent, ['events']);
  sent.length = 0;
  const controller = new AbortController();
  const pending = runtime.call('slow', null, { signal: controller.signal });
  const request = sentMaps(sent)[0];
  controller.abort();
  await assert.rejects(pending, (error) => {
    assert.equal(error.code, 'cancelled');
    return true;
  });
  await flush();
  assert.equal(
    sentMaps(sent).some((message) => message.kind === 'cancel'),
    false
  );
  runtime.handleMessage(
    JSON.stringify({
      kind: 'response',
      v: 1,
      id: request.id,
      ok: true,
      result: 'late',
    })
  );
  assert.equal(runtime.isReady, true);
});

test('runtime call validates and honors already aborted signals', async () => {
  const { runtime, sent } = createFakeRuntime();
  await handshake(runtime, sent, ['host-cap', 'cancel']);
  sent.length = 0;
  const aborted = new AbortController();
  aborted.abort();
  await assert.rejects(
    runtime.call('echo', null, { signal: aborted.signal }),
    (error) => {
      assert.equal(error.code, 'cancelled');
      return true;
    }
  );
  await assert.rejects(
    runtime.call('echo', null, { signal: {} }),
    (error) => {
      assert.equal(error.code, 'invalid-argument');
      return true;
    }
  );
  await flush();
  assert.equal(sent.length, 0);
});

test('runtime timeouts stay local and do not send cancel', async () => {
  const { runtime, sent } = createFakeRuntime();
  await handshake(runtime, sent, ['host-cap', 'cancel']);
  sent.length = 0;
  const controller = new AbortController();
  await assert.rejects(
    runtime.call('slow', null, {
      timeoutMs: 20,
      signal: controller.signal,
    }),
    (error) => {
      assert.equal(error.code, 'timeout');
      return true;
    }
  );
  await flush();
  assert.deepEqual(
    sentMaps(sent).map((message) => message.kind),
    ['request']
  );
  // Aborting later has no effect and sends no cancel after timeout cleanup.
  controller.abort();
  await flush();
  assert.deepEqual(
    sentMaps(sent).map((message) => message.kind),
    ['request']
  );
});

test('incoming cancel aborts handler AbortSignal and suppresses response', async () => {
  const { runtime, sent, errors } = createFakeRuntime();
  await handshake(runtime, sent, ['host-cap', 'cancel']);
  sent.length = 0;
  let handlerSignal = null;
  let resolveHandler;
  runtime.registerMethod(
    'slow',
    (params, context) =>
      new Promise((resolve) => {
        handlerSignal = context.signal;
        resolveHandler = resolve;
      })
  );
  runtime.handleMessage(
    JSON.stringify({
      kind: 'request',
      v: 1,
      id: 'r1',
      method: 'slow',
      params: { label: 'work' },
    })
  );
  await flush();
  assert.ok(handlerSignal);
  assert.equal(handlerSignal.aborted, false);
  assert.equal(typeof handlerSignal.addEventListener, 'function');

  runtime.handleMessage(
    JSON.stringify({
      kind: 'cancel',
      v: 1,
      id: 'r1',
      reason: 'caller closed',
    })
  );
  await flush();
  assert.equal(handlerSignal.aborted, true);
  assert.ok(handlerSignal.reason instanceof Kit.BridgeError);
  assert.equal(handlerSignal.reason.code, 'cancelled');

  resolveHandler('late result');
  await flush();
  assert.equal(
    sentMaps(sent).some(
      (message) => message.kind === 'response' && message.id === 'r1'
    ),
    false
  );
  assert.equal(errors.length, 0);

  runtime.registerMethod('echo', (params) => params);
  runtime.handleMessage(
    JSON.stringify({
      kind: 'request',
      v: 1,
      id: 'r2',
      method: 'echo',
      params: { ok: true },
    })
  );
  await flush();
  assert.deepEqual(sentMaps(sent).at(-1), {
    kind: 'response',
    v: 1,
    id: 'r2',
    ok: true,
    result: { ok: true },
  });
});

test('incoming cancel diagnostics: late, malformed and wrong version', async () => {
  const { runtime, sent, errors } = createFakeRuntime();
  await handshake(runtime, sent, ['host-cap', 'cancel']);
  sent.length = 0;
  runtime.handleMessage(JSON.stringify({ kind: 'cancel', v: 1, id: 'missing' }));
  await flush();
  assert.equal(errors.length, 0);
  assert.equal(sent.length, 0);

  runtime.handleMessage(JSON.stringify({ kind: 'cancel', v: 1, id: '' }));
  runtime.handleMessage(
    JSON.stringify({ kind: 'cancel', v: 99, id: 'r1' })
  );
  assert.equal(errors.length, 2);
  assert.ok(errors.every((error) => error.code === 'protocol-error'));
});

test('runtime dispose aborts in-flight incoming handlers', async () => {
  const { runtime, sent } = createFakeRuntime();
  await handshake(runtime, sent, ['host-cap', 'cancel']);
  sent.length = 0;
  let handlerSignal = null;
  runtime.registerMethod(
    'slow',
    (params, context) =>
      new Promise(() => {
        handlerSignal = context.signal;
      })
  );
  runtime.handleMessage(
    JSON.stringify({
      kind: 'request',
      v: 1,
      id: 'r1',
      method: 'slow',
      params: null,
    })
  );
  await flush();
  runtime.dispose();
  assert.equal(handlerSignal.aborted, true);
  assert.equal(handlerSignal.reason.code, 'disposed');
  await flush();
  assert.equal(sent.length, 0);
});

test('attach wires a JavaScript channel and receive function', async () => {
  const target = {};
  const posted = [];
  target.MyChannel = { postMessage: (raw) => posted.push(raw) };
  const runtime = Kit.attach({
    target,
    channelName: 'MyChannel',
    receiveName: '__recv',
    name: 'attached-test',
    autoStart: false,
  });
  assert.equal(typeof target.__recv, 'function');
  const ready = runtime.start();
  assert.equal(JSON.parse(posted[0]).kind, 'hello');
  target.__recv(
    JSON.stringify({
      kind: 'welcome',
      v: 1,
      protocol: 1,
      host: 'host',
    })
  );
  const session = await ready;
  assert.equal(session.protocol, 1);
  runtime.dispose();
  assert.equal(target.__recv, undefined);
});

test('attach auto-starts in a microtask and supports WKWebView handlers', async () => {
  const target = {
    webkit: {
      messageHandlers: {
        WK: { postMessage: (raw) => posted.push(raw) },
      },
    },
  };
  const posted = [];
  const runtime = Kit.attach({
    target,
    channelName: 'WK',
    receiveName: '__recv',
  });
  assert.equal(posted.length, 0);
  await Promise.resolve();
  assert.equal(JSON.parse(posted[0]).kind, 'hello');
  target.__recv(
    JSON.stringify({ kind: 'welcome', v: 1, protocol: 1, host: 'wk' })
  );
  const session = await runtime.ready;
  assert.equal(session.host, 'wk');
  runtime.dispose();

  assert.throws(
    () => Kit.attach({ target: {}, channelName: 'Missing' }),
    /unavailable/
  );
});


test('attach defaults to globalThis and cleans up receive hook', () => {
  const sent = [];
  globalThis.__attachTestChannel = { postMessage: (raw) => sent.push(raw) };
  try {
    const kit = Kit.attach({
      channelName: '__attachTestChannel',
      receiveName: '__attachTestReceive',
    });
    assert.equal(typeof globalThis.__attachTestReceive, 'function');
    kit.dispose();
    assert.equal(globalThis.__attachTestReceive, undefined);
    assert.ok(Array.isArray(sent));
  } finally {
    delete globalThis.__attachTestChannel;
    delete globalThis.__attachTestReceive;
  }
});
