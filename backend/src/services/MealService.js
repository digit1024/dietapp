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
}

export default new MealService();