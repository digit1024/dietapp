import { useState, useEffect } from 'react';
import { getDailySummary } from '../services/api';
import { getToday, addDays, formatDateDisplay } from '../utils/dateUtils';

/**
 * Custom hook to fetch calories data for the past N days (including today)
 */
export const useHistoricalCalories = (days = 10) => {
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
        setError(err.message);
        console.error('Error fetching historical calories:', err);
      } finally {
        setLoading(false);
      }
    };

    fetchHistoricalData();
  }, [days]);

  return { data, loading, error };
};




