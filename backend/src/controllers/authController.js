import ApiKeyService from '../services/ApiKeyService.js';
import { HTTP_STATUS } from '../config/constants.js';

export const pairDevice = async (req, res) => {
  try {
    if (process.env.PAIRING_ENABLED === 'false') {
      return res.status(HTTP_STATUS.BAD_REQUEST).json({
        success: false,
        error: 'Pairing is disabled on this server',
        code: 'PAIRING_DISABLED',
      });
    }

    const { code, deviceLabel } = req.body;
    if (!code || String(code).trim().length !== 6) {
      return res.status(HTTP_STATUS.BAD_REQUEST).json({
        success: false,
        error: 'A valid 6-digit pairing code is required',
        code: 'VALIDATION_ERROR',
      });
    }

    const result = await ApiKeyService.exchangePairingCode(
      String(code).trim(),
      deviceLabel || 'Mobile device'
    );

    return res.status(HTTP_STATUS.CREATED).json({
      success: true,
      data: {
        apiKey: result.apiKey,
        keyId: result.keyId,
      },
    });
  } catch (error) {
    if (error.code === 'PAIRING_INVALID') {
      return res.status(HTTP_STATUS.BAD_REQUEST).json({
        success: false,
        error: error.message,
        code: 'PAIRING_INVALID',
      });
    }
    return res.status(HTTP_STATUS.INTERNAL_SERVER_ERROR).json({
      success: false,
      error: error.message,
    });
  }
};
