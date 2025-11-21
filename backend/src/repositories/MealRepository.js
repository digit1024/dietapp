import Meal from '../models/Meal.js';

class MealRepository {
  async findAll() {
    return await Meal.findAll();
  }

  async findById(id) {
    return await Meal.findByPk(id);
  }

  async findByDate(date) {
    return await Meal.findAll({
      where: { date },
      order: [['time', 'ASC']]
    });
  }

  async create(mealData) {
    return await Meal.create(mealData);
  }

  async update(id, updateData) {
    const meal = await Meal.findByPk(id);
    if (!meal) return null;

    return await meal.update(updateData);
  }

  async delete(id) {
    const meal = await Meal.findByPk(id);
    if (!meal) return false;

    await meal.destroy();
    return true;
  }

  async getDailySummary(date) {
    const meals = await this.findByDate(date);

    const summary = meals.reduce((acc, meal) => ({
      totalCalories: acc.totalCalories + meal.calories,
      totalProtein: acc.totalProtein + (meal.protein || 0),
      totalCarbs: acc.totalCarbs + (meal.carbs || 0),
      totalFat: acc.totalFat + (meal.fat || 0),
      mealCount: acc.mealCount + 1
    }), {
      totalCalories: 0,
      totalProtein: 0,
      totalCarbs: 0,
      totalFat: 0,
      mealCount: 0
    });

    return {
      date,
      ...summary,
      meals
    };
  }
}

export default new MealRepository();