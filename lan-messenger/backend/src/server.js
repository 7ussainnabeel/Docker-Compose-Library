import http from 'http';
import path from 'path';
import fs from 'fs';
import { fileURLToPath } from 'url';
import express from 'express';
import helmet from 'helmet';
import cors from 'cors';
import rateLimit from 'express-rate-limit';
import { config } from './config.js';
import { listUsers, getUserGroups, getRecentAuditLogs } from './db.js';
import { startMdns, stopMdns, getDiscoveryInfo } from './discovery.js';
import { attachWebSocket } from './ws.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const app = express();

// Hardening middleware
app.use(
  helmet({
    contentSecurityPolicy: false, // Allow inline/blob media and LAN WebSocket connections
    crossOriginOpenerPolicy: false, // Allow HTTP LAN origins in browsers
  })
);
app.use(cors());
app.use(express.json({ limit: config.httpPayloadCap }));

const apiLimiter = rateLimit({
  windowMs: config.rateLimitWindowMs,
  max: config.rateLimitMax,
  standardHeaders: true,
  legacyHeaders: false,
});
app.use('/api', apiLimiter);

// API endpoints
app.get('/api/health', (_req, res) => {
  res.json({
    status: 'ok',
    uptime: process.uptime(),
    timestamp: Date.now(),
  });
});

app.get('/api/discovery', (_req, res) => {
  res.json(getDiscoveryInfo());
});

app.get('/api/users', (_req, res) => {
  res.json({ users: listUsers() });
});

app.get('/api/groups/:userId', (req, res) => {
  res.json({ groups: getUserGroups(req.params.userId) });
});

app.get('/api/audit', (req, res) => {
  const limit = Math.min(Number(req.query.limit || 50), 200);
  res.json({ logs: getRecentAuditLogs(limit) });
});

// Serve built frontend in integrated / Docker mode
const dockerPublicDir = path.resolve(__dirname, '../public');
const localFrontendDist = path.resolve(__dirname, '../../frontend/dist');
const staticDir = fs.existsSync(dockerPublicDir)
  ? dockerPublicDir
  : fs.existsSync(localFrontendDist)
  ? localFrontendDist
  : null;

if (staticDir) {
  app.use(express.static(staticDir));
  app.get('*', (req, res, next) => {
    if (req.path.startsWith('/api') || req.path.startsWith('/ws')) {
      return next();
    }
    res.sendFile(path.join(staticDir, 'index.html'));
  });
}

const server = http.createServer(app);
attachWebSocket(server);

server.listen(config.port, config.host, () => {
  startMdns();
  const info = getDiscoveryInfo();
  console.log(`[LAN Messenger] Listening on http://${config.host}:${config.port}`);
  if (info.urls.length > 0) {
    console.log(`[LAN Messenger] LAN URLs: ${info.urls.join(', ')}`);
  }
});

function shutdown() {
  stopMdns();
  server.close(() => process.exit(0));
}

process.on('SIGINT', shutdown);
process.on('SIGTERM', shutdown);

