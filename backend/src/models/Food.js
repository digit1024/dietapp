import { DataTypes } from 'sequelize';
import sequelize from '../config/database.js';

/** Parse TEXT JSON columns; some rows were double-stringified at import. */
function parseJsonColumn(value) {
  if (value == null || value === '') return null;
  let parsed = value;
  if (typeof parsed === 'string') {
    parsed = JSON.parse(parsed);
    if (typeof parsed === 'string') {
      parsed = JSON.parse(parsed);
    }
  }
  return parsed;
}

/**
 * Food Model
 * Represents a food item from Food Data Central foundation foods database
 */
const Food = sequelize.define('Food', {
  id: {
    type: DataTypes.INTEGER,
    primaryKey: true,
    autoIncrement: true,
  },
  fdcId: {
    type: DataTypes.INTEGER,
    allowNull: false,
    unique: true,
    field: 'fdc_id',
  },
  ndbNumber: {
    type: DataTypes.INTEGER,
    allowNull: true,
    field: 'ndb_number',
  },
  description: {
    type: DataTypes.TEXT,
    allowNull: false,
  },
  foodClass: {
    type: DataTypes.TEXT,
    allowNull: true,
    field: 'food_class',
  },
  foodCategory: {
    type: DataTypes.TEXT,
    allowNull: true,
    field: 'food_category',
  },
  scientificName: {
    type: DataTypes.TEXT,
    allowNull: true,
    field: 'scientific_name',
  },
  calories: {
    type: DataTypes.REAL,
    allowNull: true,
  },
  protein: {
    type: DataTypes.REAL,
    allowNull: true,
  },
  carbs: {
    type: DataTypes.REAL,
    allowNull: true,
  },
  fat: {
    type: DataTypes.REAL,
    allowNull: true,
  },
  allNutrients: {
    type: DataTypes.TEXT,
    allowNull: true,
    field: 'all_nutrients',
    get() {
      return parseJsonColumn(this.getDataValue('allNutrients'));
    },
    set(value) {
      this.setDataValue('allNutrients', value ? JSON.stringify(value) : null);
    },
  },
  foodPortions: {
    type: DataTypes.TEXT,
    allowNull: true,
    field: 'food_portions',
    get() {
      return parseJsonColumn(this.getDataValue('foodPortions'));
    },
    set(value) {
      this.setDataValue('foodPortions', value ? JSON.stringify(value) : null);
    },
  },
  nutrientConversionFactors: {
    type: DataTypes.TEXT,
    allowNull: true,
    field: 'nutrient_conversion_factors',
    get() {
      return parseJsonColumn(this.getDataValue('nutrientConversionFactors'));
    },
    set(value) {
      this.setDataValue('nutrientConversionFactors', value ? JSON.stringify(value) : null);
    },
  },
  dataType: {
    type: DataTypes.TEXT,
    defaultValue: 'Foundation',
    field: 'data_type',
  },
  publicationDate: {
    type: DataTypes.TEXT,
    allowNull: true,
    field: 'publication_date',
  },
  isHistoricalReference: {
    type: DataTypes.BOOLEAN,
    defaultValue: false,
    field: 'is_historical_reference',
  },
}, {
  tableName: 'foods',
  timestamps: true,
  createdAt: 'created_at',
  updatedAt: 'updated_at',
  underscored: true,
});

export default Food;

