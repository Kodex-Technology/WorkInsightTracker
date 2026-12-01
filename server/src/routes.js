import { Router } from 'express';
import { getAuth, getDb } from './firebase.js';
import { writeAudit, listAudit } from './audit.js';
import {
  assertCanChangeRole,
  mergeClaims,
  normalizeRole,
  isAdminRole,
} from './roles.js';
import rateLimit, { ipKeyGenerator } from 'express-rate-limit';
import { requireAuth, requireAdmin, requireApiKey } from './auth_middleware.js';
import { generateScreenshotDownloadUrl, generateScreenshotPresignedUrl } from './s3.js';
import { getScreenshotPublicUserId } from './screenshot_user_ids.js';

export function buildRouter() {
  const router = Router();

  router.get('/health', (_req, res) => {
    res.json({ ok: true });
  });

  router.get('/me', requireAuth, async (req, res) => {
    res.json({
      uid: req.user.uid,
      email: req.user.email,
      role: req.user.role,
      emailVerified: req.user.emailVerified,
    });
  });

  router.get('/overview', requireAuth, requireAdmin, async (req, res, next) => {
    try {
      const auth = getAuth();
      const db = getDb();
      let userCount = 0;
      let pageToken;
      do {
        const page = await auth.listUsers(1000, pageToken);
        userCount += page.users.length;
        pageToken = page.pageToken;
      } while (pageToken);

      const devicesSnap = await db.collection('devices').get();
      const policySnap = await db.collection('policies').orderBy('version', 'desc').limit(1).get();
      const audit = await listAudit({ limit: 5 });

      res.json({
        users: userCount,
        devices: devicesSnap.size,
        policy: policySnap.empty
          ? { status: 'none' }
          : { status: 'ok', ...policySnap.docs[0].data(), id: policySnap.docs[0].id },
        latestActions: audit,
      });
    } catch (e) {
      next(e);
    }
  });

  router.get('/users', requireAuth, requireAdmin, async (req, res, next) => {
    try {
      const auth = getAuth();
      const pageToken = req.query.pageToken || undefined;
      const maxResults = Math.min(Number(req.query.limit) || 50, 100);
      const q = (req.query.q || '').toString().trim().toLowerCase();
      const result = await auth.listUsers(maxResults, pageToken);
      let users = result.users.map(serializeUser);
      if (q) {
        users = users.filter(
          (u) =>
            (u.email || '').toLowerCase().includes(q) ||
            (u.displayName || '').toLowerCase().includes(q) ||
            u.uid.toLowerCase().includes(q),
        );
      }
      if (req.query.role) {
        const role = normalizeRole(req.query.role);
        users = users.filter((u) => u.role === role);
      }
      if (req.query.disabled === 'true') {
        users = users.filter((u) => u.disabled);
      }
      if (req.query.disabled === 'false') {
        users = users.filter((u) => !u.disabled);
      }
      res.json({ users, nextPageToken: result.pageToken || null });
    } catch (e) {
      next(e);
    }
  });

  router.get('/users/:uid', requireAuth, requireAdmin, async (req, res, next) => {
    try {
      const user = await getAuth().getUser(req.params.uid);
      res.json(serializeUser(user));
    } catch (e) {
      next(e);
    }
  });

  router.post('/users/:uid/role', requireAuth, requireAdmin, async (req, res, next) => {
    try {
      const nextRole = normalizeRole(req.body?.role);
      const auth = getAuth();
      const { previous, next, user } = await assertCanChangeRole({
        auth,
        actorUid: req.user.uid,
        actorRole: req.user.role,
        targetUid: req.params.uid,
        nextRole,
      });

      if (req.user.role === 'admin' && previous === 'super_admin') {
        return res.status(403).json({ error: 'Admin cannot modify super_admin' });
      }

      const claims = mergeClaims(user.customClaims, next);
      await auth.setCustomUserClaims(user.uid, claims);
      await writeAudit({
        actorUid: req.user.uid,
        actorEmail: req.user.email,
        action: 'user.role.set',
        target: user.uid,
        result: 'ok',
        detail: { previous, next },
      });
      res.json({ uid: user.uid, previous, role: next });
    } catch (e) {
      next(e);
    }
  });

  router.post('/users/:uid/disabled', requireAuth, requireAdmin, async (req, res, next) => {
    try {
      const disabled = !!req.body?.disabled;
      const auth = getAuth();
      const target = await auth.getUser(req.params.uid);
      if (target.uid === req.user.uid && disabled) {
        return res.status(400).json({ error: 'Cannot disable your own account' });
      }
      if (normalizeRole(target.customClaims?.role) === 'super_admin' && disabled) {
        // still allowed for super_admin actor except last — keep simple: only super_admin
        if (req.user.role !== 'super_admin') {
          return res.status(403).json({ error: 'Only super_admin can disable a super_admin' });
        }
      }
      await auth.updateUser(target.uid, { disabled });
      await writeAudit({
        actorUid: req.user.uid,
        actorEmail: req.user.email,
        action: disabled ? 'user.disable' : 'user.enable',
        target: target.uid,
        result: 'ok',
      });
      res.json({ uid: target.uid, disabled });
    } catch (e) {
      next(e);
    }
  });

  router.get('/devices', requireAuth, requireAdmin, async (req, res, next) => {
    try {
      const snap = await getDb().collection('devices').get();
      const devices = snap.docs.map((d) => ({ id: d.id, ...d.data() }));
      res.json({ devices });
    } catch (e) {
      next(e);
    }
  });

  router.get('/policies/current', requireAuth, async (req, res, next) => {
    try {
      const snap = await getDb()
        .collection('policies')
        .orderBy('version', 'desc')
        .limit(1)
        .get();
      if (snap.empty) {
        return res.json({
          policy: null,
          status: 'none',
          note: 'No remote policy published; clients use local safe defaults.',
        });
      }
      const doc = snap.docs[0];
      res.json({ policy: { id: doc.id, ...doc.data() }, status: 'ok' });
    } catch (e) {
      next(e);
    }
  });

  router.post('/policies', requireAuth, requireAdmin, async (req, res, next) => {
    try {
      const body = req.body || {};
      const db = getDb();
      const latest = await db.collection('policies').orderBy('version', 'desc').limit(1).get();
      const version = latest.empty ? 1 : Number(latest.docs[0].data().version || 0) + 1;
      const policy = {
        version,
        screenshotEnabled: body.screenshotEnabled !== false,
        screenshotIntervalMinutes: Number(body.screenshotIntervalMinutes) || 10,
        idleThresholdMinutes: Number(body.idleThresholdMinutes) || 5,
        idleBehavior: body.idleBehavior || 'mark_idle',
        retentionDays: Number(body.retentionDays) || 30,
        sensitiveAppExclusions: Array.isArray(body.sensitiveAppExclusions)
          ? body.sensitiveAppExclusions
          : [],
        trackingPermissionsNote: body.trackingPermissionsNote || '',
        managed: true,
        updatedAt: new Date().toISOString(),
        updatedBy: req.user.uid,
      };
      const ref = await db.collection('policies').add(policy);
      await writeAudit({
        actorUid: req.user.uid,
        actorEmail: req.user.email,
        action: 'policy.publish',
        target: ref.id,
        result: 'ok',
        detail: { version },
      });
      res.status(201).json({ id: ref.id, ...policy });
    } catch (e) {
      next(e);
    }
  });

  router.get('/audit', requireAuth, requireAdmin, async (req, res, next) => {
    try {
      const events = await listAudit({ limit: Number(req.query.limit) || 50 });
      res.json({ events });
    } catch (e) {
      next(e);
    }
  });

  const signingKeyLimiter = rateLimit({
    windowMs: 60_000,
    limit: 60,
    standardHeaders: 'draft-7',
    legacyHeaders: false,
    keyGenerator: (req) => req.apiKeyHash ? `key:${req.apiKeyHash}` : `ip:${ipKeyGenerator(req.ip)}`,
    message: { error: 'Too many requests' },
  });
  router.use('/v1', requireApiKey, signingKeyLimiter);

  // Non-admin clients cannot hit privileged routes — explicit 403 probe helper for tests.
  router.post('/v1/screenshots/meta', async (req, res, next) => {
    try {
      const identity = await resolveAuthenticatedIdentity(req);
      if (identity.status) return res.status(identity.status).json({ error: identity.error });
      const backendUserId = identity.backendUserId;

      const { screenshotId, takenAt, takenDay } = req.body || {};
      if (!screenshotId || typeof screenshotId !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(screenshotId)) {
        return res.status(400).json({ error: 'Invalid screenshotId' });
      }

      let captureDate = takenDay;
      if (takenDay !== undefined && (typeof takenDay !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(takenDay))) {
        return res.status(400).json({ error: 'Invalid takenDay' });
      }
      if (!captureDate && takenAt) {
        const date = new Date(takenAt);
        if (!isNaN(date.getTime())) captureDate = date.toISOString().substring(0, 10);
      }
      if (!captureDate) captureDate = new Date().toISOString().substring(0, 10);
      if (!/^\d{4}-\d{2}-\d{2}$/.test(captureDate) || !isValidDate(captureDate)) {
        return res.status(400).json({ error: 'Invalid takenDay' });
      }
      if (req.body.contentType !== undefined && req.body.contentType !== 'image/png') {
        return res.status(400).json({ error: 'Only image/png is allowed' });
      }

      const contentLength = req.body.contentLength;
      if (contentLength !== undefined && (!Number.isInteger(contentLength) || contentLength < 1 || contentLength > 10 * 1024 * 1024)) {
        return res.status(400).json({ error: 'Invalid contentLength' });
      }

      const result = await generateScreenshotPresignedUrl({
        backendUserId,
        captureDate,
        screenshotId,
        expiresIn: Number(req.body.expiresIn) || 300,
        contentType: 'image/png',
        contentLength,
      });
      const downloadUrl = await generateScreenshotDownloadUrl({
        objectKey: result.objectKey,
        expiresIn: 600,
      });

      res.json({
        screenshotId,
        objectKey: result.objectKey,
        uploadUrl: result.uploadUrl,
        downloadUrl,
        expiresIn: result.expiresIn,
        requiredHeaders: result.requiredHeaders,
      });
    } catch (error) {
      console.error('[witrack.s3] Failed to create screenshot upload URL', {
        name: error.name,
        code: error.Code || error.code,
      });
      next(error);
    }
  });

  router.get('/v1/screenshots/url', async (req, res, next) => {
    try {
      const identity = await resolveAuthenticatedIdentity(req);
      if (identity.status) return res.status(identity.status).json({ error: identity.error });
      const objectKey = req.query.objectKey;
      if (typeof objectKey !== 'string' || objectKey.includes('..')) {
        return res.status(400).json({ error: 'Invalid objectKey' });
      }
      if (!objectKey.startsWith(`users/${identity.backendUserId}/`)) {
        return res.status(403).json({ error: 'Screenshot does not belong to this user' });
      }
      const url = await generateScreenshotDownloadUrl({ objectKey, expiresIn: 600 });
      return res.json({ objectKey, url, expiresIn: 600 });
    } catch (e) {
      return next(e);
    }
  });

  router.post('/_authz/probe-admin', requireAuth, (req, res) => {
    if (!isAdminRole(req.user.role)) {
      return res.status(403).json({ error: 'Admin role required' });
    }
    return res.json({ ok: true });
  });

  return router;
}

async function resolveAuthenticatedIdentity(req) {
  const authHeader = req.headers.authorization || '';
  const match = authHeader.match(/^Bearer\s+(.+)$/i);
  if (match) {
    try {
      const decoded = await getAuth().verifyIdToken(match[1], true);
      if (!decoded.uid || !/^[A-Za-z0-9_-]{1,64}$/.test(decoded.uid)) {
        return { status: 401, error: 'Unauthorized' };
      }
      return { backendUserId: await getScreenshotPublicUserId(decoded.uid) };
    } catch (_) {
      return { status: 401, error: 'Unauthorized' };
    }
  }

  if (!req.apiKeyAuthenticated) {
    if (process.env.APP_ENV !== 'development' || process.env.UPLOADER_ALLOW_NO_KEY !== 'true') {
      return { status: 401, error: 'Unauthorized' };
    }
  }
  const callerId = req.headers['x-backend-user-id'];
  if (typeof callerId !== 'string' || !/^[A-Za-z0-9_-]{1,64}$/.test(callerId)) {
    return { status: 400, error: 'Invalid backend user id' };
  }
  return { backendUserId: callerId };
}

function isValidDate(value) {
  const match = /^([0-9]{4})-([0-9]{2})-([0-9]{2})$/.exec(value);
  if (!match) return false;
  const date = new Date(Date.UTC(Number(match[1]), Number(match[2]) - 1, Number(match[3])));
  return date.getUTCFullYear() === Number(match[1])
    && date.getUTCMonth() === Number(match[2]) - 1
    && date.getUTCDate() === Number(match[3]);
}

function serializeUser(user) {
  return {
    uid: user.uid,
    email: user.email || null,
    displayName: user.displayName || null,
    disabled: !!user.disabled,
    emailVerified: !!user.emailVerified,
    role: normalizeRole(user.customClaims?.role),
    lastSignInTime: user.metadata?.lastSignInTime || null,
    creationTime: user.metadata?.creationTime || null,
  };
}
