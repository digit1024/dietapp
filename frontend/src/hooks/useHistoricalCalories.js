import { useState, useEffect } from 'react';
import { getDailySummary, ApiAuthError } from '../services/api';
import { useAuth } from '../auth/useAuth.js';
import { getToday, addDays, formatDateDisplay } from '../utils/dateUtils';

/**
 * Custom hook to fetch calories data for the past N days (including today)
 */
export const useHistoricalCalories = (days = 10) => {
  const { handleAuthFailure } = useAuth();
  const [data, setData] = useState([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState(null);

  useEffect(() => {
    const fetchHistoricalData = async () => {
      try {
        setLoading(true);
        setError(null);

        const today = getToday();
        const dates = [];
        
        // Generate dates for the past N days including today
        for (let i = days - 1; i >= 0; i--) {
          const date = addDays(today, -i);
          dates.push(date);
        }

        // Fetch summary for each date
        const promises = dates.map(async (date) => {
          try {
            const summary = await getDailySummary(date);
            return {
              date,
              dateDisplay: formatDateDisplay(date),
              calories: summary.totalCalories || 0,
              shortDate: new Date(date + 'T00:00:00').toLocaleDateString('en-US', {
                month: 'short',
                day: 'numeric'
              })
            };
          } catch (err) {
            if (err instanceof ApiAuthError) {
              throw err;
            }
            // If a date has no data, return 0 calories
            return {
              date,
              dateDisplay: formatDateDisplay(date),
              calories: 0,
              shortDate: new Date(date + 'T00:00:00').toLocaleDateString('en-US', {
                month: 'short',
                day: 'numeric'
              })
            };
          }
        });

        const results = await Promise.all(promises);
        setData(results);
      } catch (err) {
        if (err instanceof ApiAuthError) {
          handleAuthFailure(err.message);
          setError('API key invalid or revoked');
        } else {
          setError(err.message);
        }
        console.error('Error fetching historical calories:', err);
      } finally {
        setLoading(false);
      }
    };

    fetchHistoricalData();
  }, [days, handleAuthFailure]);

  return { data, loading, error };
};




