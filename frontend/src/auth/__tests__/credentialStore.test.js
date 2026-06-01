import { describe, it, expect, beforeEach } from 'vitest';
import {
  hasCredentials,
  load,
  save,
  clear,
  getStoredKeyPrefix,
} from '../credentialStore.js';

describe('credentialStore', () => {
  beforeEach(() => {
    localStorage.clear();
  });

  const sampleBlob = {
    v: 1,
    salt: 'abc',
    iv: 'def',
    ciphertext: 'ghi',
    keyPrefix: 'dk_test…',
  };

  it('hasCredentials is false when empty', () => {
    expect(hasCredentials()).toBe(false);
    expect(load()).toBeNull();
  });

  it('save and load round-trip', () => {
    save(sampleBlob);
    expect(hasCredentials()).toBe(true);
    expect(load()).toEqual(sampleBlob);
    expect(getStoredKeyPrefix()).toBe('dk_test…');
  });

  it('clear removes credentials', () => {
    save(sampleBlob);
    clear();
    expect(hasCredentials()).toBe(false);
    expect(load()).toBeNull();
  });

  it('load returns null for invalid JSON', () => {
    localStorage.setItem('dietapp:credentials:v1', 'not-json');
    expect(load()).toBeNull();
  });

  it('load returns null for wrong version', () => {
    localStorage.setItem('dietapp:credentials:v1', JSON.stringify({ v: 2 }));
    expect(load()).toBeNull();
  });
});
