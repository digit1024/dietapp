import { describe, it, expect, beforeEach } from 'vitest';
import {
  getApiKey,
  setApiKey,
  clearApiKey,
  isUnlocked,
  setDevMode,
  isDevMode,
  clearSession,
} from '../session.js';

describe('session', () => {
  beforeEach(() => {
    sessionStorage.clear();
  });

  it('starts locked', () => {
    expect(getApiKey()).toBeNull();
    expect(isUnlocked()).toBe(false);
  });

  it('setApiKey stores trimmed key', () => {
    setApiKey('  dk_test  ');
    expect(getApiKey()).toBe('dk_test');
    expect(isUnlocked()).toBe(true);
  });

  it('clearApiKey removes session key', () => {
    setApiKey('dk_test');
    clearApiKey();
    expect(getApiKey()).toBeNull();
    expect(isUnlocked()).toBe(false);
  });

  it('setDevMode clears api key and enables dev flag', () => {
    setApiKey('dk_test');
    setDevMode();
    expect(getApiKey()).toBeNull();
    expect(isDevMode()).toBe(true);
    expect(isUnlocked()).toBe(false);
  });

  it('setApiKey clears dev mode', () => {
    setDevMode();
    setApiKey('dk_test');
    expect(isDevMode()).toBe(false);
    expect(isUnlocked()).toBe(true);
  });

  it('clearSession removes both', () => {
    setApiKey('dk_test');
    clearSession();
    expect(isUnlocked()).toBe(false);
    expect(isDevMode()).toBe(false);
  });
});
