import { useState } from 'react';
import PropTypes from 'prop-types';
import { MEAL_TYPES, MEAL_TYPE_LABELS } from '../../utils/constants';
import './MealForm.css';

const MealForm = ({ onSubmit, onSuccess }) => {
  const [formData, setFormData] = useState({
    name: '',
    mealType: MEAL_TYPES.BREAKFAST,
    calories: '',
    protein: '',
    carbs: '',
    fats: '',
  });

  const handleChange = (e) => {
    const { name, value } = e.target;
    setFormData(prev => ({ ...prev, [name]: value }));
  };

  const handleSubmit = async (e) => {
    e.preventDefault();
    
    try {
      await onSubmit(formData);
      
      // Reset form
      setFormData({
        name: '',
        mealType: MEAL_TYPES.BREAKFAST,
        calories: '',
        protein: '',
        carbs: '',
        fats: '',
      });
      
      if (onSuccess) {
        onSuccess('Meal added successfully! 🎉');
      }
    } catch (error) {
      console.error('Error submitting meal:', error);
    }
  };

  return (
    <section className="meal-form-section">
      <h2>➕ Add Meal</h2>
      <form onSubmit={handleSubmit} className="meal-form">
        <div className="form-grid">
          <div className="form-group">
            <label htmlFor="name">Meal Name *</label>
            <input
              type="text"
              id="name"
              name="name"
              value={formData.name}
              onChange={handleChange}
              placeholder="e.g., Chicken Salad"
              required
            />
          </div>

          <div className="form-group">
            <label htmlFor="mealType">Meal Type</label>
            <select
              id="mealType"
              name="mealType"
              value={formData.mealType}
              onChange={handleChange}
            >
              {Object.entries(MEAL_TYPE_LABELS).map(([value, label]) => (
                <option key={value} value={value}>
                  {label}
                </option>
              ))}
            </select>
          </div>

          <div className="form-group">
            <label htmlFor="calories">Calories *</label>
            <input
              type="number"
              id="calories"
              name="calories"
              value={formData.calories}
              onChange={handleChange}
              placeholder="250"
              required
              min="0"
            />
          </div>

          <div className="form-group">
            <label htmlFor="protein">Protein (g)</label>
            <input
              type="number"
              id="protein"
              name="protein"
              value={formData.protein}
              onChange={handleChange}
              placeholder="25"
              step="0.1"
              min="0"
            />
          </div>

          <div className="form-group">
            <label htmlFor="carbs">Carbs (g)</label>
            <input
              type="number"
              id="carbs"
              name="carbs"
              value={formData.carbs}
              onChange={handleChange}
              placeholder="30"
              step="0.1"
              min="0"
            />
          </div>

          <div className="form-group">
            <label htmlFor="fats">Fats (g)</label>
            <input
              type="number"
              id="fats"
              name="fats"
              value={formData.fats}
              onChange={handleChange}
              placeholder="10"
              step="0.1"
              min="0"
            />
          </div>
        </div>

        <button type="submit" className="btn-primary">
          Add Meal
        </button>
      </form>
    </section>
  );
};

MealForm.propTypes = {
  onSubmit: PropTypes.func.isRequired,
  onSuccess: PropTypes.func,
};

export default MealForm;
