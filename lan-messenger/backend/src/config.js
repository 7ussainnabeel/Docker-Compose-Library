import dotenv from 'dotenv';
import path from 'path';
import { fileURLToPath } from 'url';
import fs from 'fs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootEnv = path.resolve(__dirname, '../../.env');
const localEnv = path.resolve(__dirname, '../.env');

if (fs.existsSync(localEnv)) {
  dotenv.config({ path: localEnv });
} else if (fs.existsSync(rootEnv)) {
  dotenv.config({ path: rootEnv });
} else {
  dotenv.config();
}

export const config = {
  port: Number(process.env.PORT || 3000),
  host: process.env.HOST || '0.0.0.0',
  dbPath: process.env.DB_PATH || path.resolve(__dirname, '../data/messenger.db'),
  rateLimitWindowMs: Number(process.env.RATE_LIMIT_WINDOW_MS || 60_000),
  rateLimitMax: Number(process.env.RATE_LIMIT_MAX || 120),
  httpPayloadCap: process.env.HTTP_PAYLOAD_CAP || '2mb',
  wsMaxPayloadBytes: Number(process.env.WS_MAX_PAYLOAD_BYTES || 10_485_760), // 10 MB
  wsMsgRateWindowMs: Number(process.env.WS_MSG_RATE_WINDOW_MS || 10_000),
  wsMsgRateMax: Number(process.env.WS_MSG_RATE_MAX || 150),
  mdnsServiceName: process.env.MDNS_SERVICE_NAME || 'MeshChat',
  mdnsEnabled: process.env.MDNS_ENABLED !== 'false',
  auditLogRetentionDays: Number(process.env.AUDIT_LOG_RETENTION_DAYS || 30),
};

