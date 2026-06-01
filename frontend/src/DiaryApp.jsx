import { useState } from 'react';
import Header from './components/layout/Header';
import DateSelector from './components/layout/DateSelector';
import SummaryCards from './components/summary/SummaryCards';
import MealForm from './components/meals/MealForm';
import MealList from './components/meals/MealList';
import EditMealModal from './components/meals/EditMealModal';
import CaloriesChart from './components/charts/CaloriesChart';
import { useMeals } from './hooks/useMeals';
import { getToday } from './utils/dateUtils';
import './App.css';

function DiaryApp() {
  const [selectedDate, setSelectedDate] = useState(getToday());
  const [editingMeal, setEditingMeal] = useState(null);
  const [notification, setNotification] = useState(null);

  const { meals, summary, loading, error, createMeal, updateMeal, deleteMeal } =
    useMeals(selectedDate);

  const showNotification = (message, type = 'success') => {
    setNotification({ message, type });
    setTimeout(() => setNotification(null), 3000);
  };

  const handleCreateMeal = async (mealData) => {
    try {
      await createMeal(mealData);
      showNotification('Meal added successfully!');
    } catch (err) {
      showNotification(err.message, 'error');
    }
  };

  const handleUpdateMeal = async (id, mealData) => {
    try {
      await updateMeal(id, mealData);
      showNotification('Meal updated successfully!');
      setEditingMeal(null);
    } catch (err) {
      showNotification(err.message, 'error');
    }
  };

  const handleDeleteMeal = async (id) => {
    try {
      await deleteMeal(id);
      showNotification('Meal deleted successfully!');
    } catch (err) {
      showNotification(err.message, 'error');
    }
  };

  return (
    <div className="app">
      <div className="container">
        <Header />

        <section className="summary-section">
          <DateSelector selectedDate={selectedDate} onDateChange={setSelectedDate} />
          <SummaryCards summary={summary} />
        </section>

        <CaloriesChart goalCalories={2500} />

        {error && (
          <div className="error-message">
            {error}
          </div>
        )}

        <MealForm onSubmit={handleCreateMeal} />

        <MealList
          meals={meals}
          loading={loading}
          onEdit={setEditingMeal}
          onDelete={handleDeleteMeal}
        />

        <EditMealModal
          meal={editingMeal}
          isOpen={!!editingMeal}
          onClose={() => setEditingMeal(null)}
          onSubmit={handleUpdateMeal}
        />

        {notification && (
          <div className={`notification ${notification.type}`}>
            {notification.message}
          </div>
        )}
      </div>
    </div>
  );
}

export default DiaryApp;
