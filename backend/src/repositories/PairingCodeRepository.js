import PairingCode from '../models/PairingCode.js';
import { Op } from 'sequelize';

class PairingCodeRepository {
  async create({ codeHash, expiresAt }) {
    return PairingCode.create({ codeHash, expiresAt });
  }

  async findValidByHash(codeHash) {
    return PairingCode.findOne({
      where: {
        codeHash,
        usedAt: { [Op.is]: null },
        expiresAt: { [Op.gt]: new Date() },
      },
    });
  }

  async markUsed(id) {
    const row = await PairingCode.findByPk(id);
    if (!row) return null;
    return row.update({ usedAt: new Date() });
  }
}

export default new PairingCodeRepository();
