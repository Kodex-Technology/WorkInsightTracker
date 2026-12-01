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

const successfulLaravelTokens = new Map();

export function requireUploaderAuth({ fetchImpl = globalThis.fetch } = {}) {
  return async (req, res, next) => {
    const apiKey = req.headers['x-api-key'];
    if (typeof apiKey === 'string' && isValidApiKey(apiKey)) {
      const backendUserId = req.headers['x-backend-user-id'];
      if (typeof backendUserId !== 'string' || !/^[0-9A-Za-z_-]{1,64}$/.test(backendUserId)) {
        return res.status(400).json({ error: 'Invalid backend user id' });
      }
      req.uploaderUserId = backendUserId;
      req.uploaderIdentityType = 'api-key';
      req.apiKeyAuthenticated = true;
      return next();
    }

    const match = (req.headers.authorization || '').match(/^Bearer\s+([^\s]+)$/i);
    if (!match) return res.status(401).json({ error: 'Unauthorized' });

    try {
      const token = match[1];
      const claims = decodeJwtPayload(token);
      const userId = claims?.sub;
      const expiration = Number(claims?.exp);
      if (
        typeof userId !== 'string' ||
        !/^[0-9A-Za-z_-]{1,64}$/.test(userId) ||
        !Number.isFinite(expiration) ||
        expiration <= Date.now() / 1000
      ) {
        return res.status(401).json({ error: 'Unauthorized' });
      }

      const tokenHash = crypto.createHash('sha256').update(token).digest('hex');
      const now = Date.now();
      const cachedUntil = successfulLaravelTokens.get(tokenHash);
      if (cachedUntil && cachedUntil > now) {
        successfulLaravelTokens.delete(tokenHash);
        successfulLaravelTokens.set(tokenHash, cachedUntil);
      } else {
        if (cachedUntil) successfulLaravelTokens.delete(tokenHash);
        const baseUrl = process.env.LARAVEL_API_BASE_URL;
        let endpoint;
        try {
          const base = new URL(baseUrl);
          if (base.protocol !== 'https:' || base.username || base.password || base.search || base.hash) {
            throw new Error('Invalid Laravel API base URL');
          }
          endpoint = new URL('tracker/settings', base.href.endsWith('/') ? base : `${base.href}/`);
        } catch (_) {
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
          return res.status(503).json({ error: 'Authentication service unavailable' });
        }
        if (response.status !== 200) return res.status(401).json({ error: 'Unauthorized' });
        await response.body?.cancel();

        successfulLaravelTokens.set(tokenHash, Math.min(now + 60_000, expiration * 1000));
        while (successfulLaravelTokens.size > 1000) {
          successfulLaravelTokens.delete(successfulLaravelTokens.keys().next().value);
        }
      }

      req.uploaderUserId = userId;
      req.uploaderIdentityType = 'laravel';
      return next();
    } catch (_) {
      return res.status(401).json({ error: 'Unauthorized' });
    }
  };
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
