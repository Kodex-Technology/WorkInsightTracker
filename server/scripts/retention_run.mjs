import dotenv from 'dotenv';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRetentionJob } from '../src/retention.js';

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
dotenv.config({ path: process.env.ENV_FILE || path.join(scriptDir, '../.env'), override: false });

const summary = await createRetentionJob().run({ dryRun: true });
console.log(JSON.stringify(summary, null, 2));
if (summary.error || summary.failedFolders || summary.failedUsers) process.exitCode = 1;
