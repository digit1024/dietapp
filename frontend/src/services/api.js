/**
 * API Service
 * Handles all HTTP requests to the backend
 */

// Use environment variable or default to relative path for production
// In production, the frontend is served from the same origin as the backend
const API_BASE = import.meta.env.VITE_API_BASE_URL || '/api/v1';

/**
 * Generic fetch wrapper with error handling
 */
const fetchWithErrorHandling = async (url, options = {}) => {
  try {
    const response = await fetch(url, {
      headers: {
        'Content-Type': 'application/json',
        ...options.headers,
      },
      ...options,
    });

    // Handle 204 No Content
    if (response.status === 204) {
      return { success: true };
    }

    const data = await response.json();

    if (!response.ok) {
      throw new Error(data.error || 'Request failed');
    }

    return data;
  } catch (error) {
    console.error('API Error:', error);
    throw error;
  }
};

/**
 * Get all meals with optional filtering and pagination
 * @param {Object} options - Query options
 * @param {string} options.date - Filter by date (YYYY-MM-DD or 'today')
 * @param {number} options.page - Page number for offset-based pagination
 * @param {number} options.limit - Number of items per page (default: 20, max: 100)
 * @param {number} options.after - Cursor ID for cursor-based pagination
 * @returns {Promise<Object>} Response with data and optional pagination metadata
 */
export const getAllMeals = async (options = {}) => {
  const { date, page, limit, after } = options;
  const params = new URLSearchParams();
  
  if (date) params.append('date', date);
  if (page) params.append('page', page.toString());
  if (limit) params.append('limit', limit.toString());
  if (after) params.append('after', after.toString());
  
  const queryString = params.toString();
  const url = `${API_BASE}/meals${queryString ? `?${queryString}` : ''}`;
  const response = await fetchWithErrorHandling(url);
  
  return {
    meals: response.data || [],
    count: response.count || 0,
    pagination: response.pagination || null
  };
};

/**
 * Get meal by ID
 */
export const getMealById = async (id) => {
  const response = await fetchWithErrorHandling(`${API_BASE}/meals/${id}`);
  return response.data;
};

/**
 * Create new meal
 */
export const createMeal = async (mealData) => {
  const response = await fetchWithErrorHandling(`${API_BASE}/meals`, {
    method: 'POST',
    body: JSON.stringify(mealData),
  });
  return response.data;
};

/**
 * Update meal
 */
export const updateMeal = async (id, mealData) => {
  const response = await fetchWithErrorHandling(`${API_BASE}/meals/${id}`, {
    method: 'PUT',
    body: JSON.stringify(mealData),
  });
  return response.data;
};

/**
 * Delete meal
 */
export const deleteMeal = async (id) => {
  await fetchWithErrorHandling(`${API_BASE}/meals/${id}`, {
    method: 'DELETE',
  });
};

/**
 * Get daily summary
 */
export const getDailySummary = async (date) => {
  const response = await fetchWithErrorHandling(`${API_BASE}/meals/summary/${date}`);
  return response.data;
};

/**
 * Convert frontend meal data to backend format
 */
export const convertToBackendFormat = (frontendMeal) => {
  return {
    mealName: frontendMeal.name,
    date: frontendMeal.date,
    time: getTimeForMealType(frontendMeal.mealType),
    quantity: 1, // Default quantity
    unit: 'serving', // Default unit
    calories: frontendMeal.calories,
    protein: frontendMeal.protein || 0,
    carbs: frontendMeal.carbs || 0,
    fat: frontendMeal.fats || 0,
    fiber: 0, // Default
    sugar: 0, // Default
    notes: '' // Default
  };
};

/**
 * Convert backend meal data to frontend format
 */
export const convertToFrontendFormat = (backendMeal) => {
  return {
    id: backendMeal.id,
    name: backendMeal.mealName,
    calories: backendMeal.calories,
    protein: backendMeal.protein,
    carbs: backendMeal.carbs,
    fats: backendMeal.fat,
    date: backendMeal.date,
    mealType: getMealTypeFromTime(backendMeal.time),
    time: backendMeal.time,
    quantity: backendMeal.quantity,
    unit: backendMeal.unit,
    createdAt: backendMeal.createdAt
  };
};

/**
 * Get time based on meal type
 */
const getTimeForMealType = (mealType) => {
  const times = {
    breakfast: '09:00',
    lunch: '14:00',
    dinner: '19:00',
    snack: '16:00',
    other: '20:00'
  };
  return times[mealType] || '12:00';
};

/**
 * Get meal type based on time
 */
const getMealTypeFromTime = (time) => {
  const hour = parseInt(time.split(':')[0]);

  if (hour >= 6 && hour < 11) return 'breakfast';
  if (hour >= 11 && hour < 14) return 'lunch';
  if (hour >= 14 && hour < 17) return 'snack';
  if (hour >= 17 && hour < 21) return 'dinner';
  return 'other';
};
