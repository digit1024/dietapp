import { describe, it, expect } from 'vitest';
import { encryptApiKey, decryptApiKey, API_KEY_PATTERN } from '../crypto.js';

describe('crypto', () => {
  const sampleKey = 'dk_testKey1234567890abcdefghij';

  it('round-trips encrypt and decrypt', async () => {
    const blob = await encryptApiKey(sampleKey, 'correct horse battery');
    const decrypted = await decryptApiKey(blob, 'correct horse battery');
    expect(decrypted).toBe(sampleKey);
  });

  it('stores keyPrefix for UI', async () => {
    const blob = await encryptApiKey(sampleKey, 'password');
    expect(blob.keyPrefix).toBe('dk_testKey12…');
    expect(blob.v).toBe(1);
    expect(blob.salt).toBeTruthy();
    expect(blob.iv).toBeTruthy();
    expect(blob.ciphertext).toBeTruthy();
  });

  it('fails decrypt with wrong password', async () => {
    const blob = await encryptApiKey(sampleKey, 'password1');
    await expect(decryptApiKey(blob, 'password2')).rejects.toThrow('Wrong password');
  });

  it('API_KEY_PATTERN accepts valid keys', () => {
    expect(API_KEY_PATTERN.test('dk_abc123XYZ')).toBe(true);
  });

  it('API_KEY_PATTERN rejects invalid keys', () => {
    expect(API_KEY_PATTERN.test('not-a-key')).toBe(false);
  });
});
