import test from 'node:test';
import assert from 'node:assert/strict';
import express from 'express';
import { buildRouter } from '../src/routes.js';
import { generateScreenshotPresignedUrl } from '../src/s3.js';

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

function fakeS3(objects) {
  const sent = [];
  return {
    sent,
    async send(command) {
      const name = command.constructor.name;
      const input = command.input;
      sent.push({ name, input });
      if (name === 'ListObjectsV2Command') {
        const keys = objects.filter((k) => k.startsWith(input.Prefix));
        return { Contents: keys.map((Key) => ({ Key })), IsTruncated: false };
      }
      if (name === 'DeleteObjectsCommand') {
        for (const { Key } of input.Delete.Objects) objects.splice(objects.indexOf(Key), 1);
        return {};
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
