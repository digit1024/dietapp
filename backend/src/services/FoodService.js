import FoodRepository from '../repositories/FoodRepository.js';
import { parsePaginationParams } from '../utils/pagination.js';

/**
 * Food Service
 * Business logic layer for food operations
 */
class FoodService {
  /**
   * Search foods with full-text search
   * @param {string} query - Search query
   * @param {Object} filters - Filter options
   * @param {Object} paginationParams - Pagination parameters
   * @param {boolean} includeNutrients - Whether to include allNutrients field
   * @returns {Promise<Array>} - Array of food objects
   */
  async searchFoods(query, filters = {}, paginationParams = {}, includeNutrients = false) {
    const pagination = parsePaginationParams(paginationParams);
    
    // Normalize filters
    const normalizedFilters = {};
    if (filters.minCalories !== undefined && filters.minCalories !== null) {
      normalizedFilters.minCalories = parseFloat(filters.minCalories);
    }
    if (filters.maxCalories !== undefined && filters.maxCalories !== null) {
      normalizedFilters.maxCalories = parseFloat(filters.maxCalories);
    }

    const foods = await FoodRepository.search(query, normalizedFilters, pagination, includeNutrients);
    return foods;
  }

  /**
   * Count search results
   * @param {string} query - Search query
   * @param {Object} filters - Filter options
   * @returns {Promise<number>} - Total count
   */
  async countFoods(query, filters = {}) {
    const normalizedFilters = {};
    if (filters.minCalories !== undefined && filters.minCalories !== null) {
      normalizedFilters.minCalories = parseFloat(filters.minCalories);
    }
    if (filters.maxCalories !== undefined && filters.maxCalories !== null) {
      normalizedFilters.maxCalories = parseFloat(filters.maxCalories);
    }

    return await FoodRepository.countSearch(query, normalizedFilters);
  }

  /**
   * Get food by ID
   * @param {number} id - Food ID
   * @param {boolean} includeNutrients - Whether to include allNutrients field
   * @returns {Promise<Food|null>} - Food object or null
   */
  async getFoodById(id, includeNutrients = false) {
    return await FoodRepository.findById(id, includeNutrients);
  }

  /**
   * Get food by FDC ID
   * @param {number} fdcId - Food Data Central ID
   * @returns {Promise<Food|null>} - Food object or null
   */
  async getFoodByFdcId(fdcId) {
    return await FoodRepository.findByFdcId(fdcId);
  }
}

export default new FoodService();

