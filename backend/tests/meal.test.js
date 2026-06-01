import request from 'supertest';
import app from '../src/app.js';
import Meal from '../src/models/Meal.js';
import { HTTP_STATUS } from '../src/config/constants.js';
import './helpers/testSetup.js';

const sampleMeal = (overrides = {}) => ({
  date: '2024-01-15',
  time: '12:30',
  mealName: 'Test Meal',
  quantity: 1,
  unit: 'serving',
  calories: 400,
  protein: 30,
  carbs: 50,
  fat: 10,
  ...overrides,
});

describe('Meal API Endpoints', () => {
  beforeEach(async () => {
    await Meal.destroy({ where: {}, truncate: true });
  });

  describe('GET /api/v1/meals', () => {
    it('should return empty array when no meals exist', async () => {
      const res = await request(app).get('/api/v1/meals');

      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
      expect(res.body.data).toEqual([]);
      expect(res.body.count).toBe(0);
    });

    it('should return all meals', async () => {
      await Meal.create(sampleMeal({ mealName: 'Breakfast', calories: 300 }));
      await Meal.create(sampleMeal({ mealName: 'Lunch', calories: 500, time: '13:00' }));

      const res = await request(app).get('/api/v1/meals');

      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
      expect(res.body.count).toBe(2);
      expect(res.body.data).toHaveLength(2);
    });
  });

  describe('GET /api/v1/meals/:id', () => {
    it('should return meal by ID', async () => {
      const meal = await Meal.create(sampleMeal());

      const res = await request(app).get(`/api/v1/meals/${meal.id}`);

      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
      expect(res.body.data.mealName).toBe('Test Meal');
      expect(res.body.data.calories).toBe(400);
    });

    it('should return 404 for non-existent meal', async () => {
      const res = await request(app).get('/api/v1/meals/9999');

      expect(res.status).toBe(HTTP_STATUS.NOT_FOUND);
      expect(res.body.success).toBe(false);
      expect(res.body.error).toBe('Meal not found');
    });
  });

  describe('POST /api/v1/meals', () => {
    it('should create a new meal with valid data', async () => {
      const mealData = sampleMeal({
        mealName: 'Chicken Salad',
        calories: 350,
      });

      const res = await request(app).post('/api/v1/meals').send(mealData);

      expect(res.status).toBe(HTTP_STATUS.CREATED);
      expect(res.body.success).toBe(true);
      expect(res.body.data.mealName).toBe('Chicken Salad');
      expect(res.body.data.calories).toBe(350);
      expect(res.body.data).toHaveProperty('id');
    });

    it('should return 400 when mealName is missing', async () => {
      const { mealName, ...data } = sampleMeal();
      const res = await request(app).post('/api/v1/meals').send(data);

      expect(res.status).toBe(HTTP_STATUS.BAD_REQUEST);
      expect(res.body.success).toBe(false);
    });

    it('should return 400 when calories is missing', async () => {
      const { calories, ...data } = sampleMeal();
      const res = await request(app).post('/api/v1/meals').send(data);

      expect(res.status).toBe(HTTP_STATUS.BAD_REQUEST);
      expect(res.body.success).toBe(false);
    });
  });

  describe('DELETE /api/v1/meals/:id', () => {
    it('should delete an existing meal', async () => {
      const meal = await Meal.create(sampleMeal());

      const res = await request(app).delete(`/api/v1/meals/${meal.id}`);

      expect(res.status).toBe(HTTP_STATUS.NO_CONTENT);

      const count = await Meal.count();
      expect(count).toBe(0);
    });

    it('should return 404 for non-existent meal', async () => {
      const res = await request(app).delete('/api/v1/meals/9999');

      expect(res.status).toBe(HTTP_STATUS.NOT_FOUND);
      expect(res.body.success).toBe(false);
    });
  });

  describe('GET /api/v1/meals/summary/:date', () => {
    it('should return daily summary with correct totals', async () => {
      const date = '2024-01-15';

      await Meal.create(
        sampleMeal({
          mealName: 'Breakfast',
          calories: 300,
          protein: 20,
          carbs: 40,
          fat: 10,
          date,
          time: '08:00',
        })
      );

      await Meal.create(
        sampleMeal({
          mealName: 'Lunch',
          calories: 500,
          protein: 30,
          carbs: 60,
          fat: 20,
          date,
          time: '12:30',
        })
      );

      const res = await request(app).get(`/api/v1/meals/summary/${date}`);

      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
      expect(res.body.data.totalCalories).toBe(800);
      expect(res.body.data.totalProtein).toBe(50);
      expect(res.body.data.totalCarbs).toBe(100);
      expect(res.body.data.totalFat).toBe(30);
      expect(res.body.data.mealCount).toBe(2);
    });

    it('should return empty summary for date with no meals', async () => {
      const res = await request(app).get('/api/v1/meals/summary/2024-01-01');

      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.data.totalCalories).toBe(0);
      expect(res.body.data.mealCount).toBe(0);
    });
  });

  describe('GET /api/v1/meals/summary/weekly', () => {
    it('should return weekly summaries', async () => {
      const date = '2024-01-15';
      await Meal.create(sampleMeal({ date, calories: 400 }));

      const res = await request(app).get(
        `/api/v1/meals/summary/weekly?end=${date}&days=7`
      );

      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.data.summaries).toHaveLength(7);
      expect(res.body.data.summaries.some((d) => d.date === date)).toBe(true);
    });
  });

  describe('GET /health', () => {
    it('should return health status', async () => {
      const res = await request(app).get('/health');

      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
      expect(res.body.message).toBe('Diet Tracker API is running');
    });
  });

  describe('404 Handler', () => {
    it('should return 404 for non-existent routes', async () => {
      const res = await request(app).get('/api/v1/nonexistent');

      expect(res.status).toBe(HTTP_STATUS.NOT_FOUND);
      expect(res.body.success).toBe(false);
    });
  });
});
