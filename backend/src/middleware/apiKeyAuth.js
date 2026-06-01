import ApiKeyService from '../services/ApiKeyService.js';
import { parseApiKeyFromRequest } from '../utils/apiKeyCrypto.js';
import { HTTP_STATUS } from '../config/constants.js';

export const isApiKeyRequired = () =>
  process.env.API_KEY_REQUIRED === 'true' || process.env.API_KEY_REQUIRED === '1';

export const apiKeyAuth = async (req, res, next) => {
  if (!isApiKeyRequired()) {
    return next();
  }

  const token = parseApiKeyFromRequest(req);
  if (!token) {
    return res.status(HTTP_STATUS.UNAUTHORIZED).json({
      success: false,
      error: 'Invalid or missing API key',
      code: 'UNAUTHORIZED',
    });
  }

  if (ApiKeyService.validateBootstrapKey(token)) {
    req.apiKey = { bootstrap: true };
    return next();
  }

  try {
    const record = await ApiKeyService.validateKey(token);
    if (!record) {
      return res.status(HTTP_STATUS.UNAUTHORIZED).json({
        success: false,
        error: 'Invalid or missing API key',
        code: 'UNAUTHORIZED',
      });
    }
    req.apiKey = record;
    return next();
  } catch (error) {
    return res.status(HTTP_STATUS.INTERNAL_SERVER_ERROR).json({
      success: false,
      error: error.message,
    });
  }
};
