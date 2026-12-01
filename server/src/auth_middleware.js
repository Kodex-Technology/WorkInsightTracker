import crypto from 'node:crypto';
import { getAuth } from './firebase.js';

export function requireApiKey(req, res, next) {
  const configured = (process.env.UPLOADER_API_KEYS || '')
    .split(',')
    .map((key) => key.trim())
    .filter(Boolean);
  const isProduction = process.env.NODE_ENV === 'production' || process.env.APP_ENV === 'production';
  if (configured.length === 0) {
    if (!isProduction && process.env.UPLOADER_ALLOW_NO_KEY === 'true') {
      req.apiKeyAuthenticated = false;
      return next();
    }
    return res.status(401).json({ error: 'Unauthorized' });
  }

  const supplied = req.headers['x-api-key'];
  if (typeof supplied !== 'string' || !supplied) {
    return res.status(401).json({ error: 'Unauthorized' });
  }
  const suppliedHash = crypto.createHash('sha256').update(supplied).digest();
  let matched = false;
  for (const key of configured) {
    const configuredHash = crypto.createHash('sha256').update(key).digest();
    matched = crypto.timingSafeEqual(suppliedHash, configuredHash) || matched;
  }
  if (!matched) return res.status(401).json({ error: 'Unauthorized' });
  req.apiKeyAuthenticated = true;
  req.apiKeyHash = suppliedHash.toString('hex');
  return next();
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
