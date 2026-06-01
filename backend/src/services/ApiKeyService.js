import ApiKeyRepository from '../repositories/ApiKeyRepository.js';
import PairingCodeRepository from '../repositories/PairingCodeRepository.js';
import {
  generateApiKey,
  hashApiKey,
  hashPairingCode,
  generatePairingCode,
} from '../utils/apiKeyCrypto.js';

const LAST_USED_THROTTLE_MS = 5 * 60 * 1000;

class ApiKeyService {
  async issueKey(label = 'Device') {
    const { fullKey, keyPrefix, keyHash } = generateApiKey();
    const record = await ApiKeyRepository.create({
      keyPrefix,
      keyHash,
      label,
    });
    return { apiKey: fullKey, keyId: record.id, keyPrefix };
  }

  async validateKey(fullKey) {
    if (!fullKey?.startsWith('dk_') || fullKey.length < 12) {
      return null;
    }

    const keyPrefix = fullKey.slice(0, 8);
    const record = await ApiKeyRepository.findByPrefix(keyPrefix);
    if (!record) return null;

    const hash = hashApiKey(fullKey);
    if (record.keyHash !== hash) return null;
    if (record.revokedAt) return null;

    const now = Date.now();
    const lastUsed = record.lastUsedAt ? new Date(record.lastUsedAt).getTime() : 0;
    if (now - lastUsed > LAST_USED_THROTTLE_MS) {
      await ApiKeyRepository.updateLastUsed(record.id);
    }

    return record;
  }

  validateBootstrapKey(fullKey) {
    const bootstrap = process.env.ADMIN_BOOTSTRAP_KEY;
    if (!bootstrap || !fullKey) return false;
    return fullKey === bootstrap;
  }

  async revokeKey(id) {
    return ApiKeyRepository.revoke(id);
  }

  async createPairingCode(ttlMinutes = 5) {
    const code = generatePairingCode();
    const codeHash = hashPairingCode(code);
    const expiresAt = new Date(Date.now() + ttlMinutes * 60 * 1000);
    await PairingCodeRepository.create({ codeHash, expiresAt });
    return { code, expiresAt };
  }

  async exchangePairingCode(code, deviceLabel = 'Mobile device') {
    const codeHash = hashPairingCode(code);
    const pairing = await PairingCodeRepository.findValidByHash(codeHash);
    if (!pairing) {
      const err = new Error('Invalid or expired pairing code');
      err.code = 'PAIRING_INVALID';
      throw err;
    }

    await PairingCodeRepository.markUsed(pairing.id);
    return this.issueKey(deviceLabel);
  }
}

export default new ApiKeyService();
