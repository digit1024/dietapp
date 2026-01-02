import Meal from '../models/Meal.js';
import { Op } from 'sequelize';

class MealRepository {
  async findAll(options = {}) {
    const { offset, limit, after, date } = options;
    const where = {};
    const order = [['date', 'DESC'], ['time', 'ASC']];

    // Date filter
    if (date) {
      where.date = date;
    }

    // Cursor-based pagination
    if (after) {
      where.id = { [Op.gt]: after };
    }

    const queryOptions = {
      where,
      order,
      ...(limit && { limit }),
      ...(offset !== undefined && { offset })
    };

    return await Meal.findAll(queryOptions);
  }

  async count(options = {}) {
    const { date } = options;
    const where = {};

    if (date) {
      where.date = date;
    }

    return await Meal.count({ where });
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