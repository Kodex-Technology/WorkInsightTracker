import test from 'node:test';
import assert from 'node:assert/strict';
import express from 'express';
import { buildRouter } from '../src/routes.js';
import { deleteS3Prefix, deleteScreenshotDayFolder, generateScreenshotPresignedUrl } from '../src/s3.js';
import { createRetentionJob, isExpiredDate, readRetentionConfig } from '../src/retention.js';

process.env.APP_ENV = 'development';
process.env.UPLOADER_API_KEYS = 'test-key-40-characters-or-longer-for-safety';
process.env.AWS_REGION = 'us-east-1';
process.env.AWS_ACCESS_KEY_ID = 'test-access-key';
process.env.AWS_SECRET_ACCESS_KEY = 'test-secret-key';
process.env.AWS_S3_BUCKET = 'test-bucket';
process.env.API_BASE_URL = 'https://dev.kodextech.com/WorkInsight-Backend-PHP/api/';

async function withServer(run, options = {}) {
  const app = express();
  app.use(express.json({ limit: '64kb' }));
  app.use('/api', buildRouter(options));
  const server = app.listen(0, '127.0.0.1');
  await new Promise((resolve) => server.once('listening', resolve));
  try {
    const address = server.address();
    await run(`http://127.0.0.1:${address.port}`);
  } finally {
    await new Promise((resolve, reject) => server.close((error) => error ? reject(error) : resolve()));
  }
}

const validBody = {
  screenshotId: 'healthcheck-test',
  takenDay: '2026-12-01',
  contentType: 'image/png',
};

function makeToken(sub, exp = Math.floor(Date.now() / 1000) + 3600) {
  const encode = (value) => Buffer.from(JSON.stringify(value)).toString('base64url');
  return `${encode({ alg: 'none' })}.${encode({ sub, exp })}.unsigned-test-signature`;
}

function phpApiAccepted() {
  return async (url, options) => {
    assert.equal(url.href, 'https://dev.kodextech.com/WorkInsight-Backend-PHP/api/tracker/settings');
    assert.match(options.headers.Authorization, /^Bearer /);
    assert.equal(options.redirect, 'manual');
    return new Response('{}', {
      status: 200,
      headers: { 'content-type': 'application/json' },
    });
  };
}

test('missing key returns 401', async () => {
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/v1/screenshots/meta`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(validBody),
    });
    assert.equal(response.status, 401);
  });
});

test('wrong key returns 401', async () => {
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/v1/screenshots/meta`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-api-key': 'wrong', 'x-backend-user-id': 'healthcheck-test' },
      body: JSON.stringify(validBody),
    });
    assert.equal(response.status, 401);
  });
});

test('valid key returns a presigned URL', async () => {
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/v1/screenshots/meta`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-api-key': 'test-key-40-characters-or-longer-for-safety', 'x-backend-user-id': 'healthcheck-test' },
      body: JSON.stringify(validBody),
    });
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.equal(typeof body.uploadUrl, 'string');
    assert.match(body.uploadUrl, /^https:/);
  });
});

test('valid PHP API token returns a user-scoped presigned URL', async () => {
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/v1/screenshots/meta`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        authorization: `Bearer ${makeToken('42')}`,
      },
      body: JSON.stringify(validBody),
    });
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.match(body.objectKey, /^users\/u42\/2026-12-01\/healthcheck-test\.png$/);
  }, { fetchImpl: phpApiAccepted() });
});

test('PHP API rejection returns 401', async () => {
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/v1/screenshots/meta`, {
      method: 'POST',
      headers: { authorization: `Bearer ${makeToken('php-api-rejected')}` },
      body: JSON.stringify(validBody),
    });
    assert.equal(response.status, 401);
  }, { fetchImpl: async () => new Response('{}', { status: 403 }) });
});

test('PHP API server error returns 401', async () => {
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/v1/screenshots/meta`, {
      method: 'POST',
      headers: { authorization: `Bearer ${makeToken('php-api-error')}` },
      body: JSON.stringify(validBody),
    });
    assert.equal(response.status, 401);
  }, { fetchImpl: async () => new Response('{}', { status: 500 }) });
});

test('HTML website fallback with HTTP 200 is rejected', async () => {
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/v1/screenshots/meta`, {
      method: 'POST',
      headers: { authorization: `Bearer ${makeToken('html-fallback')}` },
      body: JSON.stringify(validBody),
    });
    assert.equal(response.status, 401);
  }, {
    fetchImpl: async () => new Response('<!DOCTYPE html>', {
      status: 200,
      headers: { 'content-type': 'text/html' },
    }),
  });
});

test('garbage Bearer token returns 401', async () => {
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/v1/screenshots/meta`, {
      method: 'POST',
      headers: { authorization: 'Bearer not-a-jwt' },
      body: JSON.stringify(validBody),
    });
    assert.equal(response.status, 401);
  }, { fetchImpl: async () => { throw new Error('must not be called'); } });
});

test('unreachable PHP API returns 503', async () => {
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/v1/screenshots/meta`, {
      method: 'POST',
      headers: { authorization: `Bearer ${makeToken('php-api-down')}` },
      body: JSON.stringify(validBody),
    });
    assert.equal(response.status, 503);
  }, { fetchImpl: async () => { throw new Error('offline'); } });
});

test('expired token returns 401 without contacting the PHP API', async () => {
  let called = false;
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/v1/screenshots/meta`, {
      method: 'POST',
      headers: { authorization: `Bearer ${makeToken('expired', 1)}` },
      body: JSON.stringify(validBody),
    });
    assert.equal(response.status, 401);
    assert.equal(called, false);
  }, { fetchImpl: async () => { called = true; return new Response('{}', { status: 200 }); } });
});

test('Bearer identity ignores a spoofed backend user id', async () => {
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/v1/screenshots/meta`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        authorization: `Bearer ${makeToken('trusted-user')}`,
        'x-backend-user-id': 'attacker',
      },
      body: JSON.stringify({ ...validBody, backendUserId: 'body-attacker' }),
    });
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.match(body.objectKey, /^users\/utrusted-user\//);
  }, { fetchImpl: phpApiAccepted() });
});

test('PHP API user cannot request another user screenshot URL', async () => {
  await withServer(async (baseUrl) => {
    const response = await fetch(
      `${baseUrl}/api/v1/screenshots/url?objectKey=${encodeURIComponent('users/uother/2026-12-01/screenshot.png')}`,
      { headers: { authorization: `Bearer ${makeToken('owner')}` } },
    );
    assert.equal(response.status, 403);
  }, { fetchImpl: phpApiAccepted() });
});

test('spoofed backend user id without a key returns 401', async () => {
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/v1/screenshots/meta`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-backend-user-id': 'spoofed-user' },
      body: JSON.stringify(validBody),
    });
    assert.equal(response.status, 401);
  });
});

test('bad user id and path traversal return 400', async () => {
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/v1/screenshots/meta`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-api-key': 'test-key-40-characters-or-longer-for-safety', 'x-backend-user-id': '../bad/id' },
      body: JSON.stringify(validBody),
    });
    assert.equal(response.status, 400);
  });
});

test('over-limit expiresIn is clamped', async () => {
  const result = await generateScreenshotPresignedUrl({
    backendUserId: 'healthcheck-test',
    captureDate: '2026-12-01',
    screenshotId: 'clamp-test',
    expiresIn: 9999,
    contentType: 'image/png',
  });
  assert.equal(result.expiresIn, 300);
});

function fakeS3(objects, { pageSize = 1000, failListPrefixes = [], failDeletePrefixes = [], partialKeys = [] } = {}) {
  const sent = [];
  return {
    sent,
    async send(command) {
      const name = command.constructor.name;
      const input = command.input;
      sent.push({ name, input });
      if (name === 'ListObjectsV2Command') {
        if (failListPrefixes.includes(input.Prefix)) throw new Error('S3 list failed');
        const entries = new Map();
        for (const key of objects.filter((k) => k.startsWith(input.Prefix))) {
          const slash = input.Delimiter ? key.indexOf(input.Delimiter, input.Prefix.length) : -1;
          if (slash !== -1) {
            const prefix = key.slice(0, slash + 1);
            entries.set(prefix, { Prefix: prefix });
          } else {
            entries.set(key, { Key: key });
          }
        }
        const remaining = [...entries.keys()].sort().filter((key) => !input.ContinuationToken || key > input.ContinuationToken);
        const page = remaining.slice(0, Math.min(pageSize, input.MaxKeys || 1000));
        const isTruncated = remaining.length > page.length;
        return {
          Contents: page.map((key) => entries.get(key)).filter((entry) => entry.Key),
          CommonPrefixes: page.map((key) => entries.get(key)).filter((entry) => entry.Prefix),
          IsTruncated: isTruncated,
          NextContinuationToken: isTruncated ? page.at(-1) : undefined,
        };
      }
      if (name === 'DeleteObjectsCommand') {
        if (input.Delete.Objects.some(({ Key }) => failDeletePrefixes.some((prefix) => Key.startsWith(prefix)))) {
          throw new Error('S3 delete failed');
        }
        const Errors = [];
        for (const { Key } of input.Delete.Objects) {
          if (partialKeys.includes(Key)) Errors.push({ Key, Code: 'AccessDenied' });
          else if (objects.includes(Key)) objects.splice(objects.indexOf(Key), 1);
        }
        return { Errors };
      }
      throw new Error(`unexpected ${name}`);
    },
  };
}

const deleteHeaders = {
  'content-type': 'application/json',
  'x-api-key': 'test-key-40-characters-or-longer-for-safety',
};

test('delete-day removes only that user and date folder', async () => {
  const objects = [
    'users/u187/2026-12-08/a.png',
    'users/u187/2026-12-08/b.png',
    'users/u187/2026-12-09/c.png',
    'users/u18/2026-12-08/d.png',
    'users/u1870/2026-12-08/e.png',
  ];
  const s3Client = fakeS3(objects);
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/admin/screenshots/delete-day`, {
      method: 'POST',
      headers: deleteHeaders,
      body: JSON.stringify({ userId: 187, date: '2026-12-08' }),
    });
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.equal(body.success, true);
    assert.equal(body.userId, 'u187');
    assert.equal(body.deletedCount, 2);
  }, { s3Client });
  assert.deepEqual(objects, [
    'users/u187/2026-12-09/c.png',
    'users/u18/2026-12-08/d.png',
    'users/u1870/2026-12-08/e.png',
  ]);
});

test('delete-day accepts u-prefixed ids and is idempotent', async () => {
  const s3Client = fakeS3([]);
  await withServer(async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/admin/screenshots/delete-day`, {
      method: 'POST',
      headers: deleteHeaders,
      body: JSON.stringify({ userId: 'u187', date: '2026-12-08' }),
    });
    assert.equal(response.status, 200);
    assert.equal((await response.json()).deletedCount, 0);
  }, { s3Client });
});

test('delete-day requires the API key and rejects Bearer tokens', async () => {
  const s3Client = fakeS3(['users/u187/2026-12-08/a.png']);
  await withServer(async (baseUrl) => {
    const noKey = await fetch(`${baseUrl}/api/admin/screenshots/delete-day`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ userId: 187, date: '2026-12-08' }),
    });
    assert.equal(noKey.status, 401);
    const bearer = await fetch(`${baseUrl}/api/admin/screenshots/delete-day`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', authorization: `Bearer ${makeToken('187')}` },
      body: JSON.stringify({ userId: 187, date: '2026-12-08' }),
    });
    assert.equal(bearer.status, 401);
  }, { s3Client, fetchImpl: phpApiAccepted() });
  assert.equal(s3Client.sent.length, 0);
});

test('delete-day validates userId and date', async () => {
  const s3Client = fakeS3([]);
  await withServer(async (baseUrl) => {
    for (const body of [
      { userId: '../x', date: '2026-12-08' },
      { userId: '187/..', date: '2026-12-08' },
      { userId: '', date: '2026-12-08' },
      { userId: 187, date: '2026-13-40' },
      { userId: 187, date: '2026-12-8' },
      { userId: 187 },
      {},
    ]) {
      const response = await fetch(`${baseUrl}/api/admin/screenshots/delete-day`, {
        method: 'POST',
        headers: deleteHeaders,
        body: JSON.stringify(body),
      });
      assert.equal(response.status, 400, JSON.stringify(body));
    }
  }, { s3Client });
  assert.equal(s3Client.sent.length, 0);
});

const retentionToday = new Date('2026-12-22T23:59:59.999Z');

function retentionFixture(objects = [], { env = {}, s3 = {}, ...options } = {}) {
  const client = fakeS3(objects, s3);
  const logs = [];
  const audits = [];
  const job = createRetentionJob({
    config: readRetentionConfig(env),
    client,
    now: () => retentionToday,
    logger: {
      log: (line) => logs.push(line),
      warn: (line) => logs.push(line),
      error: (line) => logs.push(line),
    },
    audit: async (event) => { audits.push(event); },
    ...options,
  });
  return { job, client, logs, audits };
}

test('retention compares real UTC calendar days at the exact boundary', () => {
  assert.equal(isExpiredDate('2026-11-13', retentionToday, 40), false);
  assert.equal(isExpiredDate('2026-11-12', retentionToday, 40), true);
  assert.equal(isExpiredDate('2026-12-22', retentionToday, 40), false);
  assert.equal(isExpiredDate('2026-12-23', retentionToday, 40), false);
  assert.equal(isExpiredDate('2025-12-01', new Date('2026-01-10T00:00:00Z'), 40), true);
  assert.equal(isExpiredDate('2025-12-02', new Date('2026-01-10T23:59:59Z'), 40), false);
  assert.equal(isExpiredDate('2024-01-31', new Date('2024-03-11T00:00:00Z'), 40), true);
  assert.equal(isExpiredDate('2024-02-01', new Date('2024-03-11T00:00:00Z'), 40), false);
  assert.equal(isExpiredDate('2024-02-29', retentionToday, 40), true);
  for (const date of ['2026-02-29', '2026-02-30', '2026-04-31', '2026-13-01', '2026-00-01', '2026-01-00', '2026-1-01', 'bad', null]) {
    assert.equal(isExpiredDate(date, retentionToday, 40), false, String(date));
  }
});

test('retention validates days and caps, refusing unsafe configurations without S3 calls', async () => {
  for (const value of ['6', '0', '-40', '40.5', 'not-a-number', '3651', '', 'Infinity']) {
    const { job, client, logs, audits } = retentionFixture([], { env: { RETENTION_DAYS: value } });
    const result = await job.run({ dryRun: false });
    assert.match(result.error, /RETENTION_DAYS/);
    assert.equal(client.sent.length, 0);
    assert.ok(logs.some((line) => line.includes('run_failed')));
    assert.equal(audits.length, 1);
    assert.equal(job.status().running, false);
  }
  for (const days of ['7', '40', '3650']) {
    assert.equal(readRetentionConfig({ RETENTION_DAYS: days }).error, undefined);
  }
  for (const cap of ['0', '-1', '1.5', 'bad']) {
    assert.match(readRetentionConfig({ RETENTION_MAX_FOLDERS_PER_RUN: cap }).error, /MAX_FOLDERS/);
  }
});

test('retention discovers all users and dates with paginated delimiters, leaving unknown and loose keys untouched', async () => {
  const expired = [
    'users/u187/2026-11-12/a.png',
    'users/u187/2026-11-12/nested/b.png',
    'users/u18/2026-01-01/a.png',
    'users/legacy-user_2/2020-02-29/old.png',
  ];
  const kept = [
    'outside/u187/2026-01-01/a.png',
    'users/bad.user/2026-01-01/a.png',
    `users/${'a'.repeat(65)}/2026-01-01/a.png`,
    'users//2026-01-01/a.png',
    'users/u187/2026-11-13/recent.png',
    'users/u187/2027-01-01/future.png',
    'users/u18/2026-11-13/other-user.png',
    'users/u187/2026-02-30/invalid.png',
    'users/u187/2026-2-01/invalid.png',
    'users/u187/unknown/a.png',
    'users/u187/2026-01-01.png',
    'users/loose.png',
  ];
  const objects = [...expired, ...kept];
  const { job, client, logs, audits } = retentionFixture(objects, { s3: { pageSize: 1 } });
  const result = await job.run({ dryRun: false });
  assert.deepEqual(objects, kept);
  assert.equal(result.scannedUsers, 3);
  assert.equal(result.expiredFolders, 3);
  assert.equal(result.deletedObjects, 4);
  assert.equal(result.failedFolders, 0);
  assert.equal(audits.length, 1);
  assert.equal(audits[0].action, 'screenshots.retention');
  assert.equal(job.status().lastRun, result);
  assert.ok(logs.some((line) => line.startsWith('[retention] run_done dryRun=false')));
  assert.equal(logs.filter((line) => line.startsWith('[retention] deleted ')).length, 3);
  assert.ok(!logs.some((line) => line.includes('.png')));
  for (const { input } of client.sent.filter(({ name }) => name === 'ListObjectsV2Command')) {
    assert.ok(input.Prefix.startsWith('users/'));
    if (!input.Delimiter) assert.match(input.Prefix, /^users\/[A-Za-z0-9_-]{1,64}\/\d{4}-\d{2}-\d{2}\/$/);
    else assert.equal(input.Delimiter, '/');
  }
  for (const prefix of ['users/', 'users/u187/', 'users/u187/2026-11-12/']) {
    assert.ok(client.sent.some(({ input }) => input.Prefix === prefix && input.ContinuationToken));
  }
});

test('retention dry-run defaults safe and logs counts plus only the first 20 folders', async () => {
  const objects = Array.from({ length: 25 }, (_, i) => `users/u187/2025-01-${String(i + 1).padStart(2, '0')}/a.png`);
  const { job, client, logs } = retentionFixture(objects);
  const result = await job.run();
  assert.equal(result.dryRun, true);
  assert.equal(result.expiredFolders, 25);
  assert.equal(result.deletedObjects, 0);
  assert.equal(objects.length, 25);
  assert.ok(!client.sent.some(({ name }) => name === 'DeleteObjectsCommand'));
  assert.ok(client.sent.every(({ input }) => input.Delimiter === '/'));
  assert.ok(logs.includes('[retention] would_delete user=u187 folders=25'));
  const preview = logs.find((line) => line.startsWith('[retention] would_delete firstFolders='));
  assert.equal(JSON.parse(preview.split('firstFolders=')[1]).length, 20);
  for (const value of [undefined, 'true', 'FALSE', 'False', '0', '']) {
    assert.equal(readRetentionConfig({ RETENTION_DRY_RUN: value }).dryRun, true);
  }
  assert.equal(readRetentionConfig({ RETENTION_DRY_RUN: 'false' }).dryRun, false);
});

test('retention cap truncates and subsequent runs pick up remaining folders', async () => {
  const objects = ['users/u18/2020-01-01/a.png', 'users/u187/2020-01-01/b.png', 'users/u187/2020-01-02/c.png'];
  const { job, logs } = retentionFixture(objects, { env: { RETENTION_MAX_FOLDERS_PER_RUN: '1' } });
  const first = await job.run({ dryRun: false });
  assert.equal(first.truncated, true);
  assert.equal(first.expiredFolders, 1);
  assert.equal(objects.length, 2);
  assert.ok(logs.some((line) => line.includes('next run continues')));
  await job.run({ dryRun: false });
  await job.run({ dryRun: false });
  assert.equal(objects.length, 0);
  assert.equal((await job.run({ dryRun: false })).truncated, false);
});

test('retention counts failed folders and users and continues after S3 and partial delete errors', async () => {
  const objects = [
    'users/a/2020-01-01/a.png',
    'users/b/2020-01-01/b.png',
    'users/b/2020-01-02/b.png',
    'users/c/2020-01-01/c.png',
    'users/c/2020-01-01/d.png',
    'users/d/2020-01-01/d.png',
    'users/e/2020-01-01/e.png',
  ];
  const { job, logs } = retentionFixture(objects, {
    s3: {
      pageSize: 1,
      failListPrefixes: ['users/a/', 'users/b/2020-01-01/'],
      failDeletePrefixes: ['users/b/2020-01-02/'],
      partialKeys: ['users/c/2020-01-01/c.png'],
    },
    audit: async () => { throw new Error('audit unavailable'); },
  });
  const result = await job.run({ dryRun: false });
  assert.equal(result.failedUsers, 1);
  assert.equal(result.failedFolders, 3);
  assert.equal(result.deletedObjects, 3);
  assert.equal(result.expiredFolders, 5);
  assert.equal(objects.length, 4);
  assert.equal(job.status().running, false);
  assert.ok(logs.includes('[retention] audit_failed'));
  assert.ok(!logs.some((line) => line.includes('.png')));
});

test('retention releases the lock and records root discovery failures', async () => {
  const { job } = retentionFixture([], { s3: { failListPrefixes: ['users/'] } });
  assert.equal((await job.run()).error, 'S3 discovery failed');
  assert.equal(job.status().running, false);
  assert.equal((await job.run()).error, 'S3 discovery failed');
});

test('two simultaneous retention runs never overlap', async () => {
  let release;
  const blocked = new Promise((resolve) => { release = resolve; });
  let calls = 0;
  const { job, audits } = retentionFixture([], {
    client: { async send() { calls++; await blocked; return {}; } },
  });
  const first = job.run();
  assert.equal(job.status().running, true);
  assert.deepEqual(await job.run({ dryRun: false }), { error: 'already running' });
  assert.equal(calls, 1);
  release();
  await first;
  assert.equal(audits.length, 1);
  assert.equal(job.status().running, false);
});

test('shared deletion helper paginates, batches at 1000, reports errors and keeps strict delete-day validation', async () => {
  const prefix = 'users/legacy-user/2020-01-01/';
  const objects = Array.from({ length: 2005 }, (_, i) => `${prefix}${String(i).padStart(4, '0')}.png`);
  const failedKey = objects[1001];
  const client = fakeS3(objects, { partialKeys: [failedKey] });
  const result = await deleteS3Prefix({ prefix, client });
  assert.equal(result.deletedCount, 2004);
  assert.deepEqual(result.failed, [{ key: failedKey, code: 'AccessDenied' }]);
  assert.deepEqual(objects, [failedKey]);
  assert.deepEqual(client.sent.filter(({ name }) => name === 'DeleteObjectsCommand').map(({ input }) => input.Delete.Objects.length), [1000, 1000, 5]);
  await assert.rejects(deleteScreenshotDayFolder({ backendUserId: 'legacy-user', captureDate: '2020-01-01', client }), /Invalid parameters/);
  for (const unsafe of ['users/', 'outside/u1/2020-01-01/', 'users/u1/2020-01-01', 'users/../2020-01-01/']) {
    await assert.rejects(deleteS3Prefix({ prefix: unsafe, client }), /Invalid S3 deletion prefix/);
  }
});

test('retention reports objects already deleted if a later page fails', async () => {
  const objects = ['users/u1/2020-01-01/a.png', 'users/u1/2020-01-01/b.png', 'users/u2/2020-01-01/c.png'];
  const client = fakeS3(objects, { pageSize: 1 });
  const send = client.send;
  client.send = async (command) => {
    if (command.input.Prefix === 'users/u1/2020-01-01/' && command.input.ContinuationToken) throw new Error('later page failed');
    return send(command);
  };
  const { job } = retentionFixture(objects, { client });
  const summary = await job.run({ dryRun: false });
  assert.equal(summary.deletedObjects, 2);
  assert.equal(summary.failedFolders, 1);
  assert.deepEqual(objects, ['users/u1/2020-01-01/b.png']);
});

test('retention routes require API key, default to dry-run and expose status and last summary', async () => {
  const objects = ['users/u187/2020-01-01/a.png'];
  const { job } = retentionFixture(objects, { env: { RETENTION_DRY_RUN: 'false' } });
  await withServer(async (baseUrl) => {
    for (const [path, method] of [['run', 'POST'], ['status', 'GET']]) {
      for (const headers of [{}, { authorization: `Bearer ${makeToken('187')}` }]) {
        assert.equal((await fetch(`${baseUrl}/api/admin/retention/${path}`, { method, headers })).status, 401);
      }
    }
    const initial = await fetch(`${baseUrl}/api/admin/retention/status`, { headers: deleteHeaders });
    assert.equal(initial.status, 200);
    const status = await initial.json();
    assert.equal(status.config.enabled, false);
    assert.equal(status.config.cron, '30 3 * * *');
    assert.equal(status.config.tz, 'Asia/Karachi');
    assert.equal(status.config.days, 40);
    assert.equal(status.config.dryRun, false);
    assert.equal(status.lastRun, null);
    for (const body of [undefined, {}, { dryRun: true }]) {
      const response = await fetch(`${baseUrl}/api/admin/retention/run`, {
        method: 'POST', headers: deleteHeaders, body: body === undefined ? undefined : JSON.stringify(body),
      });
      assert.equal(response.status, 200);
      assert.equal((await response.json()).dryRun, true);
      assert.equal(objects.length, 1);
    }
    for (const dryRun of ['false', null, 0]) {
      assert.equal((await fetch(`${baseUrl}/api/admin/retention/run`, {
        method: 'POST', headers: deleteHeaders, body: JSON.stringify({ dryRun }),
      })).status, 400);
    }
    const deletion = await fetch(`${baseUrl}/api/admin/retention/run`, {
      method: 'POST', headers: deleteHeaders, body: '{"dryRun":false}',
    });
    assert.equal(deletion.status, 200);
    const summary = await deletion.json();
    assert.equal(summary.deletedObjects, 1);
    assert.equal(summary.dryRun, false);
    assert.equal(objects.length, 0);
    const after = await (await fetch(`${baseUrl}/api/admin/retention/status`, { headers: deleteHeaders })).json();
    assert.deepEqual(after.lastRun, summary);
    assert.equal(typeof summary.startedAt, 'string');
    assert.equal(typeof summary.finishedAt, 'string');
    assert.equal(typeof summary.durationMs, 'number');
  }, { retentionJob: job });
});

test('retention routes are rate limited', async () => {
  await withServer(async (baseUrl) => {
    for (let i = 0; i < 20; i++) {
      assert.equal((await fetch(`${baseUrl}/api/admin/retention/status`, { headers: deleteHeaders })).status, 200);
    }
    assert.equal((await fetch(`${baseUrl}/api/admin/retention/run`, { method: 'POST', headers: deleteHeaders })).status, 429);
  }, { retentionJob: retentionFixture().job });
});

test('retention scheduler is opt-in, validates cron and timezone, and never runs at startup', async () => {
  const disabled = retentionFixture();
  disabled.job.start();
  assert.ok(disabled.logs.includes('[retention] disabled'));
  assert.equal(disabled.client.sent.length, 0);
  for (const env of [
    { RETENTION_CRON: 'invalid cron' },
    { RETENTION_CRON: '' },
    { RETENTION_TZ: 'not/a/timezone' },
    { RETENTION_DAYS: '6' },
  ]) {
    let scheduled = 0;
    const { default: cron } = await import('node-cron');
    const { job, logs, client } = retentionFixture([], {
      env: { RETENTION_ENABLED: 'true', ...env },
      scheduler: { validate: cron.validate, schedule() { scheduled++; } },
    });
    assert.doesNotThrow(() => job.start());
    assert.equal(scheduled, 0);
    assert.equal(client.sent.length, 0);
    assert.ok(logs.some((line) => line.includes('not scheduled')));
  }
  let callback;
  let scheduled = 0;
  const { job, client, logs } = retentionFixture([], {
    env: { RETENTION_ENABLED: 'true' },
    scheduler: {
      validate: () => true,
      schedule(expression, handler, options) {
        scheduled++;
        assert.equal(expression, '30 3 * * *');
        assert.deepEqual(options, { timezone: 'Asia/Karachi' });
        callback = handler;
        return { stop() {} };
      },
    },
  });
  job.start();
  job.start();
  assert.equal(scheduled, 1);
  assert.equal(client.sent.length, 0);
  assert.ok(logs.includes('[retention] scheduled cron=30 3 * * * tz=Asia/Karachi days=40 dryRun=true'));
  await callback();
  assert.equal(client.sent.length, 1);
  assert.equal(job.status().lastRun.dryRun, true);
});
