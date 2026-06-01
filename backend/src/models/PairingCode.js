import { DataTypes } from 'sequelize';
import sequelize from '../config/database.js';

const PairingCode = sequelize.define(
  'PairingCode',
  {
    id: {
      type: DataTypes.INTEGER,
      primaryKey: true,
      autoIncrement: true,
    },
    codeHash: {
      type: DataTypes.STRING,
      allowNull: false,
      field: 'code_hash',
    },
    expiresAt: {
      type: DataTypes.DATE,
      allowNull: false,
      field: 'expires_at',
    },
    usedAt: {
      type: DataTypes.DATE,
      allowNull: true,
      field: 'used_at',
    },
  },
  {
    tableName: 'pairing_codes',
    timestamps: true,
    createdAt: 'created_at',
    updatedAt: false,
  }
);

export default PairingCode;
