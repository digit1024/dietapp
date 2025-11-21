import { DataTypes } from 'sequelize';
import sequelize from '../config/database.js';

const Meal = sequelize.define('Meal', {
  id: {
    type: DataTypes.INTEGER,
    primaryKey: true,
    autoIncrement: true,
  },
  date: {
    type: DataTypes.DATEONLY,
    allowNull: false,
  },
  time: {
    type: DataTypes.TIME,
    allowNull: false,
  },
  mealName: {
    type: DataTypes.STRING,
    allowNull: false,
    field: 'meal_name'
  },
  quantity: {
    type: DataTypes.FLOAT,
    allowNull: false,
  },
  unit: {
    type: DataTypes.STRING,
    allowNull: false,
  },
  calories: {
    type: DataTypes.INTEGER,
    allowNull: false,
  },
  protein: {
    type: DataTypes.FLOAT,
  },
  carbs: {
    type: DataTypes.FLOAT,
  },
  fat: {
    type: DataTypes.FLOAT,
  },
  fiber: {
    type: DataTypes.FLOAT,
  },
  sugar: {
    type: DataTypes.FLOAT,
  },
  notes: {
    type: DataTypes.TEXT,
  },
}, {
  tableName: 'diet_diary',
  timestamps: true,
  createdAt: 'created_at',
  updatedAt: false,
});

export default Meal;
