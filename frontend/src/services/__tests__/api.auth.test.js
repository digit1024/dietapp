import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { getDailySummary, ApiAuthError } from '../api.js';
import { setApiKey, clearSession } from '../../auth/session.js';

describe('api auth headers', () => {
  beforeEach(() => {
    clearSession();
    vi.stubGlobal('fetch', vi.fn());
  });

  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it('sends Authorization when session key is set', async () => {
    setApiKey('dk_test_secret_key');
    fetch.mockResolvedValue({
      status: 200,
      ok: true,
      json: async () => ({
        success: true,
        data: { meals: [], totalCalories: 0 },
      }),
    });

    await getDailySummary('2024-01-15');

    expect(fetch).toHaveBeenCalledWith(
      expect.stringContaining('/meals/summary/2024-01-15'),
      expect.objectContaining({
        headers: expect.objectContaining({
          Authorization: 'ApiKey dk_test_secret_key',
        }),
      }),
    );
  });

  it('omits Authorization when no session key', async () => {
    fetch.mockResolvedValue({
      status: 200,
      ok: true,
      json: async () => ({
        success: true,
        data: { meals: [], totalCalories: 0 },
      }),
    });

    await getDailySummary('2024-01-15');

    const call = fetch.mock.calls[0][1];
    expect(call.headers.Authorization).toBeUndefined();
  });

  it('throws ApiAuthError on 401', async () => {
    setApiKey('dk_invalid');
    fetch.mockResolvedValue({
      status: 401,
      ok: false,
      json: async () => ({
        success: false,
        error: 'Invalid or missing API key',
        code: 'UNAUTHORIZED',
      }),
    });

    await expect(getDailySummary('2024-01-15')).rejects.toBeInstanceOf(ApiAuthError);
  });
});
