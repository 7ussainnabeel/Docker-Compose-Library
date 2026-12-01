import os from 'os';
import { Bonjour } from 'bonjour-service';
import { config } from './config.js';

let bonjour = null;
let publishedService = null;
let browser = null;
const discoveredPeers = new Map();

export function getLanAddresses() {
  const nets = os.networkInterfaces();
  const addresses = [];
  for (const [iface, entries] of Object.entries(nets)) {
    if (!entries) continue;
    for (const net of entries) {
      if (net.family === 'IPv4' && !net.internal) {
        addresses.push({ interface: iface, address: net.address });
      }
    }
  }
  return addresses;
}

export function startMdns() {
  if (!config.mdnsEnabled) return;
  try {
    bonjour = new Bonjour();
    const instanceName = `${config.mdnsServiceName} (${os.hostname()})`;
    publishedService = bonjour.publish({
      name: instanceName,
      type: 'lan-messenger',
      port: config.port,
      txt: {
        app: 'lan-messenger',
        version: '1.0.0',
      },
    });

    browser = bonjour.find({ type: 'lan-messenger' }, (service) => {
      const key = `${service.name}:${service.port}`;
      discoveredPeers.set(key, {
        name: service.name,
        host: service.host,
        port: service.port,
        addresses: service.addresses || [],
        txt: service.txt || {},
        discoveredAt: Date.now(),
      });
    });
  } catch (err) {
    console.warn('[mDNS] Unable to start Bonjour advertisement:', err.message);
  }
}

export function stopMdns() {
  try {
    if (browser) browser.stop();
    if (publishedService && typeof publishedService.stop === 'function') {
      publishedService.stop();
    }
    if (bonjour) bonjour.destroy();
  } catch {
    // ignore cleanup errors
  }
}

export function getDiscoveryInfo() {
  const lanAddresses = getLanAddresses();
  const urls = lanAddresses.map((a) => `http://${a.address}:${config.port}`);
  return {
    serviceName: config.mdnsServiceName,
    hostname: os.hostname(),
    port: config.port,
    mdnsEnabled: config.mdnsEnabled,
    lanAddresses,
    urls,
    discoveredServices: Array.from(discoveredPeers.values()),
  };
}

