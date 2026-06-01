import ApiKey from '../models/ApiKey.js';
import { Op } from 'sequelize';

class ApiKeyRepository {
  async findByPrefix(keyPrefix) {
    return ApiKey.findOne({
      where: {
        keyPrefix,
        revokedAt: { [Op.is]: null },
      },
    });
  }

  async findByHash(keyHash) {
    return ApiKey.findOne({ where: { keyHash } });
  }

  async create({ keyPrefix, keyHash, label, scopes = '["*"]' }) {
    return ApiKey.create({ keyPrefix, keyHash, label, scopes });
  }

  async updateLastUsed(id, date = new Date()) {
    await ApiKey.update({ lastUsedAt: date }, { where: { id } });
  }

  async revoke(id) {
    const row = await ApiKey.findByPk(id);
    if (!row) return null;
    return row.update({ revokedAt: new Date() });
  }

  async listActive() {
    return ApiKey.findAll({
      where: { revokedAt: { [Op.is]: null } },
      order: [['created_at', 'DESC']],
      attributes: ['id', 'keyPrefix', 'label', 'created_at', 'lastUsedAt'],
    });
  }
}

export default new ApiKeyRepository();
