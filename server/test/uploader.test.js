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

async function withServer(run) {
  const app = express();
  app.use(express.json({ limit: '64kb' }));
  app.use('/api', buildRouter());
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
