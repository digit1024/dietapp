/**
 * Pagination utilities
 */

const DEFAULT_LIMIT = 20;
const MAX_LIMIT = 100;

/**
 * Parse and validate pagination parameters
 * @param {Object} query - Request query parameters
 * @returns {Object} - Normalized pagination parameters
 */
export const parsePaginationParams = (query) => {
  const page = Math.max(1, parseInt(query.page) || 1);
  const limit = Math.min(MAX_LIMIT, Math.max(1, parseInt(query.limit) || DEFAULT_LIMIT));
  const after = query.after ? parseInt(query.after) : null;

  return {
    page,
    limit,
    after,
    offset: (page - 1) * limit
  };
};

/**
 * Calculate pagination metadata for offset-based pagination
 * @param {number} page - Current page
 * @param {number} limit - Items per page
 * @param {number} total - Total number of items
 * @returns {Object} - Pagination metadata
 */
export const getOffsetPaginationMeta = (page, limit, total) => {
  const totalPages = Math.ceil(total / limit);

  return {
    page,
    limit,
    total,
    totalPages,
    hasNext: page < totalPages,
    hasPrev: page > 1
  };
};

/**
 * Calculate pagination metadata for cursor-based pagination
 * @param {number} limit - Items per page
 * @param {number} count - Number of items in current page
 * @param {number|null} lastId - ID of the last item in current page
 * @returns {Object} - Pagination metadata
 */
export const getCursorPaginationMeta = (limit, count, lastId) => {
  const hasNext = count === limit && lastId !== null;
  return {
    limit,
    hasNext,
    nextCursor: hasNext ? lastId : null
  };
};

/**
 * Determine if pagination should be applied
 * For date-filtered queries, pagination is optional (usually small datasets)
 * @param {string|null} date - Date filter
 * @param {Object} paginationParams - Pagination parameters
 * @returns {boolean} - Whether to apply pagination
 */
export const shouldPaginate = (date, paginationParams) => {
  // If date is specified and no explicit pagination requested, skip pagination
  if (date && !paginationParams.page && !paginationParams.after) {
    return false;
  }
  return true;
};

