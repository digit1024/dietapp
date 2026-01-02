import { useState } from 'react';
import PropTypes from 'prop-types';
import {
  LineChart,
  Line,
  XAxis,
  YAxis,
  CartesianGrid,
  Tooltip,
  Legend,
  ResponsiveContainer
} from 'recharts';
import { useHistoricalCalories } from '../../hooks/useHistoricalCalories';
import './CaloriesChart.css';

const CaloriesChart = ({ goalCalories = 2500 }) => {
  const { data, loading, error } = useHistoricalCalories(10);
  const [customGoal, setCustomGoal] = useState(goalCalories);

  if (loading) {
    return (
      <section className="chart-section">
        <div className="chart-header">
          <h2>📊 Calories Trend (Last 10 Days)</h2>
        </div>
        <div className="chart-loading">Loading chart data...</div>
      </section>
    );
  }

  if (error) {
    return (
      <section className="chart-section">
        <div className="chart-header">
          <h2>📊 Calories Trend (Last 10 Days)</h2>
        </div>
        <div className="chart-error">⚠️ {error}</div>
      </section>
    );
  }

  // Prepare chart data with goal line
  const chartData = data.map(item => ({
    ...item,
    goal: customGoal
  }));

  return (
    <section className="chart-section">
      <div className="chart-header">
        <h2>📊 Calories Trend (Last 10 Days)</h2>
        <div className="goal-control">
          <label htmlFor="goal-input">Goal:</label>
          <input
            id="goal-input"
            type="number"
            min="0"
            step="100"
            value={customGoal}
            onChange={(e) => setCustomGoal(Number(e.target.value))}
            className="goal-input"
          />
          <span className="goal-unit">cal</span>
        </div>
      </div>
      
      <div className="chart-container">
        <ResponsiveContainer width="100%" height={300}>
          <LineChart data={chartData} margin={{ top: 5, right: 30, left: 20, bottom: 5 }}>
            <CartesianGrid strokeDasharray="3 3" stroke="#e0e0e0" />
            <XAxis 
              dataKey="shortDate" 
              stroke="#666"
              tick={{ fontSize: 12 }}
            />
            <YAxis 
              stroke="#666"
              tick={{ fontSize: 12 }}
              label={{ value: 'Calories', angle: -90, position: 'insideLeft' }}
            />
            <Tooltip 
              contentStyle={{ 
                backgroundColor: '#fff', 
                border: '1px solid #ccc',
                borderRadius: '4px'
              }}
              formatter={(value) => [Math.round(value), 'cal']}
              labelFormatter={(label) => `Date: ${label}`}
            />
            <Legend />
            <Line
              type="monotone"
              dataKey="calories"
              stroke="#ff6b6b"
              strokeWidth={3}
              dot={{ fill: '#ff6b6b', r: 5 }}
              activeDot={{ r: 7 }}
              name="Calories Consumed"
            />
            <Line
              type="monotone"
              dataKey="goal"
              stroke="#51cf66"
              strokeWidth={2}
              strokeDasharray="5 5"
              dot={false}
              name="Goal"
            />
          </LineChart>
        </ResponsiveContainer>
      </div>
    </section>
  );
};

CaloriesChart.propTypes = {
  goalCalories: PropTypes.number
};

export default CaloriesChart;




