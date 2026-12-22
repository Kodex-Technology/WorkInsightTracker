import dotenv from 'dotenv';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import cors from 'cors';
import express from 'express';
import helmet from 'helmet';
import rateLimit from 'express-rate-limit';
import { initFirebase } from './firebase.js';
import { buildRouter } from './routes.js';
import { createRetentionJob } from './retention.js';

const serverDir = path.dirname(fileURLToPath(import.meta.url));
const envFile = process.env.ENV_FILE || path.join(serverDir, '../.env');
dotenv.config({ path: envFile, override: false });

const isProduction = process.env.NODE_ENV === 'production' || process.env.APP_ENV === 'production';
const configuredKeys = (process.env.UPLOADER_API_KEYS || '').split(',').map((key) => key.trim()).filter(Boolean);
if (isProduction) {
  let apiBaseUrl;
  try {
    apiBaseUrl = new URL(process.env.API_BASE_URL);
  } catch (_) {
    throw new Error('API_BASE_URL must be configured as an HTTPS URL in production');
  }
  if (
    apiBaseUrl.protocol !== 'https:' ||
    apiBaseUrl.username ||
    apiBaseUrl.password ||
    apiBaseUrl.search ||
    apiBaseUrl.hash
  ) {
    throw new Error('API_BASE_URL must be configured as an HTTPS URL in production');
  }
}
if (configuredKeys.length === 0) {
  if (isProduction) {
    throw new Error('UPLOADER_API_KEYS is required in production');
  }
  if (process.env.UPLOADER_ALLOW_NO_KEY === 'true') {
    console.warn('UPLOADER_API_KEYS is empty: development no-key bypass is enabled');
  } else {
    throw new Error('UPLOADER_API_KEYS is required unless development no-key bypass is explicitly enabled');
  }
}

try {
  initFirebase();
} catch (error) {
  console.error('Firebase Admin initialization failed', { name: error.name, code: error.code });
}

const port = Number(process.env.PORT) || 8787;
const app = express();
app.disable('x-powered-by');
app.set('trust proxy', 1);
app.use(helmet({ crossOriginResourcePolicy: false }));

const allowedOrigins = (process.env.CORS_ALLOWED_ORIGINS || '')
  .split(',')
  .map((origin) => origin.trim())
  .filter(Boolean);
app.use(cors({
  origin(origin, callback) {
    if (!origin || allowedOrigins.includes(origin)) return callback(null, true);
    return callback(Object.assign(new Error('Origin not allowed'), { status: 403 }));
  },
  credentials: true,
}));
app.use(express.json({ limit: '64kb' }));

const signingIpLimiter = rateLimit({
  windowMs: 60_000,
  limit: 60,
  standardHeaders: 'draft-7',
  legacyHeaders: false,
  message: { error: 'Too many requests' },
});
const retentionJob = createRetentionJob();
app.use('/api', signingIpLimiter, buildRouter({ retentionJob }));

app.use((err, _req, res, _next) => {
  const status = Number.isInteger(err.status) ? err.status : 500;
  if (status >= 500) console.error('[server-error]', { name: err.name, code: err.code });
  if (isProduction) {
    return res.status(status).json({ error: status === 500 ? 'Internal error' : err.message || 'Request failed' });
  }
  return res.status(status).json({ error: err.message || 'Internal error', code: err.code });
});

app.listen(port, '127.0.0.1', () => {
  console.log(`Uploader API listening on 127.0.0.1:${port} (${process.env.APP_ENV || 'development'})`);
  retentionJob.start();
});
