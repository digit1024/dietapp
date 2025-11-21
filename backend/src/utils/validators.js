import { MEAL_TYPES } from '../config/constants.js';

/**
 * Validate meal data for database schema
 * @param {Object} data - Meal data to validate
 * @returns {Object} Validation result
 */
export const validateMealData = (data) => {
  const errors = [];

  // Required fields
  if (!data.mealName || typeof data.mealName !== 'string' || data.mealName.trim().length === 0) {
    errors.push('Meal name is required and must be a non-empty string');
  }

  if (!data.date || !isValidDate(data.date)) {
    errors.push('Date is required and must be in YYYY-MM-DD format');
  }

  if (!data.time || !isValidTime(data.time)) {
    errors.push('Time is required and must be in HH:MM format');
  }

  if (data.quantity === undefined || data.quantity === null || isNaN(data.quantity) || data.quantity <= 0) {
    errors.push('Quantity is required and must be a positive number');
  }

  if (!data.unit || typeof data.unit !== 'string' || data.unit.trim().length === 0) {
    errors.push('Unit is required and must be a non-empty string');
  }

  if (data.calories === undefined || data.calories === null || isNaN(data.calories) || data.calories < 0) {
    errors.push('Calories is required and must be a positive number');
  }

  // Optional fields validation
  if (data.protein !== undefined && (isNaN(data.protein) || data.protein < 0)) {
    errors.push('Protein must be a positive number');
  }

  if (data.carbs !== undefined && (isNaN(data.carbs) || data.carbs < 0)) {
    errors.push('Carbs must be a positive number');
  }

  if (data.fat !== undefined && (isNaN(data.fat) || data.fat < 0)) {
    errors.push('Fat must be a positive number');
  }

  if (data.fiber !== undefined && (isNaN(data.fiber) || data.fiber < 0)) {
    errors.push('Fiber must be a positive number');
  }

  if (data.sugar !== undefined && (isNaN(data.sugar) || data.sugar < 0)) {
    errors.push('Sugar must be a positive number');
  }

  return {
    isValid: errors.length === 0,
    errors
  };
};

/**
 * Check if date is valid YYYY-MM-DD format
 * @param {string} dateString - Date string to validate
 * @returns {boolean} Is valid
 */
const isValidDate = (dateString) => {
  const regex = /^\d{4}-\d{2}-\d{2}$/;
  if (!regex.test(dateString)) return false;

  const date = new Date(dateString + 'T00:00:00');
  return date instanceof Date && !isNaN(date);
};

/**
 * Check if time is valid HH:MM format
 * @param {string} timeString - Time string to validate
 * @returns {boolean} Is valid
 */
const isValidTime = (timeString) => {
  const regex = /^([01]?[0-9]|2[0-3]):[0-5][0-9]$/;
  return regex.test(timeString);
};
