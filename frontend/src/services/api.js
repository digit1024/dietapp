/**
 * API Service
 * Handles all HTTP requests to the backend
 */

import { getApiKey } from '../auth/session.js';

// Use environment variable or default to relative path for production
// In production, the frontend is served from the same origin as the backend
export const API_BASE = import.meta.env.VITE_API_BASE_URL || '/api/v1';

export class ApiAuthError extends Error {
  constructor(message, code) {
    super(message);
    this.name = 'ApiAuthError';
    this.code = code;
  }
}

function buildAuthHeaders(extra = {}) {
  const headers = {
    'Content-Type': 'application/json',
    ...extra,
  };
  const key = getApiKey();
  if (key) {
    headers.Authorization = `ApiKey ${key}`;
  }
  return headers;
}

/**
 * Check whether the server requires an API key.
 * Uses VITE_API_KEY_REQUIRED when set; otherwise probes GET /meals?limit=1.
 */
export async function probeAuthRequired() {
  const envFlag = import.meta.env.VITE_API_KEY_REQUIRED;
  if (envFlag === 'true' || envFlag === '1') return true;
  if (envFlag === 'false' || envFlag === '0') return false;

  try {
    const response = await fetch(`${API_BASE}/meals?limit=1`, {
      headers: { 'Content-Type': 'application/json' },
    });
    return response.status === 401;
  } catch {
    return true;
  }
}

/**
 * Generic fetch wrapper with error handling
 */
const fetchWithErrorHandling = async (url, options = {}) => {
  try {
    const response = await fetch(url, {
      ...options,
      headers: buildAuthHeaders(options.headers),
    });

    // Handle 204 No Content
    if (response.status === 204) {
      return { success: true };
    }

    const data = await response.json();

    if (response.status === 401) {
      throw new ApiAuthError(
        data.error || 'Invalid or missing API key',
        data.code || 'UNAUTHORIZED',
      );
    }

    if (!response.ok) {
      throw new Error(data.error || 'Request failed');
    }

    return data;
  } catch (error) {
    if (error instanceof ApiAuthError) {
      throw error;
    }
    console.error('API Error:', error);
    throw error;
  }
};

/**
 * Get all meals with optional filtering and pagination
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
    pagination: response.pagination || null,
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
    quantity: 1,
    unit: 'serving',
    calories: frontendMeal.calories,
    protein: frontendMeal.protein || 0,
    carbs: frontendMeal.carbs || 0,
    fat: frontendMeal.fats || 0,
    fiber: 0,
    sugar: 0,
    notes: '',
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
    createdAt: backendMeal.createdAt,
  };
};

const getTimeForMealType = (mealType) => {
  const times = {
    breakfast: '09:00',
    lunch: '14:00',
    dinner: '19:00',
    snack: '16:00',
    other: '20:00',
  };
  return times[mealType] || '12:00';
};

const getMealTypeFromTime = (time) => {
  const hour = parseInt(time.split(':')[0], 10);

  if (hour >= 6 && hour < 11) return 'breakfast';
  if (hour >= 11 && hour < 14) return 'lunch';
  if (hour >= 14 && hour < 17) return 'snack';
  if (hour >= 17 && hour < 21) return 'dinner';
  return 'other';
};
