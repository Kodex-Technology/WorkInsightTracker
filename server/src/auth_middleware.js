import crypto from 'node:crypto';
import { getAuth } from './firebase.js';

export function requireApiKey(req, res, next) {
  if (!isValidApiKey(req.headers['x-api-key'])) {
    return res.status(401).json({ error: 'Unauthorized' });
  }
  req.apiKeyAuthenticated = true;
  req.apiKeyHash = crypto.createHash('sha256').update(req.headers['x-api-key']).digest('hex');
  return next();
}

const successfulApiTokens = new Map();

export function requireUploaderAuth({ fetchImpl = globalThis.fetch } = {}) {
  return async (req, res, next) => {
    const apiKey = req.headers['x-api-key'];
    if (typeof apiKey === 'string' && isValidApiKey(apiKey)) {
      const backendUserId = req.headers['x-backend-user-id'];
      if (typeof backendUserId !== 'string' || !/^[0-9A-Za-z_-]{1,64}$/.test(backendUserId)) {
        logAuthRejected('bad_backend_user_id');
        return res.status(400).json({ error: 'Invalid backend user id' });
      }
      req.uploaderUserId = backendUserId;
      req.uploaderIdentityType = 'api-key';
      req.apiKeyAuthenticated = true;
      return next();
    }

    const match = (req.headers.authorization || '').match(/^Bearer\s+([^\s]+)$/i);
    if (!match) {
      logAuthRejected(typeof apiKey === 'string' ? 'no_api_key' : 'no_token');
      return res.status(401).json({ error: 'Unauthorized' });
    }

    try {
      const token = match[1];
      const claims = decodeJwtPayload(token);
      const userId = claims?.sub;
      const expiration = Number(claims?.exp);
      if (!claims) {
        logAuthRejected('bad_token');
        return res.status(401).json({ error: 'Unauthorized' });
      }
      if (typeof userId !== 'string' || !/^[0-9A-Za-z_-]{1,64}$/.test(userId)) {
        logAuthRejected('bad_sub');
        return res.status(401).json({ error: 'Unauthorized' });
      }
      if (!Number.isFinite(expiration) || expiration <= Date.now() / 1000) {
        logAuthRejected('expired');
        return res.status(401).json({ error: 'Unauthorized' });
      }
      const tokenHash = crypto.createHash('sha256').update(token).digest('hex');
      const now = Date.now();
      const cachedUntil = successfulApiTokens.get(tokenHash);
      if (cachedUntil && cachedUntil > now) {
        successfulApiTokens.delete(tokenHash);
        successfulApiTokens.set(tokenHash, cachedUntil);
      } else {
        if (cachedUntil) successfulApiTokens.delete(tokenHash);
        const baseUrl = process.env.API_BASE_URL;
        let endpoint;
        try {
          const base = new URL(baseUrl);
          if (base.protocol !== 'https:' || base.username || base.password || base.search || base.hash) {
            throw new Error('Invalid API_BASE_URL');
          }
          endpoint = new URL('tracker/settings', base.href.endsWith('/') ? base : `${base.href}/`);
        } catch (_) {
          logAuthRejected('php_api_unreachable');
          return res.status(503).json({ error: 'Authentication service unavailable' });
        }

        let response;
        try {
          response = await fetchImpl(endpoint, {
            method: 'GET',
            headers: { Authorization: `Bearer ${token}`, Accept: 'application/json' },
            redirect: 'manual',
            signal: AbortSignal.timeout(5000),
          });
        } catch (_) {
          logAuthRejected('php_api_unreachable');
          return res.status(503).json({ error: 'Authentication service unavailable' });
        }
        const contentType = response.headers.get('content-type') || '';
        if (
          response.status !== 200 ||
          !contentType.toLowerCase().includes('application/json')
        ) {
          await response.body?.cancel();
          logAuthRejected(`php_api_rejected(${response.status})`);
          return res.status(401).json({ error: 'Unauthorized' });
        }
        await response.body?.cancel();

        successfulApiTokens.set(tokenHash, Math.min(now + 60_000, expiration * 1000));
        while (successfulApiTokens.size > 1000) {
          successfulApiTokens.delete(successfulApiTokens.keys().next().value);
        }
      }

      req.uploaderUserId = userId;
      req.uploaderIdentityType = 'php-api';
      return next();
    } catch (_) {
      logAuthRejected('bad_token');
      return res.status(401).json({ error: 'Unauthorized' });
    }
  };
}

function logAuthRejected(reason) {
  console.warn(`[uploader.auth] auth_rejected reason=${reason}`);
}

function isValidApiKey(supplied) {
  const configured = (process.env.UPLOADER_API_KEYS || '')
    .split(',')
    .map((key) => key.trim())
    .filter(Boolean);
  if (configured.length === 0) {
    return false;
  }

  if (typeof supplied !== 'string' || !supplied) {
    return false;
  }
  const suppliedHash = crypto.createHash('sha256').update(supplied).digest();
  let matched = false;
  for (const key of configured) {
    const configuredHash = crypto.createHash('sha256').update(key).digest();
    matched = crypto.timingSafeEqual(suppliedHash, configuredHash) || matched;
  }
  return matched;
}

function decodeJwtPayload(token) {
  const parts = token.split('.');
  if (parts.length !== 3) return null;
  try {
    return JSON.parse(Buffer.from(parts[1], 'base64url').toString('utf8'));
  } catch (_) {
    return null;
  }
}
import { isAdminRole, normalizeRole } from './roles.js';

export async function requireAuth(req, res, next) {
  try {
    const header = req.headers.authorization || '';
    const match = header.match(/^Bearer\s+(.+)$/i);
    if (!match) {
      return res.status(401).json({ error: 'Missing Bearer token' });
    }
    const decoded = await getAuth().verifyIdToken(match[1], true);
    req.user = {
      uid: decoded.uid,
      email: decoded.email || null,
      emailVerified: !!decoded.email_verified,
      role: normalizeRole(decoded.role),
      claims: decoded,
    };
    return next();
  } catch (_) {
    return res.status(401).json({ error: 'Invalid or expired token' });
  }
}

export function requireAdmin(req, res, next) {
  if (!req.user || !isAdminRole(req.user.role)) {
    return res.status(403).json({ error: 'Admin role required' });
  }
  return next();
}

export function requireSuperAdmin(req, res, next) {
  if (!req.user || req.user.role !== 'super_admin') {
    return res.status(403).json({ error: 'super_admin role required' });
  }
  return next();
}
