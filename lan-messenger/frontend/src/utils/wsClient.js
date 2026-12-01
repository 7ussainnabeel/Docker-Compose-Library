export function resolveHttpBaseUrl(customServerUrl) {
  if (customServerUrl && customServerUrl.trim()) {
    return customServerUrl.trim().replace(/\/+$/, '');
  }
  if (typeof window !== 'undefined' && window.location.protocol.startsWith('http')) {
    return window.location.origin;
  }
  return 'http://localhost:3000';
}

export function resolveWsUrl(customServerUrl) {
  const httpBase = resolveHttpBaseUrl(customServerUrl);
  return httpBase.replace(/^http:/i, 'ws:').replace(/^https:/i, 'wss:') + '/ws';
}

export class LanWsClient {
  constructor() {
    this.ws = null;
    this.url = null;
    this.listeners = new Set();
    this.statusListeners = new Set();
    this.reconnectTimer = null;
    this.shouldReconnect = false;
    this.registerPayload = null;
  }

  onMessage(fn) {
    this.listeners.add(fn);
    return () => this.listeners.delete(fn);
  }

  onStatus(fn) {
    this.statusListeners.add(fn);
    return () => this.statusListeners.delete(fn);
  }

  emitStatus(status) {
    for (const fn of this.statusListeners) fn(status);
  }

  connect(serverUrl, registerPayload) {
    this.shouldReconnect = true;
    this.registerPayload = registerPayload;
    this.url = resolveWsUrl(serverUrl);
    this._open();
  }

  _open() {
    if (this.ws) {
      try {
        this.ws.close();
      } catch {
        // ignore
      }
    }
    this.emitStatus('connecting');
    const ws = new WebSocket(this.url);
    this.ws = ws;

    ws.onopen = () => {
      this.emitStatus('connected');
      if (this.registerPayload) {
        this.send('register', this.registerPayload);
      }
    };

    ws.onmessage = (event) => {
      try {
        const msg = JSON.parse(event.data);
        for (const fn of this.listeners) fn(msg);
      } catch {
        // ignore malformed packets
      }
    };

    ws.onclose = () => {
      this.emitStatus('disconnected');
      if (this.shouldReconnect) {
        clearTimeout(this.reconnectTimer);
        this.reconnectTimer = setTimeout(() => this._open(), 2500);
      }
    };

    ws.onerror = () => {
      this.emitStatus('error');
    };
  }

  send(type, payload) {
    if (this.ws && this.ws.readyState === WebSocket.OPEN) {
      this.ws.send(JSON.stringify({ type, payload }));
      return true;
    }
    return false;
  }

  disconnect() {
    this.shouldReconnect = false;
    clearTimeout(this.reconnectTimer);
    if (this.ws) {
      this.ws.close();
      this.ws = null;
    }
  }
}

