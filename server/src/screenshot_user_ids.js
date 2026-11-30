import { getDb } from './firebase.js';

// Assign a stable, readable S3 folder once per authenticated identity.
export async function getScreenshotPublicUserId(authUid) {
  if (typeof authUid !== 'string' || !authUid.trim()) {
    throw new Error('A verified user identity is required for screenshot storage');
  }

  const db = getDb();
  const userRef = db.collection('screenshot_user_ids').doc(authUid);
  const counterRef = db.collection('app_counters').doc('screenshot_user_ids');

  return db.runTransaction(async (transaction) => {
    const userSnapshot = await transaction.get(userRef);
    if (userSnapshot.exists) return userSnapshot.data().publicUserId;

    const counterSnapshot = await transaction.get(counterRef);
    const nextNumber = Number(counterSnapshot.data()?.lastNumber || 0) + 1;
    const publicUserId = `user${nextNumber}`;
    transaction.set(counterRef, { lastNumber: nextNumber }, { merge: true });
    transaction.create(userRef, {
      publicUserId,
      createdAt: new Date().toISOString(),
    });
    return publicUserId;
  });
}
