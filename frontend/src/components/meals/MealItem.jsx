import PropTypes from 'prop-types';
import { MEAL_TYPE_ICONS } from '../../utils/constants';
import './MealItem.css';

const MealItem = ({ meal, onEdit, onDelete }) => {
  const handleDelete = () => {
    if (window.confirm('Are you sure you want to delete this meal?')) {
      onDelete(meal.id);
    }
  };

  return (
    <div className="meal-item">
      <div className="meal-type-badge">
        {MEAL_TYPE_ICONS[meal.mealType] || '📝'}
      </div>
      
      <div className="meal-info">
        <div className="meal-name">{meal.name}</div>
        <div className="meal-macros">
          <span>🔥 {Math.round(meal.calories)} cal</span>
          <span>💪 {Math.round(meal.protein)}g</span>
          <span>🍞 {Math.round(meal.carbs)}g</span>
          <span>🥑 {Math.round(meal.fats)}g</span>
        </div>
      </div>
      
      <div className="meal-actions">
        <button onClick={() => onEdit(meal)} className="btn-edit">
          ✏️ Edit
        </button>
        <button onClick={handleDelete} className="btn-delete">
          🗑️ Delete
        </button>
      </div>
    </div>
  );
};

MealItem.propTypes = {
  meal: PropTypes.shape({
    id: PropTypes.number.isRequired,
    name: PropTypes.string.isRequired,
    calories: PropTypes.number.isRequired,
    protein: PropTypes.number,
    carbs: PropTypes.number,
    fats: PropTypes.number,
    mealType: PropTypes.string,
  }).isRequired,
  onEdit: PropTypes.func.isRequired,
  onDelete: PropTypes.func.isRequired,
};

export default MealItem;
