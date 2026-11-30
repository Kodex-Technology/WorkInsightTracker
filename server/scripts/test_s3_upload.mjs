import { PutObjectCommand, S3Client } from '@aws-sdk/client-s3';
import dotenv from 'dotenv';
import { existsSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(scriptDir, '../..');
const envPath = path.join(repoRoot, '.env');
const imagePath = path.join(repoRoot, 'demo-images/icon.png');

if (!existsSync(envPath)) {
  console.error(`S3 upload test cannot run: repository-root .env not found at ${envPath}.`);
  process.exit(1);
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
  console.error(
    `S3 upload test cannot run. Missing ${missingVariables.join(', ')} in ${envPath}.`,
  );
  process.exitCode = 1;
} else {
  const bucket = process.env.AWS_S3_BUCKET;
  const region = process.env.AWS_REGION;
  const key = 'demo-images/icon.png';
  let client;

  try {
    const body = await readFile(imagePath);
    client = new S3Client({
      region,
      credentials: {
        accessKeyId: process.env.AWS_ACCESS_KEY_ID,
        secretAccessKey: process.env.AWS_SECRET_ACCESS_KEY,
        ...(process.env.AWS_SESSION_TOKEN
          ? { sessionToken: process.env.AWS_SESSION_TOKEN }
          : {}),
      },
    });

    console.log(`Uploading ${imagePath} to s3://${bucket}/${key} (${body.length} bytes).`);
    await client.send(new PutObjectCommand({
      Bucket: bucket,
      Key: key,
      Body: body,
      ContentType: 'image/png',
      ServerSideEncryption: 'AES256',
    }));
    console.log(`S3 upload succeeded: s3://${bucket}/${key}`);
  } catch (error) {
    const metadata = error.$metadata || {};
    const bucketRegion = error.$response?.headers?.['x-amz-bucket-region'];
    console.error('S3 upload failed:', {
      name: error.name,
      message: error.message,
      code: error.Code || error.code,
      configuredRegion: region,
      bucketRegion,
      httpStatusCode: metadata.httpStatusCode,
      requestId: metadata.requestId,
    });
    if (error.name === 'SignatureDoesNotMatch') {
      console.error(
        'Check that the access/secret keys are a matching pair, the configured region is correct, and the system clock is accurate.',
      );
    }
    process.exitCode = 1;
  } finally {
    client?.destroy();
  }
}
