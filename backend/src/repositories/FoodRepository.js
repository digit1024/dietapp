import Food from '../models/Food.js';
import sequelize from '../config/database.js';
import { Op } from 'sequelize';

/**
 * Food Repository
 * Data access layer for food queries, including FTS5 full-text search
 */
class FoodRepository {
  /**
   * Full-text search with filters and pagination
   * @param {string} query - Search query string
   * @param {Object} filters - Filter options (minCalories, maxCalories)
   * @param {Object} pagination - Pagination options (page, limit, offset)
   * @param {boolean} includeNutrients - Whether to include allNutrients field
   * @returns {Promise<Array>} - Array of Food instances
   */
  async search(query, filters = {}, pagination = {}, includeNutrients = false) {
    const { minCalories, maxCalories } = filters;
    const { page = 1, limit = 20, offset = 0 } = pagination;

    // Escape FTS5 query string (escape double quotes)
    const escapedQuery = query.replace(/"/g, '""');

    // Build WHERE conditions for filters
    const whereConditions = [];
    const replacements = [];

    if (minCalories !== undefined && minCalories !== null) {
      whereConditions.push('calories >= ?');
      replacements.push(minCalories);
    }
    if (maxCalories !== undefined && maxCalories !== null) {
      whereConditions.push('calories <= ?');
      replacements.push(maxCalories);
    }

    // First, get matching IDs from FTS5
    const ftsQuery = `
      SELECT rowid 
      FROM foods_fts 
      WHERE foods_fts MATCH ?
      ORDER BY rank
    `;

    let ftsResults;
    try {
      [ftsResults] = await sequelize.query(ftsQuery, {
        replacements: [escapedQuery]
      });
    } catch (error) {
      // If FTS5 query fails (e.g., invalid syntax), return empty results
      console.error('FTS5 search error:', error.message);
      return [];
    }

    if (!ftsResults || ftsResults.length === 0) {
      return [];
    }

    const foodIds = ftsResults.map(r => r.rowid);

    // Build Sequelize where clause
    const where = {
      id: {
        [Op.in]: foodIds
      }
    };

    // Add calorie filters if specified
    if (whereConditions.length > 0) {
      const calorieConditions = {};
      if (minCalories !== undefined && minCalories !== null) {
        calorieConditions[Op.gte] = minCalories;
      }
      if (maxCalories !== undefined && maxCalories !== null) {
        calorieConditions[Op.lte] = maxCalories;
      }
      if (Object.keys(calorieConditions).length > 0) {
        where.calories = calorieConditions;
      }
    }

    // Build attributes - exclude allNutrients by default
    const attributes = includeNutrients ? undefined : { exclude: ['allNutrients'] };

    // Get full food records
    const foods = await Food.findAll({
      where,
      ...(attributes && { attributes }),
      limit,
      offset,
      order: [['id', 'ASC']]
    });

    return foods;
  }

  /**
   * Count search results with filters
   * @param {string} query - Search query string
   * @param {Object} filters - Filter options (minCalories, maxCalories)
   * @returns {Promise<number>} - Total count
   */
  async countSearch(query, filters = {}) {
    const { minCalories, maxCalories } = filters;

    // Escape FTS5 query string
    const escapedQuery = query.replace(/"/g, '""');

    // Get matching IDs from FTS5
    const ftsQuery = `
      SELECT rowid 
      FROM foods_fts 
      WHERE foods_fts MATCH ?
    `;

    let ftsResults;
    try {
      [ftsResults] = await sequelize.query(ftsQuery, {
        replacements: [escapedQuery]
      });
    } catch (error) {
      console.error('FTS5 count error:', error.message);
      return 0;
    }

    if (!ftsResults || ftsResults.length === 0) {
      return 0;
    }

    const foodIds = ftsResults.map(r => r.rowid);

    // Build where clause with calorie filters
    const where = {
      id: {
        [Op.in]: foodIds
      }
    };

    if (minCalories !== undefined && minCalories !== null) {
      where.calories = { [Op.gte]: minCalories };
    }
    if (maxCalories !== undefined && maxCalories !== null) {
      if (where.calories) {
        where.calories[Op.lte] = maxCalories;
      } else {
        where.calories = { [Op.lte]: maxCalories };
      }
    }

    return await Food.count({ where });
  }

  /**
   * Find food by ID
   * @param {number} id - Food ID
   * @param {boolean} includeNutrients - Whether to include allNutrients field
   * @returns {Promise<Food|null>} - Food instance or null
   */
  async findById(id, includeNutrients = false) {
    const attributes = includeNutrients ? undefined : { exclude: ['allNutrients'] };
    return await Food.findByPk(id, attributes ? { attributes } : {});
  }

  /**
   * Find food by FDC ID
   * @param {number} fdcId - Food Data Central ID
   * @returns {Promise<Food|null>} - Food instance or null
   */
  async findByFdcId(fdcId) {
    return await Food.findOne({
      where: { fdcId }
    });
  }
}

export default new FoodRepository();

