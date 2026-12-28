// GENERATED FILE - DO NOT EDIT.
// Run `dart run tool/generate_runtime.dart` after editing
// runtime/webview-content-kit.js.

const String webViewContentKitRuntime = r'''/*!
 * WebView Content Kit runtime 0.4.1
 * Offline, testable JSON bridge runtime for embedded WebViews.
 * MIT License
 */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) {
    module.exports = factory();
  } else {
    root.WebViewContentKit = factory();
  }
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  var VERSION = '0.4.1';
  var PROTOCOL_MIN = 1;
  var PROTOCOL_MAX = 1;
  var PROTOCOL_VERSION = PROTOCOL_MAX;
  var DEFAULT_CHANNEL = 'WebViewContentKit';
  var DEFAULT_RECEIVE = '__webviewContentKitReceive';
  var DEFAULT_TIMEOUT_MS = 10000;
  var CANCEL_CAPABILITY = 'cancel';

  class BridgeError extends Error {
    constructor(code, message, data) {
      super(message || 'Bridge error');
      this.name = 'BridgeError';
      this.code = code || 'error';
      this.data = data;
    }
  }

  function isObject(value) {
    return value !== null && typeof value === 'object' && !Array.isArray(value);
  }

  function isInteger(value) {
    return (
      typeof value === 'number' &&
      isFinite(value) &&
      Math.floor(value) === value
    );
  }

  function stringList(value) {
    if (!Array.isArray(value)) return [];
    return value.filter(function (item) {
      return typeof item === 'string';
    });
  }

  function errorMessage(error) {
    if (error && typeof error.message === 'string') return error.message;
    return String(error);
  }

  function createRuntime(options) {
    options = options || {};
    if (typeof options.send !== 'function') {
      throw new TypeError('createRuntime requires a send(message) function');
    }
    var send = options.send;
    var runtimeName =
      typeof options.name === 'string' && options.name
        ? options.name
        : 'webview-content-kit-js/' + VERSION;
    var protocolMin = isInteger(options.protocolMin)
      ? options.protocolMin
      : PROTOCOL_MIN;
    var protocolMax = isInteger(options.protocolMax)
      ? options.protocolMax
      : PROTOCOL_MAX;
    if (protocolMin < 1 || protocolMin > protocolMax) {
      throw new RangeError('Invalid protocolMin/protocolMax range');
    }
    var capabilities = stringList(options.capabilities);
    if (capabilities.indexOf(CANCEL_CAPABILITY) === -1) {
      capabilities.push(CANCEL_CAPABILITY);
    }
    var defaultTimeoutMs =
      typeof options.defaultTimeoutMs === 'number' &&
      isFinite(options.defaultTimeoutMs) &&
      options.defaultTimeoutMs > 0
        ? options.defaultTimeoutMs
        : DEFAULT_TIMEOUT_MS;
    var report = function (error, raw) {
      if (typeof options.onProtocolError !== 'function') return;
      try {
        options.onProtocolError(error, raw);
      } catch (_) {
        // Diagnostics must never break the runtime.
      }
    };

    var handlers = new Map();
    var listeners = new Map();
    var pendingCalls = new Map();
    var activeRequests = new Map();
    var hostCapabilities = [];
    var requestCounter = 0;
    var protocol = null;
    var state = 'idle';
    var started = false;
    var disposed = false;
    var readySettled = false;
    var readyResolve;
    var readyReject;
    var readyPromise = new Promise(function (resolve, reject) {
      readyResolve = resolve;
      readyReject = reject;
    });
    // Keep an internal rejection handler so callers that ignore `ready` do not
    // trigger unhandled-rejection warnings; awaiting `ready` still rejects.
    readyPromise.catch(function () {});

    function resolveReady(session) {
      if (readySettled) return;
      readySettled = true;
      readyResolve(session);
    }

    function rejectReady(error) {
      if (readySettled) return;
      readySettled = true;
      readyReject(error);
    }

    function safeSend(raw) {
      return new Promise(function (resolve, reject) {
        try {
          resolve(send(raw));
        } catch (error) {
          reject(error);
        }
      });
    }

    function protocolError(message, raw) {
      report(new BridgeError('protocol-error', message), raw);
    }

    function start() {
      if (disposed) {
        return Promise.reject(
          new BridgeError('disposed', 'Bridge runtime is disposed')
        );
      }
      if (state === 'failed') {
        return Promise.reject(
          new BridgeError('handshake-failed', 'Bridge handshake failed')
        );
      }
      if (!started) {
        started = true;
        state = 'starting';
        var hello = {
          kind: 'hello',
          runtime: runtimeName,
          protocolMin: protocolMin,
          protocolMax: protocolMax,
          capabilities: capabilities,
        };
        safeSend(JSON.stringify(hello)).catch(function (error) {
          if (disposed) return;
          state = 'failed';
          var failure = new BridgeError(
            'transport-error',
            'Failed to send hello: ' + errorMessage(error)
          );
          rejectReady(failure);
          report(failure, hello);
        });
      }
      return readyPromise;
    }

    function handleWelcome(message) {
      if (state !== 'starting') {
        protocolError('Unexpected welcome message', message);
        return;
      }
      var selected = message.protocol;
      if (
        !isInteger(selected) ||
        selected < protocolMin ||
        selected > protocolMax ||
        (typeof message.v === 'number' && message.v !== selected)
      ) {
        state = 'failed';
        var failure = new BridgeError(
          'unsupported-protocol',
          'Host selected unsupported protocol: ' + String(selected)
        );
        rejectReady(failure);
        report(failure, message);
        return;
      }
      protocol = selected;
      state = 'ready';
      hostCapabilities = stringList(message.capabilities);
      resolveReady({
        protocol: protocol,
        runtime: runtimeName,
        host:
          typeof message.host === 'string' && message.host
            ? message.host
            : 'unknown',
        hostCapabilities: hostCapabilities.slice(),
      });
    }

    function handleReject(message) {
      if (state === 'starting') {
        state = 'failed';
        var failure = new BridgeError(
          typeof message.reason === 'string' && message.reason
            ? message.reason
            : 'rejected',
          typeof message.message === 'string' && message.message
            ? message.message
            : 'Handshake rejected by host',
          message
        );
        rejectReady(failure);
        report(failure, message);
        return;
      }
      if (state !== 'disposed') {
        protocolError('Unexpected reject message', message);
      }
    }

    function respondError(id, code, message, data, version) {
      var errorPayload = {
        code: typeof code === 'string' && code ? code : 'handler-error',
        message: typeof message === 'string' && message ? message : 'Error',
      };
      if (typeof data !== 'undefined') {
        try {
          JSON.stringify(data);
          errorPayload.data = data;
        } catch (_) {
          errorPayload.data = 'Error details were not JSON-encodable';
        }
      }
      var raw;
      try {
        raw = JSON.stringify({
          kind: 'response',
          v: typeof version === 'number' ? version : protocol,
          id: id,
          ok: false,
          error: errorPayload,
        });
      } catch (error) {
        protocolError('Failed to encode error response: ' + errorMessage(error));
        return Promise.resolve();
      }
      return safeSend(raw).catch(function (error) {
        report(
          new BridgeError(
            'transport-error',
            'Failed to send error response: ' + errorMessage(error)
          ),
          null
        );
      });
    }

    function respondOk(id, result) {
      if (disposed) return Promise.resolve();
      var raw;
      try {
        raw = JSON.stringify({
          kind: 'response',
          v: protocol,
          id: id,
          ok: true,
          result: result,
        });
      } catch (error) {
        return respondError(
          id,
          'handler-error',
          'Handler result is not JSON-encodable: ' + errorMessage(error)
        );
      }
      return safeSend(raw).catch(function (error) {
        report(
          new BridgeError(
            'transport-error',
            'Failed to send response: ' + errorMessage(error)
          ),
          null
        );
      });
    }

    function sendCancel(id, reason) {
      if (hostCapabilities.indexOf(CANCEL_CAPABILITY) === -1) return;
      if (protocol === null || disposed) return;
      var payload = { kind: 'cancel', v: protocol, id: id };
      if (typeof reason === 'string' && reason) payload.reason = reason;
      var raw;
      try {
        raw = JSON.stringify(payload);
      } catch (error) {
        report(
          new BridgeError(
            'protocol-error',
            'Failed to encode cancel message: ' + errorMessage(error)
          ),
          null
        );
        return;
      }
      safeSend(raw).catch(function (error) {
        report(
          new BridgeError(
            'transport-error',
            'Failed to send cancel message: ' + errorMessage(error)
          ),
          null
        );
      });
    }

    async function handleRequest(message) {
      if (disposed) return;
      var id = message.id;
      if (typeof id !== 'string' || !id) {
        protocolError('Malformed request message', message);
        return;
      }
      if (typeof message.method !== 'string' || !message.method) {
        await respondError(
          id,
          'invalid-request',
          'Request method must be a non-empty string',
          undefined,
          typeof message.v === 'number' ? message.v : PROTOCOL_MAX
        );
        return;
      }
      if (state !== 'ready' || protocol === null) {
        await respondError(
          id,
          'not-ready',
          'Bridge handshake has not completed yet',
          undefined,
          typeof message.v === 'number' ? message.v : PROTOCOL_MAX
        );
        return;
      }
      if (message.v !== protocol) {
        await respondError(
          id,
          'protocol-error',
          'Protocol version mismatch: expected ' +
            protocol +
            ', got ' +
            String(message.v)
        );
        return;
      }
      var handler = handlers.get(message.method);
      if (!handler) {
        await respondError(
          id,
          'method-not-found',
          'Unknown method: ' + message.method
        );
        return;
      }
      var active = {
        method: message.method,
        controller: new AbortController(),
      };
      activeRequests.set(id, active);
      var context = {
        method: message.method,
        id: id,
        signal: active.controller.signal,
      };
      var result;
      try {
        result = await handler(message.params, context);
      } catch (error) {
        if (activeRequests.get(id) !== active) return;
        activeRequests.delete(id);
        if (active.controller.signal.aborted || disposed) return;
        if (error instanceof BridgeError) {
          await respondError(id, error.code, error.message, error.data);
        } else {
          await respondError(id, 'handler-error', errorMessage(error));
        }
        return;
      }
      if (activeRequests.get(id) !== active) return;
      activeRequests.delete(id);
      if (active.controller.signal.aborted || disposed) return;
      await respondOk(id, result);
    }

    function handleCancel(message) {
      if (protocol === null || message.v !== protocol) {
        protocolError(
          'Protocol version mismatch: expected ' +
            String(protocol) +
            ', got ' +
            String(message.v),
          message
        );
        return;
      }
      if (typeof message.id !== 'string' || !message.id) {
        protocolError('Malformed cancel message', message);
        return;
      }
      var active = activeRequests.get(message.id);
      if (!active) return; // Late cancel after completion or unknown id.
      activeRequests.delete(message.id);
      var reason =
        typeof message.reason === 'string' && message.reason
          ? new BridgeError(
              'cancelled',
              'Request "' +
                active.method +
                '" was cancelled: ' +
                message.reason
            )
          : new BridgeError(
              'cancelled',
              'Request "' + active.method + '" was cancelled'
            );
      try {
        active.controller.abort(reason);
      } catch (_) {
        active.controller.abort();
      }
    }

    function handleResponse(message) {
      var id = message.id;
      if (typeof id !== 'string' || !id) {
        protocolError('Malformed response message', message);
        return;
      }
      var pending = pendingCalls.get(id);
      if (!pending) return; // Late response after timeout/cancel/dispose.
      pendingCalls.delete(id);
      clearTimeout(pending.timer);
      if (pending.signal && pending.abortListener) {
        pending.signal.removeEventListener('abort', pending.abortListener);
      }
      pending.abortListener = null;
      if (disposed) {
        pending.reject(
          new BridgeError('disposed', 'Bridge runtime is disposed')
        );
        return;
      }
      if (message.v !== protocol) {
        pending.reject(
          new BridgeError(
            'protocol-error',
            'Protocol version mismatch: expected ' +
              protocol +
              ', got ' +
              String(message.v)
          )
        );
        return;
      }
      if (typeof message.ok !== 'boolean') {
        pending.reject(
          new BridgeError('protocol-error', 'Response is missing boolean "ok"')
        );
        return;
      }
      if (message.ok) {
        pending.resolve(message.result);
        return;
      }
      if (!isObject(message.error)) {
        pending.reject(
          new BridgeError(
            'protocol-error',
            'Error response is missing "error" object'
          )
        );
        return;
      }
      var error = message.error;
      pending.reject(
        new BridgeError(
          typeof error.code === 'string' && error.code
            ? error.code
            : 'remote-error',
          typeof error.message === 'string' && error.message
            ? error.message
            : 'Remote error',
          error.data
        )
      );
    }

    function handleEvent(message) {
      if (protocol === null || message.v !== protocol) {
        protocolError(
          'Protocol version mismatch: expected ' +
            String(protocol) +
            ', got ' +
            String(message.v),
          message
        );
        return;
      }
      if (typeof message.event !== 'string' || !message.event) {
        protocolError('Malformed event message', message);
        return;
      }
      var set = listeners.get(message.event);
      if (!set) return;
      Array.from(set).forEach(function (listener) {
        try {
          var result = listener(message.data, { event: message.event });
          if (result && typeof result.catch === 'function') {
            result.catch(function (error) {
              report(error, message);
            });
          }
        } catch (error) {
          report(error, message);
        }
      });
    }

    function handleMessage(raw) {
      if (disposed) return;
      var message = raw;
      if (typeof raw === 'string') {
        try {
          message = JSON.parse(raw);
        } catch (error) {
          protocolError('Invalid JSON: ' + errorMessage(error), raw);
          return;
        }
      }
      if (!isObject(message)) {
        protocolError('Message must be a JSON object', raw);
        return;
      }
      switch (message.kind) {
        case 'welcome':
          handleWelcome(message);
          break;
        case 'reject':
          handleReject(message);
          break;
        case 'request':
          handleRequest(message).catch(function (error) {
            report(error, message);
          });
          break;
        case 'response':
          handleResponse(message);
          break;
        case 'cancel':
          handleCancel(message);
          break;
        case 'event':
          handleEvent(message);
          break;
        default:
          protocolError('Unknown message kind: ' + String(message.kind), message);
      }
    }

    function registerMethod(name, handler) {
      if (typeof name !== 'string' || !name) {
        throw new TypeError('Method name must be a non-empty string');
      }
      if (typeof handler !== 'function') {
        throw new TypeError('Handler must be a function');
      }
      handlers.set(name, handler);
      return function () {
        if (handlers.get(name) === handler) handlers.delete(name);
      };
    }

    function call(method, params, callOptions) {
      return new Promise(function (resolve, reject) {
        if (disposed) {
          reject(new BridgeError('disposed', 'Bridge runtime is disposed'));
          return;
        }
        if (state !== 'ready' || protocol === null) {
          reject(
            new BridgeError('not-ready', 'Bridge handshake has not completed yet')
          );
          return;
        }
        if (typeof method !== 'string' || !method) {
          reject(
            new BridgeError(
              'protocol-error',
              'Method name must be a non-empty string'
            )
          );
          return;
        }
        var timeoutMs =
          callOptions && typeof callOptions.timeoutMs !== 'undefined'
            ? callOptions.timeoutMs
            : defaultTimeoutMs;
        if (
          typeof timeoutMs !== 'number' ||
          !isFinite(timeoutMs) ||
          timeoutMs <= 0
        ) {
          reject(
            new BridgeError('invalid-argument', 'timeoutMs must be positive')
          );
          return;
        }
        var signal = callOptions ? callOptions.signal : undefined;
        if (
          signal !== undefined &&
          signal !== null &&
          (typeof signal !== 'object' ||
            typeof signal.aborted !== 'boolean' ||
            typeof signal.addEventListener !== 'function' ||
            typeof signal.removeEventListener !== 'function')
        ) {
          reject(
            new BridgeError('invalid-argument', 'signal must be an AbortSignal')
          );
          return;
        }
        if (signal && signal.aborted) {
          reject(
            new BridgeError(
              'cancelled',
              'Request "' + method + '" was cancelled'
            )
          );
          return;
        }
        var id = 'r-' + (++requestCounter);
        var raw;
        try {
          raw = JSON.stringify({
            kind: 'request',
            v: protocol,
            id: id,
            method: method,
            params: typeof params === 'undefined' ? null : params,
          });
        } catch (error) {
          reject(
            new BridgeError(
              'invalid-params',
              'Request "' +
                method +
                '" is not JSON-encodable: ' +
                errorMessage(error)
            )
          );
          return;
        }
        var pending = {
          resolve: resolve,
          reject: reject,
          method: method,
          timer: null,
          signal: signal || null,
          abortListener: null,
        };
        function cleanupPending() {
          clearTimeout(pending.timer);
          if (pending.signal && pending.abortListener) {
            pending.signal.removeEventListener('abort', pending.abortListener);
          }
          pending.abortListener = null;
        }
        pending.timer = setTimeout(function () {
          if (pendingCalls.get(id) !== pending) return;
          pendingCalls.delete(id);
          cleanupPending();
          reject(
            new BridgeError(
              'timeout',
              'Request "' +
                method +
                '" timed out after ' +
                timeoutMs +
                ' ms'
            )
          );
        }, timeoutMs);
        if (signal) {
          pending.abortListener = function () {
            if (pendingCalls.get(id) !== pending) return;
            pendingCalls.delete(id);
            cleanupPending();
            reject(
              new BridgeError(
                'cancelled',
                'Request "' + method + '" was cancelled'
              )
            );
            sendCancel(id, signal.reason);
          };
          signal.addEventListener('abort', pending.abortListener, {
            once: true,
          });
        }
        pendingCalls.set(id, pending);
        safeSend(raw).catch(function (error) {
          if (pendingCalls.get(id) !== pending) return;
          pendingCalls.delete(id);
          cleanupPending();
          var failure = new BridgeError(
            'transport-error',
            'Failed to send request "' + method + '": ' + errorMessage(error)
          );
          reject(failure);
          report(failure, null);
        });
      });
    }

    function emit(event, data) {
      if (disposed) {
        return Promise.reject(
          new BridgeError('disposed', 'Bridge runtime is disposed')
        );
      }
      if (state !== 'ready' || protocol === null) {
        return Promise.reject(
          new BridgeError('not-ready', 'Bridge handshake has not completed yet')
        );
      }
      if (typeof event !== 'string' || !event) {
        return Promise.reject(
          new BridgeError(
            'protocol-error',
            'Event name must be a non-empty string'
          )
        );
      }
      var raw;
      try {
        raw = JSON.stringify({
          kind: 'event',
          v: protocol,
          event: event,
          data: typeof data === 'undefined' ? null : data,
        });
      } catch (error) {
        return Promise.reject(
          new BridgeError(
            'invalid-data',
            'Event "' +
              event +
              '" is not JSON-encodable: ' +
              errorMessage(error)
          )
        );
      }
      return safeSend(raw).then(
        function () {},
        function (error) {
          var failure = new BridgeError(
            'transport-error',
            'Failed to send event "' + event + '": ' + errorMessage(error)
          );
          report(failure, null);
          throw failure;
        }
      );
    }

    function on(event, handler) {
      if (typeof event !== 'string' || !event) {
        throw new TypeError('Event name must be a non-empty string');
      }
      if (typeof handler !== 'function') {
        throw new TypeError('Event handler must be a function');
      }
      var set = listeners.get(event);
      if (!set) {
        set = new Set();
        listeners.set(event, set);
      }
      set.add(handler);
      return function () {
        var current = listeners.get(event);
        if (!current) return;
        current.delete(handler);
        if (current.size === 0) listeners.delete(event);
      };
    }

    function dispose() {
      if (disposed) return;
      disposed = true;
      state = 'disposed';
      protocol = null;
      rejectReady(new BridgeError('disposed', 'Bridge runtime is disposed'));
      pendingCalls.forEach(function (pending) {
        clearTimeout(pending.timer);
        if (pending.signal && pending.abortListener) {
          pending.signal.removeEventListener('abort', pending.abortListener);
        }
        pending.abortListener = null;
        pending.reject(
          new BridgeError('disposed', 'Bridge runtime is disposed')
        );
      });
      pendingCalls.clear();
      activeRequests.forEach(function (active) {
        try {
          active.controller.abort(
            new BridgeError('disposed', 'Bridge runtime is disposed')
          );
        } catch (_) {
          active.controller.abort();
        }
      });
      activeRequests.clear();
      handlers.clear();
      listeners.clear();
    }

    var runtime = {
      version: VERSION,
      start: start,
      handleMessage: handleMessage,
      registerMethod: registerMethod,
      call: call,
      emit: emit,
      on: on,
      dispose: dispose,
    };
    Object.defineProperty(runtime, 'ready', {
      enumerable: true,
      get: function () {
        return readyPromise;
      },
    });
    Object.defineProperty(runtime, 'protocol', {
      enumerable: true,
      get: function () {
        return protocol;
      },
    });
    Object.defineProperty(runtime, 'isReady', {
      enumerable: true,
      get: function () {
        return state === 'ready';
      },
    });
    return runtime;
  }

  function resolveChannel(target, channelName) {
    if (
      target &&
      target[channelName] &&
      typeof target[channelName].postMessage === 'function'
    ) {
      return target[channelName];
    }
    if (
      target &&
      target.webkit &&
      target.webkit.messageHandlers &&
      target.webkit.messageHandlers[channelName] &&
      typeof target.webkit.messageHandlers[channelName].postMessage ===
        'function'
    ) {
      return target.webkit.messageHandlers[channelName];
    }
    return null;
  }

  function attach(options) {
    options = options || {};
    var target =
      options.target ||
      (typeof globalThis !== 'undefined'
        ? globalThis
        : typeof window !== 'undefined'
          ? window
          : null);
    var channelName = options.channelName || DEFAULT_CHANNEL;
    var receiveName = options.receiveName || DEFAULT_RECEIVE;
    var channel = resolveChannel(target, channelName);
    if (!channel) {
      throw new Error(
        'WebViewContentKit: JavaScript channel "' + channelName + '" is unavailable'
      );
    }
    var runtimeOptions = {};
    Object.keys(options).forEach(function (key) {
      if (
        key !== 'target' &&
        key !== 'channelName' &&
        key !== 'receiveName' &&
        key !== 'autoStart'
      ) {
        runtimeOptions[key] = options[key];
      }
    });
    runtimeOptions.send = function (raw) {
      channel.postMessage(raw);
    };
    var runtime = createRuntime(runtimeOptions);
    var receiveHandler = function (payload) {
      runtime.handleMessage(payload);
    };
    target[receiveName] = receiveHandler;
    var originalDispose = runtime.dispose;
    runtime.dispose = function () {
      if (target[receiveName] === receiveHandler) {
        try {
          delete target[receiveName];
        } catch (_) {
          target[receiveName] = undefined;
        }
      }
      originalDispose();
    };
    if (options.autoStart !== false) {
      Promise.resolve().then(function () {
        runtime.start().catch(function () {});
      });
    }
    return runtime;
  }

  return {
    VERSION: VERSION,
    PROTOCOL_VERSION: PROTOCOL_VERSION,
    PROTOCOL_MIN: PROTOCOL_MIN,
    PROTOCOL_MAX: PROTOCOL_MAX,
    DEFAULT_CHANNEL: DEFAULT_CHANNEL,
    DEFAULT_RECEIVE: DEFAULT_RECEIVE,
    DEFAULT_TIMEOUT_MS: DEFAULT_TIMEOUT_MS,
    CANCEL_CAPABILITY: CANCEL_CAPABILITY,
    BridgeError: BridgeError,
    createRuntime: createRuntime,
    attach: attach,
  };
});
''';
