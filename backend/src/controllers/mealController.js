import MealService from '../services/MealService.js';
import { HTTP_STATUS } from '../config/constants.js';
import { validateMealData } from '../utils/validators.js';

/**
 * Meal Controller
 * Handles all meal-related business logic
 */

/**
 * Get all meals
 */
export const getAllMeals = async (req, res) => {
  try {
    const meals = await MealService.getAllMeals();
    res.status(HTTP_STATUS.OK).json({
      success: true,
      count: meals.length,
      data: meals
    });
  } catch (error) {
    res.status(HTTP_STATUS.INTERNAL_SERVER_ERROR).json({
      success: false,
      error: error.message
    });
  }
};

/**
 * Get meal by ID
 */
export const getMealById = async (req, res) => {
  try {
    const meal = await MealService.getMealById(req.params.id);

    if (!meal) {
      return res.status(HTTP_STATUS.NOT_FOUND).json({
        success: false,
        error: 'Meal not found'
      });
    }

    res.status(HTTP_STATUS.OK).json({
      success: true,
      data: meal
    });
  } catch (error) {
    res.status(HTTP_STATUS.INTERNAL_SERVER_ERROR).json({
      success: false,
      error: error.message
    });
  }
};

/**
 * Create new meal
 */
export const createMeal = async (req, res) => {
  try {
    // Validate input
    const validation = validateMealData(req.body);
    if (!validation.isValid) {
      return res.status(HTTP_STATUS.BAD_REQUEST).json({
        success: false,
        error: validation.errors.join(', ')
      });
    }

    const meal = await MealService.createMeal(req.body);

    res.status(HTTP_STATUS.CREATED).json({
      success: true,
      data: meal
    });
  } catch (error) {
    res.status(HTTP_STATUS.INTERNAL_SERVER_ERROR).json({
      success: false,
      error: error.message
    });
  }
};

/**
 * Update meal
 */
export const updateMeal = async (req, res) => {
  try {
    const meal = await MealService.updateMeal(req.params.id, req.body);

    if (!meal) {
      return res.status(HTTP_STATUS.NOT_FOUND).json({
        success: false,
        error: 'Meal not found'
      });
    }

    res.status(HTTP_STATUS.OK).json({
      success: true,
      data: meal
    });
  } catch (error) {
    res.status(HTTP_STATUS.INTERNAL_SERVER_ERROR).json({
      success: false,
      error: error.message
    });
  }
};

/**
 * Delete meal
 */
export const deleteMeal = async (req, res) => {
  try {
    const success = await MealService.deleteMeal(req.params.id);

    if (!success) {
      return res.status(HTTP_STATUS.NOT_FOUND).json({
        success: false,
        error: 'Meal not found'
      });
    }

    res.status(HTTP_STATUS.NO_CONTENT).send();
  } catch (error) {
    res.status(HTTP_STATUS.INTERNAL_SERVER_ERROR).json({
      success: false,
      error: error.message
    });
  }
};

/**
 * Get daily summary
 */
export const getDailySummary = async (req, res) => {
  try {
    const summary = await MealService.getDailySummary(req.params.date);

    res.status(HTTP_STATUS.OK).json({
      success: true,
      data: summary
    });
  } catch (error) {
    res.status(HTTP_STATUS.INTERNAL_SERVER_ERROR).json({
      success: false,
      error: error.message
    });
  }
};
