import PropTypes from 'prop-types';
import { addDays, getToday } from '../../utils/dateUtils';
import './DateSelector.css';

const DateSelector = ({ selectedDate, onDateChange }) => {
  const handlePrevDay = () => {
    onDateChange(addDays(selectedDate, -1));
  };

  const handleNextDay = () => {
    onDateChange(addDays(selectedDate, 1));
  };

  const handleToday = () => {
    onDateChange(getToday());
  };

  return (
    <div className="date-selector">
      <button onClick={handlePrevDay} className="btn-icon" aria-label="Previous day">
        ◀
      </button>
      <input
        type="date"
        value={selectedDate}
        onChange={(e) => onDateChange(e.target.value)}
        className="date-input"
      />
      <button onClick={handleNextDay} className="btn-icon" aria-label="Next day">
        ▶
      </button>
      <button onClick={handleToday} className="btn-secondary">
        Today
      </button>
    </div>
  );
};

DateSelector.propTypes = {
  selectedDate: PropTypes.string.isRequired,
  onDateChange: PropTypes.func.isRequired,
};

export default DateSelector;
