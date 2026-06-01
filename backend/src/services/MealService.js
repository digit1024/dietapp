import MealRepository from '../repositories/MealRepository.js';

class MealService {
  getMealTypeByTime(time) {
    const hour = parseInt(time.split(':')[0]);

    if (hour >= 6 && hour < 11) return 'breakfast';    // 6 AM - 10:59 AM
    if (hour >= 11 && hour < 14) return 'lunch';       // 11 AM - 1:59 PM
    if (hour >= 14 && hour < 17) return 'snack';       // 2 PM - 4:59 PM
    if (hour >= 17 && hour < 21) return 'dinner';      // 5 PM - 8:59 PM
    return 'other';                                    // 9 PM - 5:59 AM
  }

  async getAllMeals(options = {}) {
    const { date, pagination } = options;
    
    // If date is specified and no pagination requested, return all meals for that date
    if (date && !pagination) {
      return await this.getMealsByDate(date);
    }

    // Apply pagination
    const repositoryOptions = {
      date: date || null,
      ...(pagination?.offset !== undefined && { offset: pagination.offset }),
      ...(pagination?.limit && { limit: pagination.limit }),
      ...(pagination?.after && { after: pagination.after })
    };

    const meals = await MealRepository.findAll(repositoryOptions);
    
    return meals.map(meal => ({
      ...meal.toJSON(),
      mealType: this.getMealTypeByTime(meal.time)
    }));
  }

  async countMeals(options = {}) {
    const { date } = options;
    return await MealRepository.count({ date: date || null });
  }

  async getMealById(id) {
    return await MealRepository.findById(id);
  }

  async getMealsByDate(date) {
    const meals = await MealRepository.findByDate(date);
    return meals.map(meal => ({
      ...meal.toJSON(),
      mealType: this.getMealTypeByTime(meal.time)
    }));
  }

  async createMeal(mealData) {
    const mealType = this.getMealTypeByTime(mealData.time);
    const mealWithType = {
      ...mealData,
      mealType
    };

    return await MealRepository.create(mealWithType);
  }

  async updateMeal(id, updateData) {
    if (updateData.time) {
      updateData.mealType = this.getMealTypeByTime(updateData.time);
    }

    return await MealRepository.update(id, updateData);
  }

  async deleteMeal(id) {
    return await MealRepository.delete(id);
  }

  async getDailySummary(date) {
    const summary = await MealRepository.getDailySummary(date);

    // Add meal types to each meal
    const mealsWithTypes = summary.meals.map(meal => ({
      ...meal.toJSON(),
      mealType: this.getMealTypeByTime(meal.time)
    }));

    return {
      ...summary,
      meals: mealsWithTypes
    };
  }

  async getMealsByTypeAndDate(mealType, date) {
    const meals = await this.getMealsByDate(date);
    return meals.filter(meal => meal.mealType === mealType);
  }

  async getWeeklySummary(endDate, days = 7) {
    const count = Math.min(Math.max(parseInt(days, 10) || 7, 1), 31);
    const end = new Date(`${endDate}T12:00:00`);
    const summaries = [];

    for (let i = count - 1; i >= 0; i--) {
      const d = new Date(end);
      d.setDate(d.getDate() - i);
      const dateStr = d.toISOString().split('T')[0];
      const daily = await this.getDailySummary(dateStr);
      summaries.push({
        date: dateStr,
        totalCalories: daily.totalCalories,
        totalProtein: daily.totalProtein,
        totalCarbs: daily.totalCarbs,
        totalFat: daily.totalFat,
        mealCount: daily.mealCount,
      });
    }

    const totals = summaries.reduce(
      (acc, day) => ({
        calories: acc.calories + day.totalCalories,
        protein: acc.protein + day.totalProtein,
        carbs: acc.carbs + day.totalCarbs,
        fat: acc.fat + day.totalFat,
      }),
      { calories: 0, protein: 0, carbs: 0, fat: 0 }
    );

    return {
      endDate,
      days: count,
      summaries,
      averages: {
        calories: summaries.length ? totals.calories / summaries.length : 0,
        protein: summaries.length ? totals.protein / summaries.length : 0,
        carbs: summaries.length ? totals.carbs / summaries.length : 0,
        fat: summaries.length ? totals.fat / summaries.length : 0,
      },
    };
  }
}

export default new MealService();