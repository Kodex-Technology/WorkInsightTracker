import cron from 'node-cron';
import { ListObjectsV2Command } from '@aws-sdk/client-s3';
import { deleteS3Prefix, getS3Client } from './s3.js';
import { writeAudit } from './audit.js';

const userPattern = /^[A-Za-z0-9_-]{1,64}$/;
const datePattern = /^\d{4}-\d{2}-\d{2}$/;
const dayMs = 86_400_000;

export function readRetentionConfig(env = process.env) {
  const days = Number(env.RETENTION_DAYS ?? 40);
  const maxFoldersPerRun = Number(env.RETENTION_MAX_FOLDERS_PER_RUN ?? 2000);
  let error;
  if (!Number.isInteger(days) || days < 7 || days > 3650) {
    error = 'RETENTION_DAYS must be an integer between 7 and 3650';
  } else if (!Number.isSafeInteger(maxFoldersPerRun) || maxFoldersPerRun < 1) {
    error = 'RETENTION_MAX_FOLDERS_PER_RUN must be a positive safe integer';
  }
  return {
    enabled: env.RETENTION_ENABLED === 'true',
    cron: env.RETENTION_CRON ?? '30 3 * * *',
    tz: env.RETENTION_TZ ?? 'Asia/Karachi',
    days: Number.isFinite(days) ? days : null,
    dryRun: env.RETENTION_DRY_RUN !== 'false',
    maxFoldersPerRun: Number.isFinite(maxFoldersPerRun) ? maxFoldersPerRun : null,
    ...(error ? { error } : {}),
  };
}

export function isExpiredDate(date, today, days) {
  if (typeof date !== 'string' || !datePattern.test(date)) return false;
  const timestamp = Date.parse(`${date}T00:00:00.000Z`);
  if (!Number.isFinite(timestamp) || new Date(timestamp).toISOString().slice(0, 10) !== date) return false;
  const todayTimestamp = Date.parse(`${today.toISOString().slice(0, 10)}T00:00:00.000Z`);
  return todayTimestamp - timestamp >= days * dayMs;
}

async function* childFolders({ prefix, pattern, client }) {
  let token;
  do {
    const page = await client.send(new ListObjectsV2Command({
      Bucket: process.env.AWS_S3_BUCKET,
      Prefix: prefix,
      Delimiter: '/',
      MaxKeys: 1000,
      ContinuationToken: token,
    }));
    for (const entry of page.CommonPrefixes || []) {
      if (typeof entry.Prefix !== 'string' || !entry.Prefix.startsWith(prefix) || !entry.Prefix.endsWith('/')) continue;
      const name = entry.Prefix.slice(prefix.length, -1);
      if (pattern.test(name)) yield name;
    }
    token = page.IsTruncated ? page.NextContinuationToken : undefined;
    if (page.IsTruncated && !token) throw new Error('Missing S3 continuation token');
  } while (token);
}

export function createRetentionJob({
  config = readRetentionConfig(),
  client,
  logger = console,
  audit = writeAudit,
  now = () => new Date(),
  scheduler = cron,
} = {}) {
  let running = false;
  let lastRun = null;
  let task;

  async function run({ dryRun = config.dryRun } = {}) {
    if (running) {
      logger.warn('[retention] already running');
      return { error: 'already running' };
    }
    running = true;
    const started = Date.now();
    const today = now();
    const summary = {
      startedAt: today.toISOString(),
      finishedAt: null,
      dryRun: dryRun !== false,
      scannedUsers: 0,
      scannedFolders: 0,
      expiredFolders: 0,
      deletedObjects: 0,
      failedFolders: 0,
      failedUsers: 0,
      truncated: false,
      durationMs: 0,
    };
    const preview = [];
    try {
      if (config.error) throw new Error(config.error);
      if (!process.env.AWS_S3_BUCKET) throw new Error('AWS_S3_BUCKET is not configured');
      const s3 = client ?? getS3Client();
      users: for await (const user of childFolders({ prefix: 'users/', pattern: userPattern, client: s3 })) {
        summary.scannedUsers++;
        let expiredForUser = 0;
        try {
          for await (const date of childFolders({ prefix: `users/${user}/`, pattern: datePattern, client: s3 })) {
            summary.scannedFolders++;
            if (!isExpiredDate(date, today, config.days)) continue;
            const prefix = `users/${user}/${date}/`;
            if (!userPattern.test(user) || !datePattern.test(date) || !prefix.startsWith('users/') || !prefix.endsWith('/')) {
              throw new Error('Unsafe retention prefix');
            }
            summary.expiredFolders++;
            expiredForUser++;
            if (summary.dryRun) {
              if (preview.length < 20) preview.push(prefix);
            } else {
              try {
                const result = await deleteS3Prefix({ prefix, client: s3 });
                summary.deletedObjects += result.deletedCount;
                if (result.failed.length) {
                  summary.failedFolders++;
                  logger.error(`[retention] folder_failed prefix=${prefix} failedObjects=${result.failed.length}`);
                }
                logger.log(`[retention] deleted prefix=${prefix} objects=${result.deletedCount}`);
              } catch (error) {
                summary.deletedObjects += error.deletedCount ?? 0;
                summary.failedFolders++;
                logger.error(`[retention] folder_failed prefix=${prefix}`);
                if (error.deletedCount) logger.log(`[retention] deleted prefix=${prefix} objects=${error.deletedCount}`);
              }
            }
            if (summary.expiredFolders >= config.maxFoldersPerRun) {
              summary.truncated = true;
              break;
            }
          }
        } catch {
          summary.failedUsers++;
          logger.error(`[retention] user_failed user=${user}`);
        }
        if (summary.dryRun) logger.log(`[retention] would_delete user=${user} folders=${expiredForUser}`);
        if (summary.truncated) break users;
      }
    } catch (error) {
      summary.error = config.error || (process.env.AWS_S3_BUCKET ? 'S3 discovery failed' : 'AWS_S3_BUCKET is not configured');
      logger.error(`[retention] run_failed reason=${summary.error}`, {
        name: error.name,
        code: error.Code || error.code,
        status: error.$metadata?.httpStatusCode,
      });
    } finally {
      if (summary.dryRun) logger.log(`[retention] would_delete firstFolders=${JSON.stringify(preview)}`);
      if (summary.truncated) logger.warn('[retention] folder limit reached; next run continues remaining folders');
      summary.finishedAt = now().toISOString();
      summary.durationMs = Date.now() - started;
      logger.log(`[retention] run_done dryRun=${summary.dryRun} users=${summary.scannedUsers} folders=${summary.scannedFolders} expired=${summary.expiredFolders} deletedObjects=${summary.deletedObjects} failed=${summary.failedFolders} truncated=${summary.truncated} durationMs=${summary.durationMs}`);
      try {
        await audit({
          actorUid: 'system:retention',
          action: 'screenshots.retention',
          target: 'users/',
          result: summary.error ? 'error' : summary.failedFolders || summary.failedUsers ? 'partial' : 'ok',
          detail: { ...summary },
        });
      } catch {
        logger.error('[retention] audit_failed');
      } finally {
        lastRun = summary;
        running = false;
      }
    }
    return summary;
  }

  function start() {
    if (task) return task;
    if (!config.enabled) {
      logger.log('[retention] disabled');
      return;
    }
    if (config.error) {
      logger.error(`[retention] not scheduled: ${config.error}`);
      return;
    }
    try {
      if (!scheduler.validate(config.cron)) {
        logger.error('[retention] not scheduled: invalid RETENTION_CRON');
        return;
      }
      // The scheduler's timezone controls wake-up time, not the UTC retention boundary.
      new Intl.DateTimeFormat('en-US', { timeZone: config.tz });
      task = scheduler.schedule(config.cron, async () => {
        try {
          await run();
        } catch {
          logger.error('[retention] scheduled_run_failed');
        }
      }, { timezone: config.tz });
      logger.log(`[retention] scheduled cron=${config.cron} tz=${config.tz} days=${config.days} dryRun=${config.dryRun}`);
      return task;
    } catch {
      logger.error('[retention] not scheduled: invalid timezone or scheduler failure');
    }
  }

  return {
    run,
    start,
    status: () => ({ config: { ...config }, running, lastRun }),
  };
}
