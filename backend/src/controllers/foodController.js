import FoodService from '../services/FoodService.js';
import { HTTP_STATUS } from '../config/constants.js';
import { parsePaginationParams, getOffsetPaginationMeta } from '../utils/pagination.js';

/**
 * Food Controller
 * Handles all food-related HTTP requests
 */

/**
 * Search foods with full-text search
 * GET /api/v1/foods/search?q={query}&minCalories={min}&maxCalories={max}&page={page}&limit={limit}
 */
export const searchFoods = async (req, res) => {
  try {
    const { q, minCalories, maxCalories, includeNutrients } = req.query;

    // Validate required query parameter
    if (!q || q.trim() === '') {
      return res.status(HTTP_STATUS.BAD_REQUEST).json({
        success: false,
        error: 'Search query (q) is required'
      });
    }

    // Build filters
    const filters = {};
    if (minCalories !== undefined && minCalories !== null) {
      const min = parseFloat(minCalories);
      if (isNaN(min)) {
        return res.status(HTTP_STATUS.BAD_REQUEST).json({
          success: false,
          error: 'minCalories must be a valid number'
        });
      }
      filters.minCalories = min;
    }
    if (maxCalories !== undefined && maxCalories !== null) {
      const max = parseFloat(maxCalories);
      if (isNaN(max)) {
        return res.status(HTTP_STATUS.BAD_REQUEST).json({
          success: false,
          error: 'maxCalories must be a valid number'
        });
      }
      filters.maxCalories = max;
    }

    // Validate calorie range
    if (filters.minCalories !== undefined && filters.maxCalories !== undefined) {
      if (filters.minCalories > filters.maxCalories) {
        return res.status(HTTP_STATUS.BAD_REQUEST).json({
          success: false,
          error: 'minCalories cannot be greater than maxCalories'
        });
      }
    }

    // Get pagination params
    const paginationParams = parsePaginationParams(req.query);

    // Check if nutrients should be included
    const shouldIncludeNutrients = includeNutrients === 'true' || includeNutrients === '1';

    // Search foods
    const foods = await FoodService.searchFoods(q.trim(), filters, paginationParams, shouldIncludeNutrients);

    // Get total count for pagination
    const total = await FoodService.countFoods(q.trim(), filters);

    // Build pagination metadata
    const pagination = getOffsetPaginationMeta(
      paginationParams.page,
      paginationParams.limit,
      total
    );

    res.status(HTTP_STATUS.OK).json({
      success: true,
      count: foods.length,
      data: foods,
      pagination
    });
  } catch (error) {
    console.error('Search foods error:', error);
    res.status(HTTP_STATUS.INTERNAL_SERVER_ERROR).json({
      success: false,
      error: error.message || 'Internal server error'
    });
  }
};

/**
 * Get food by ID
 * GET /api/v1/foods/:id
 */
export const getFoodById = async (req, res) => {
  try {
    const id = parseInt(req.params.id);
    const { includeNutrients } = req.query;

    if (isNaN(id)) {
      return res.status(HTTP_STATUS.BAD_REQUEST).json({
        success: false,
        error: 'Invalid food ID'
      });
    }

    // Check if nutrients should be included
    const shouldIncludeNutrients = includeNutrients === 'true' || includeNutrients === '1';

    const food = await FoodService.getFoodById(id, shouldIncludeNutrients);

    if (!food) {
      return res.status(HTTP_STATUS.NOT_FOUND).json({
        success: false,
        error: 'Food not found'
      });
    }

    res.status(HTTP_STATUS.OK).json({
      success: true,
      data: food
    });
  } catch (error) {
    console.error('Get food by ID error:', error);
    res.status(HTTP_STATUS.INTERNAL_SERVER_ERROR).json({
      success: false,
      error: error.message || 'Internal server error'
    });
  }
};

