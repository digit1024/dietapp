import { DataTypes } from 'sequelize';
import sequelize from '../config/database.js';

const ApiKey = sequelize.define(
  'ApiKey',
  {
    id: {
      type: DataTypes.INTEGER,
      primaryKey: true,
      autoIncrement: true,
    },
    keyPrefix: {
      type: DataTypes.STRING,
      allowNull: false,
      field: 'key_prefix',
    },
    keyHash: {
      type: DataTypes.STRING,
      allowNull: false,
      unique: true,
      field: 'key_hash',
    },
    label: {
      type: DataTypes.STRING,
      allowNull: true,
    },
    scopes: {
      type: DataTypes.TEXT,
      allowNull: false,
      defaultValue: '["*"]',
    },
    lastUsedAt: {
      type: DataTypes.DATE,
      allowNull: true,
      field: 'last_used_at',
    },
    revokedAt: {
      type: DataTypes.DATE,
      allowNull: true,
      field: 'revoked_at',
    },
  },
  {
    tableName: 'api_keys',
    timestamps: true,
    createdAt: 'created_at',
    updatedAt: false,
  }
);

export default ApiKey;
