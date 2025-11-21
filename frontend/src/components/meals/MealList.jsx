import PropTypes from 'prop-types';
import MealItem from './MealItem';
import './MealList.css';

const MealList = ({ meals, loading, onEdit, onDelete }) => {
  if (loading) {
    return (
      <section className="meals-section">
        <h2>📋 Today's Meals</h2>
        <div className="loading">Loading meals...</div>
      </section>
    );
  }

  if (!meals || meals.length === 0) {
    return (
      <section className="meals-section">
        <h2>📋 Today's Meals</h2>
        <div className="empty-state">
          <div className="empty-icon">🍽️</div>
          <p>No meals logged for this day yet.</p>
          <p className="empty-hint">Add your first meal above!</p>
        </div>
      </section>
    );
  }

  return (
    <section className="meals-section">
      <h2>📋 Today's Meals ({meals.length})</h2>
      <div className="meals-list">
        {meals.map((meal) => (
          <MealItem
            key={meal.id}
            meal={meal}
            onEdit={onEdit}
            onDelete={onDelete}
          />
        ))}
      </div>
    </section>
  );
};

MealList.propTypes = {
  meals: PropTypes.arrayOf(PropTypes.object),
  loading: PropTypes.bool,
  onEdit: PropTypes.func.isRequired,
  onDelete: PropTypes.func.isRequired,
};

export default MealList;
