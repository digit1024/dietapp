import crypto from 'crypto';

const KEY_PREFIX = 'dk_';

export function generateApiKey() {
  const secret = crypto.randomBytes(32).toString('base64url');
  const fullKey = `${KEY_PREFIX}${secret}`;
  const keyPrefix = fullKey.slice(0, 8);
  const keyHash = hashApiKey(fullKey);
  return { fullKey, keyPrefix, keyHash };
}

export function hashApiKey(fullKey) {
  return crypto.createHash('sha256').update(fullKey).digest('hex');
}

export function hashPairingCode(code) {
  return crypto.createHash('sha256').update(String(code).trim()).digest('hex');
}

export function generatePairingCode() {
  return String(crypto.randomInt(100000, 999999));
}

export function parseApiKeyFromRequest(req) {
  const authHeader = req.headers.authorization;
  if (authHeader?.startsWith('ApiKey ')) {
    return authHeader.slice(7).trim();
  }
  const xApiKey = req.headers['x-api-key'];
  if (xApiKey) {
    return String(xApiKey).trim();
  }
  return null;
}
