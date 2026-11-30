import { useState } from 'react';
import PropTypes from 'prop-types';
import { MEAL_TYPES, MEAL_TYPE_LABELS } from '../../utils/constants';
import './EditMealModal.css';

const EMPTY_FORM = {
  name: '',
  mealType: MEAL_TYPES.BREAKFAST,
  calories: '',
  protein: '',
  carbs: '',
  fats: '',
};

const EditMealModal = ({ meal, isOpen, onClose, onSubmit }) => {
  const [formData, setFormData] = useState(EMPTY_FORM);
  const [prevMeal, setPrevMeal] = useState(meal);

  if (meal !== prevMeal) {
    setPrevMeal(meal);
    setFormData(
      meal
        ? {
            name: meal.name,
            mealType: meal.mealType || MEAL_TYPES.BREAKFAST,
            calories: meal.calories,
            protein: meal.protein || '',
            carbs: meal.carbs || '',
            fats: meal.fats || '',
          }
        : EMPTY_FORM
    );
  }

  const handleChange = (e) => {
    const { name, value } = e.target;
    setFormData(prev => ({ ...prev, [name]: value }));
  };

  const handleSubmit = async (e) => {
    e.preventDefault();
    try {
      await onSubmit(meal.id, formData);
      onClose();
    } catch (error) {
      console.error('Error updating meal:', error);
    }
  };

  if (!isOpen || !meal) {
    return null;
  }

  return (
    <div className="modal-overlay" onClick={onClose}>
      <div className="modal-content" onClick={(e) => e.stopPropagation()}>
        <div className="modal-header">
          <h2>✏️ Edit Meal</h2>
          <button className="modal-close" onClick={onClose} aria-label="Close">
            &times;
          </button>
        </div>

        <form onSubmit={handleSubmit}>
          <div className="form-grid">
            <div className="form-group">
              <label htmlFor="edit-name">Meal Name *</label>
              <input
                type="text"
                id="edit-name"
                name="name"
                value={formData.name}
                onChange={handleChange}
                required
              />
            </div>

            <div className="form-group">
              <label htmlFor="edit-mealType">Meal Type</label>
              <select
                id="edit-mealType"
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
              <label htmlFor="edit-calories">Calories *</label>
              <input
                type="number"
                id="edit-calories"
                name="calories"
                value={formData.calories}
                onChange={handleChange}
                required
                min="0"
              />
            </div>

            <div className="form-group">
              <label htmlFor="edit-protein">Protein (g)</label>
              <input
                type="number"
                id="edit-protein"
                name="protein"
                value={formData.protein}
                onChange={handleChange}
                step="0.1"
                min="0"
              />
            </div>

            <div className="form-group">
              <label htmlFor="edit-carbs">Carbs (g)</label>
              <input
                type="number"
                id="edit-carbs"
                name="carbs"
                value={formData.carbs}
                onChange={handleChange}
                step="0.1"
                min="0"
              />
            </div>

            <div className="form-group">
              <label htmlFor="edit-fats">Fats (g)</label>
              <input
                type="number"
                id="edit-fats"
                name="fats"
                value={formData.fats}
                onChange={handleChange}
                step="0.1"
                min="0"
              />
            </div>
          </div>

          <div className="modal-actions">
            <button type="submit" className="btn-primary">
              Save Changes
            </button>
            <button type="button" onClick={onClose} className="btn-secondary">
              Cancel
            </button>
          </div>
        </form>
      </div>
    </div>
  );
};

EditMealModal.propTypes = {
  meal: PropTypes.object,
  isOpen: PropTypes.bool.isRequired,
  onClose: PropTypes.func.isRequired,
  onSubmit: PropTypes.func.isRequired,
};

export default EditMealModal;
