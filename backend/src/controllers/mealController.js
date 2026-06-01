import MealService from '../services/MealService.js';
import { HTTP_STATUS } from '../config/constants.js';
import { validateMealData } from '../utils/validators.js';
import {
  parsePaginationParams,
  getOffsetPaginationMeta,
  getCursorPaginationMeta,
  shouldPaginate
} from '../utils/pagination.js';

/**
 * Meal Controller
 * Handles all meal-related business logic
 */

/**
 * Get all meals with optional filtering and pagination
 * Supports both offset-based (page/limit) and cursor-based (after/limit) pagination
 */
export const getAllMeals = async (req, res) => {
  try {
    const { date } = req.query;
    const paginationParams = parsePaginationParams(req.query);
    
    // Handle "today" special value
    let normalizedDate = date;
    if (date === 'today') {
      normalizedDate = new Date().toISOString().split('T')[0];
    }

    // Determine if pagination should be applied
    const usePagination = shouldPaginate(normalizedDate, paginationParams);

    let meals;
    let pagination = null;
    let total = null;

    if (usePagination) {
      // Get total count for offset-based pagination
      if (paginationParams.page) {
        total = await MealService.countMeals({ date: normalizedDate || null });
      }

      // Get paginated meals
      meals = await MealService.getAllMeals({
        date: normalizedDate || null,
        pagination: paginationParams
      });

      // Build pagination metadata
      if (paginationParams.page) {
        // Offset-based pagination
        pagination = getOffsetPaginationMeta(
          paginationParams.page,
          paginationParams.limit,
          total
        );
      } else if (paginationParams.after !== null) {
        // Cursor-based pagination
        const lastId = meals.length > 0 ? meals[meals.length - 1].id : null;
        pagination = getCursorPaginationMeta(
          paginationParams.limit,
          meals.length,
          lastId
        );
      } else {
        // Default pagination (limit only, no page or after)
        // This is a simple limit-based response
        total = await MealService.countMeals({ date: normalizedDate || null });
        pagination = {
          limit: paginationParams.limit,
          total,
          hasNext: meals.length === paginationParams.limit && meals.length < total
        };
      }
    } else {
      // No pagination - return all meals for the date
      meals = await MealService.getAllMeals({
        date: normalizedDate || null
      });
    }

    const response = {
      success: true,
      count: meals.length,
      data: meals
    };

    if (pagination) {
      response.pagination = pagination;
    }

    res.status(HTTP_STATUS.OK).json(response);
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
 * Get weekly summary
 */
export const getWeeklySummary = async (req, res) => {
  try {
    const end = req.query.end || new Date().toISOString().split('T')[0];
    const days = req.query.days || 7;
    const summary = await MealService.getWeeklySummary(end, days);

    res.status(HTTP_STATUS.OK).json({
      success: true,
      data: summary,
    });
  } catch (error) {
    res.status(HTTP_STATUS.INTERNAL_SERVER_ERROR).json({
      success: false,
      error: error.message,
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
