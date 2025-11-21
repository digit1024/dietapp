import PropTypes from 'prop-types';
import './SummaryCards.css';

const SummaryCards = ({ summary }) => {
  if (!summary) {
    return null;
  }

  return (
    <div className="summary-cards">
      <div className="summary-card calories">
        <div className="card-icon">🔥</div>
        <div className="card-content">
          <div className="card-value">{Math.round(summary.totalCalories)}</div>
          <div className="card-label">Calories</div>
        </div>
      </div>
      
      <div className="summary-card protein">
        <div className="card-icon">💪</div>
        <div className="card-content">
          <div className="card-value">{Math.round(summary.totalProtein)}g</div>
          <div className="card-label">Protein</div>
        </div>
      </div>
      
      <div className="summary-card carbs">
        <div className="card-icon">🍞</div>
        <div className="card-content">
          <div className="card-value">{Math.round(summary.totalCarbs)}g</div>
          <div className="card-label">Carbs</div>
        </div>
      </div>
      
      <div className="summary-card fats">
        <div className="card-icon">🥑</div>
        <div className="card-content">
          <div className="card-value">{Math.round(summary.totalFats)}g</div>
          <div className="card-label">Fats</div>
        </div>
      </div>
    </div>
  );
};

SummaryCards.propTypes = {
  summary: PropTypes.shape({
    totalCalories: PropTypes.number,
    totalProtein: PropTypes.number,
    totalCarbs: PropTypes.number,
    totalFats: PropTypes.number,
  }),
};

export default SummaryCards;
