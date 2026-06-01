import { useState, useEffect } from 'react';
import {
  createMeal as apiCreateMeal,
  updateMeal as apiUpdateMeal,
  deleteMeal as apiDeleteMeal,
  getDailySummary,
  convertToBackendFormat,
  convertToFrontendFormat,
  ApiAuthError,
} from '../services/api';
import { useAuth } from '../auth/useAuth.js';

/**
 * Custom hook for managing meals data
 */
export const useMeals = (selectedDate) => {
  const { handleAuthFailure } = useAuth();
  const [meals, setMeals] = useState([]);
  const [summary, setSummary] = useState(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState(null);

  const handleApiError = (err) => {
    if (err instanceof ApiAuthError) {
      handleAuthFailure(err.message);
      return 'API key invalid or revoked. Unlock again or set up a new key.';
    }
    return err.message;
  };

  // Fetch data when date changes
  useEffect(() => {
    fetchData();
  }, [selectedDate]);

  const fetchData = async () => {
    try {
      setLoading(true);
      setError(null);
      const summaryData = await getDailySummary(selectedDate);

      // Convert backend meals to frontend format
      const frontendMeals = summaryData.meals ? summaryData.meals.map(convertToFrontendFormat) : [];

      // Update summary with converted meals and convert totalFat to totalFats
      const { totalFat, ...restSummary } = summaryData;
      // Ensure totalFats is always a valid number (handle undefined, null, or NaN)
      const totalFatsValue = (totalFat !== undefined && totalFat !== null && !isNaN(totalFat)) 
        ? Number(totalFat) 
        : 0;
      const frontendSummary = {
        ...restSummary,
        totalFats: totalFatsValue, // Convert totalFat to totalFats for frontend
        meals: frontendMeals
      };

      setSummary(frontendSummary);
      setMeals(frontendMeals);
    } catch (err) {
      setError(handleApiError(err));
      console.error('Error fetching meals:', err);
    } finally {
      setLoading(false);
    }
  };

  const createMeal = async (mealData) => {
    try {
      // Convert frontend data to backend format
      const backendMealData = convertToBackendFormat({ ...mealData, date: selectedDate });
      const newMeal = await apiCreateMeal(backendMealData);
      await fetchData(); // Refresh data
      return convertToFrontendFormat(newMeal);
    } catch (err) {
      setError(handleApiError(err));
      throw err;
    }
  };

  const updateMeal = async (id, mealData) => {
    try {
      // Convert frontend data to backend format
      const backendMealData = convertToBackendFormat(mealData);
      const updated = await apiUpdateMeal(id, backendMealData);
      await fetchData(); // Refresh data
      return convertToFrontendFormat(updated);
    } catch (err) {
      setError(handleApiError(err));
      throw err;
    }
  };

  const deleteMeal = async (id) => {
    try {
      await apiDeleteMeal(id);
      await fetchData(); // Refresh data
    } catch (err) {
      setError(handleApiError(err));
      throw err;
    }
  };

  return {
    meals,
    summary,
    loading,
    error,
    createMeal,
    updateMeal,
    deleteMeal,
    refresh: fetchData,
  };
};
