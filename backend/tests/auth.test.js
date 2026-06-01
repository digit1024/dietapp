import request from 'supertest';
import app from '../src/app.js';
import ApiKeyService from '../src/services/ApiKeyService.js';
import { HTTP_STATUS } from '../src/config/constants.js';
import './helpers/testSetup.js';

describe('API Key Authentication', () => {
  const originalRequired = process.env.API_KEY_REQUIRED;

  afterEach(() => {
    process.env.API_KEY_REQUIRED = originalRequired;
  });

  describe('when API_KEY_REQUIRED=true', () => {
    beforeEach(() => {
      process.env.API_KEY_REQUIRED = 'true';
    });

    it('returns 401 without API key on protected route', async () => {
      const res = await request(app).get('/api/v1/meals');
      expect(res.status).toBe(HTTP_STATUS.UNAUTHORIZED);
      expect(res.body.success).toBe(false);
      expect(res.body.code).toBe('UNAUTHORIZED');
    });

    it('returns 200 with valid API key', async () => {
      const { apiKey } = await ApiKeyService.issueKey('test-device');
      const res = await request(app)
        .get('/api/v1/meals')
        .set('Authorization', `ApiKey ${apiKey}`);

      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
    });

    it('allows health check without key', async () => {
      const res = await request(app).get('/health');
      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
    });
  });

  describe('pairing flow', () => {
    beforeEach(() => {
      process.env.API_KEY_REQUIRED = 'true';
      process.env.PAIRING_ENABLED = 'true';
    });

    it('exchanges pairing code for API key', async () => {
      const { code } = await ApiKeyService.createPairingCode(5);
      const res = await request(app)
        .post('/api/v1/auth/pair')
        .send({ code, deviceLabel: 'Test Phone' });

      expect(res.status).toBe(HTTP_STATUS.CREATED);
      expect(res.body.success).toBe(true);
      expect(res.body.data.apiKey).toMatch(/^dk_/);
    });

    it('rejects invalid pairing code', async () => {
      const res = await request(app)
        .post('/api/v1/auth/pair')
        .send({ code: '000000' });

      expect(res.status).toBe(HTTP_STATUS.BAD_REQUEST);
      expect(res.body.code).toBe('PAIRING_INVALID');
    });
  });
});
