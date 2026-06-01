import ApiKeyService from '../src/services/ApiKeyService.js';
import { hashApiKey } from '../src/utils/apiKeyCrypto.js';
import './helpers/testSetup.js';

describe('ApiKeyService', () => {
  it('issues and validates keys', async () => {
    const { apiKey } = await ApiKeyService.issueKey('unit-test');
    const record = await ApiKeyService.validateKey(apiKey);
    expect(record).not.toBeNull();
    expect(hashApiKey(apiKey)).toBe(record.keyHash);
  });

  it('rejects invalid keys', async () => {
    const record = await ApiKeyService.validateKey('dk_invalid');
    expect(record).toBeNull();
  });
});
