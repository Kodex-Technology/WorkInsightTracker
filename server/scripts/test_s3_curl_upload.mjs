import dotenv from 'dotenv';
import { existsSync } from 'node:fs';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { spawnSync } from 'node:child_process';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(scriptDir, '../..');
const envPath = path.join(repoRoot, '.env');
const testFilePath = path.join(repoRoot, 'server/test.txt');

function curlConfigValue(value) {
  if (/[\r\n]/.test(value)) {
    throw new Error('S3 curl config values must not contain newlines.');
  }
  return `"${value.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"`;
}

async function main() {
  if (!existsSync(envPath)) {
    throw new Error(`Repository-root .env not found at ${envPath}.`);
  }

  dotenv.config({ path: envPath, override: true });

  const requiredVariables = [
    'AWS_REGION',
    'AWS_ACCESS_KEY_ID',
    'AWS_SECRET_ACCESS_KEY',
    'AWS_S3_BUCKET',
  ];
  const missingVariables = requiredVariables.filter((name) => !process.env[name]);
  if (missingVariables.length > 0) {
    throw new Error(`Missing ${missingVariables.join(', ')} in ${envPath}.`);
  }
  if (!existsSync(testFilePath)) {
    throw new Error(`S3 test file not found at ${testFilePath}.`);
  }

  const region = process.env.AWS_REGION;
  const bucket = process.env.AWS_S3_BUCKET;
  const key = 'test-uploads/test.txt';
  const url = `https://s3.${region}.amazonaws.com/${bucket}/${key}`;
  const credentials = `${process.env.AWS_ACCESS_KEY_ID}:${process.env.AWS_SECRET_ACCESS_KEY}`;
  console.log(`Using AWS region ${region}, bucket ${bucket}, key ${key}.`,credentials);
  const configLines = [
    `aws-sigv4 = ${curlConfigValue(`aws:amz:${region}:s3`)}`,
    `user = ${curlConfigValue(credentials)}`,
    `upload-file = ${curlConfigValue(testFilePath)}`,
    `url = ${curlConfigValue(url)}`,
    'header = "Content-Type: text/plain"',
    'header = "x-amz-server-side-encryption: AES256"',
  ];
  if (process.env.AWS_SESSION_TOKEN) {
    configLines.push(
      `header = ${curlConfigValue(`x-amz-security-token: ${process.env.AWS_SESSION_TOKEN}`)}`,
    );
  }

  const tempDir = await mkdtemp(path.join(os.tmpdir(), 'witrack-s3-curl-'));
  const configPath = path.join(tempDir, 'curl.conf');
  const responsePath = path.join(tempDir, 'response.xml');

  try {
    await writeFile(configPath, `${configLines.join('\n')}\n`, {
      encoding: 'utf8',
      mode: 0o600,
      flag: 'wx',
    });

    console.log(`Uploading ${testFilePath} to s3://${bucket}/${key} with curl.`);
    const result = spawnSync(
      'curl',
      [
        '--silent',
        '--show-error',
        '--fail-with-body',
        '--output',
        responsePath,
        '--write-out',
        '%{http_code}',
        '--config',
        configPath,
      ],
      { encoding: 'utf8', maxBuffer: 1024 * 1024 },
    );
    if (result.error) {
      throw new Error(`Could not run curl: ${result.error.message}`);
    }
    if (result.stderr) process.stderr.write(result.stderr);
    const httpStatus = Number(result.stdout.trim());
    if (result.status !== 0 || httpStatus < 200 || httpStatus >= 300) {
      const responseBody = existsSync(responsePath)
        ? await readFile(responsePath, 'utf8')
        : '';
      const errorDetails = {
        httpStatusCode: Number.isNaN(httpStatus) ? null : httpStatus,
        curlExitCode: result.status,
        code: xmlValue(responseBody, 'Code'),
        message: xmlValue(responseBody, 'Message'),
        requestId: xmlValue(responseBody, 'RequestId'),
      };
      console.error('curl upload failed:', errorDetails);
      if (errorDetails.code === 'SignatureDoesNotMatch') {
        console.error(
          'Check that the access/secret keys are a matching pair, the configured region is correct, and the system clock is accurate.',
        );
      }
      process.exitCode = 1;
      return;
    }

    console.log(`curl upload succeeded: s3://${bucket}/${key}`);
  } finally {
    await rm(tempDir, { recursive: true, force: true });
  }
}

function xmlValue(xml, element) {
  const match = xml.match(new RegExp(`<${element}>([^<]*)</${element}>`));
  return match?.[1] ?? null;
}

main().catch((error) => {
  console.error('S3 curl upload test failed:', error.message);
  process.exitCode = 1;
});
