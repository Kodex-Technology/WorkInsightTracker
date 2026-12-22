import crypto from 'node:crypto';
import {
  S3Client,
  GetObjectCommand,
  ListObjectsV2Command,
  DeleteObjectsCommand,
} from '@aws-sdk/client-s3';
import { getSignedUrl } from '@aws-sdk/s3-request-presigner';

let s3ClientInstance = null;

export function getS3Client() {
  if (!s3ClientInstance) {
    const region = process.env.AWS_REGION || 'us-east-1';
    const accessKeyId = process.env.AWS_ACCESS_KEY_ID;
    const secretAccessKey = process.env.AWS_SECRET_ACCESS_KEY;

    const config = { region, requestChecksumCalculation: 'WHEN_REQUIRED' };
    if (accessKeyId && secretAccessKey) {
      config.credentials = { accessKeyId, secretAccessKey };
    }
    s3ClientInstance = new S3Client(config);
  }
  return s3ClientInstance;
}

export async function generateScreenshotPresignedUrl({ backendUserId, captureDate, screenshotId, expiresIn = 300, contentType = 'image/png', contentLength }) {
  const bucket = process.env.AWS_S3_BUCKET;
  if (!bucket) {
    throw new Error('AWS_S3_BUCKET environment variable is not configured');
  }
  if (!/^[A-Za-z0-9_-]{1,64}$/.test(backendUserId || '') || !/^\d{4}-\d{2}-\d{2}$/.test(captureDate || '') || !/^[A-Za-z0-9_-]{1,128}$/.test(screenshotId || '')) {
    throw new Error('Invalid parameters for S3 object key generation');
  }
  if (contentType !== 'image/png') throw new Error('Only image/png is allowed');
  if (contentLength !== undefined && (!Number.isInteger(contentLength) || contentLength < 1 || contentLength > 10 * 1024 * 1024)) {
    throw new Error('Invalid contentLength');
  }

  const extension = 'png';
  const objectKey = `users/${backendUserId}/${captureDate}/${screenshotId}.${extension}`;

  const clampedExpiresIn = Math.min(Math.max(Number(expiresIn) || 300, 1), 300);
  const uploadUrl = buildScreenshotPutPresignedUrl({
    bucket,
    region: process.env.AWS_REGION || 'us-east-1',
    accessKeyId: process.env.AWS_ACCESS_KEY_ID,
    secretAccessKey: process.env.AWS_SECRET_ACCESS_KEY,
    objectKey,
    expiresIn: clampedExpiresIn,
    contentLength,
  });

  return {
    objectKey,
    uploadUrl,
    expiresIn: clampedExpiresIn,
    requiredHeaders: {
      'Content-Type': contentType,
      'x-amz-server-side-encryption': 'AES256',
      ...(contentLength !== undefined ? { 'Content-Length': contentLength } : {}),
    },
  };
}

function buildScreenshotPutPresignedUrl({ bucket, region, accessKeyId, secretAccessKey, objectKey, expiresIn, contentLength }) {
  if (!accessKeyId || !secretAccessKey) throw new Error('AWS credentials are not configured');
  const now = new Date();
  const amzDate = now.toISOString().replace(/[:-]/g, '').replace(/\.\d{3}Z$/, 'Z');
  const dateStamp = amzDate.slice(0, 8);
  const host = `${bucket}.s3.${region}.amazonaws.com`;
  const encodedPath = objectKey.split('/').map(encodeURIComponent).join('/');
  const encodedQuery = (pairs) => pairs
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([key, value]) => `${encodeURIComponent(key)}=${encodeURIComponent(value)}`)
    .join('&');
  const credentialScope = `${dateStamp}/${region}/s3/aws4_request`;
  const signedHeaders = contentLength === undefined
    ? 'host;x-amz-server-side-encryption'
    : 'content-length;host;x-amz-server-side-encryption';
  const queryPairs = [
    ['X-Amz-Algorithm', 'AWS4-HMAC-SHA256'],
    ['X-Amz-Credential', `${accessKeyId}/${credentialScope}`],
    ['X-Amz-Date', amzDate],
    ['X-Amz-Expires', String(expiresIn)],
    ['X-Amz-SignedHeaders', signedHeaders],
  ];
  const canonicalQuery = encodedQuery(queryPairs);
  const canonicalHeaders = contentLength === undefined
    ? `host:${host}\nx-amz-server-side-encryption:AES256\n`
    : `content-length:${contentLength}\nhost:${host}\nx-amz-server-side-encryption:AES256\n`;
  const canonicalRequest = `PUT\n/${encodedPath}\n${canonicalQuery}\n${canonicalHeaders}\n${signedHeaders}\nUNSIGNED-PAYLOAD`;
  const stringToSign = `AWS4-HMAC-SHA256\n${amzDate}\n${credentialScope}\n${crypto.createHash('sha256').update(canonicalRequest).digest('hex')}`;
  const hmac = (key, value) => crypto.createHmac('sha256', key).update(value).digest();
  const dateKey = hmac(`AWS4${secretAccessKey}`, dateStamp);
  const regionKey = hmac(dateKey, region);
  const serviceKey = hmac(regionKey, 's3');
  const signingKey = hmac(serviceKey, 'aws4_request');
  const signature = crypto.createHmac('sha256', signingKey).update(stringToSign).digest('hex');
  return `https://${host}/${encodedPath}?${canonicalQuery}&X-Amz-Signature=${signature}`;
}

export async function generateScreenshotDownloadUrl({ objectKey, expiresIn = 600 }) {
  const bucket = process.env.AWS_S3_BUCKET;
  if (!bucket) throw new Error('AWS_S3_BUCKET environment variable is not configured');
  if (!objectKey || typeof objectKey !== 'string' || objectKey.includes('..')) {
    throw new Error('Invalid S3 object key');
  }
  return getSignedUrl(
    getS3Client(),
    new GetObjectCommand({ Bucket: bucket, Key: objectKey }),
    { expiresIn },
  );
}

// Deletes every object under users/<backendUserId>/<captureDate>/ (the whole day folder).
// The prefix always ends with "/" so u18 can never match u187.
export async function deleteScreenshotDayFolder({ backendUserId, captureDate, client = getS3Client() }) {
  const bucket = process.env.AWS_S3_BUCKET;
  if (!bucket) throw new Error('AWS_S3_BUCKET environment variable is not configured');
  if (!/^u\d{1,18}$/.test(backendUserId || '') || !/^\d{4}-\d{2}-\d{2}$/.test(captureDate || '')) {
    throw new Error('Invalid parameters for S3 folder deletion');
  }

  const prefix = `users/${backendUserId}/${captureDate}/`;
  return { prefix, ...await deleteS3Prefix({ prefix, client }) };
}

export async function deleteS3Prefix({ prefix, client = getS3Client() }) {
  const bucket = process.env.AWS_S3_BUCKET;
  if (!bucket) throw new Error('AWS_S3_BUCKET environment variable is not configured');
  if (typeof prefix !== 'string' || !/^users\/[A-Za-z0-9_-]{1,64}\/\d{4}-\d{2}-\d{2}\/$/.test(prefix)) {
    throw new Error('Invalid S3 deletion prefix');
  }
  let deletedCount = 0;
  const failed = [];
  let continuationToken;

  try {
    do {
      const page = await client.send(new ListObjectsV2Command({
        Bucket: bucket,
        Prefix: prefix,
        ContinuationToken: continuationToken,
        MaxKeys: 1000,
      }));
      const keys = (page.Contents || []).map((item) => item.Key).filter((key) => typeof key === 'string' && key.startsWith(prefix));
      for (let offset = 0; offset < keys.length; offset += 1000) {
        const batch = keys.slice(offset, offset + 1000);
        const result = await client.send(new DeleteObjectsCommand({
          Bucket: bucket,
          Delete: { Objects: batch.map((Key) => ({ Key })), Quiet: true },
        }));
        const errors = result.Errors || [];
        deletedCount += batch.length - errors.length;
        for (const error of errors) failed.push({ key: error.Key, code: error.Code });
      }
      continuationToken = page.IsTruncated ? page.NextContinuationToken : undefined;
      if (page.IsTruncated && !continuationToken) throw new Error('Missing S3 continuation token');
    } while (continuationToken);
  } catch (error) {
    error.deletedCount = deletedCount;
    throw error;
  }

  return { deletedCount, failed };
}
