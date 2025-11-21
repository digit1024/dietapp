import request from 'supertest';
import app from '../src/app.js';
import MealModel from '../src/models/Meal.js';
import { HTTP_STATUS } from '../src/config/constants.js';

describe('Meal API Endpoints', () => {
  // Clear database before each test
  beforeEach(() => {
    MealModel.clear();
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
      // Create test meals
      MealModel.create({ name: 'Breakfast', calories: 300 });
      MealModel.create({ name: 'Lunch', calories: 500 });

      const res = await request(app).get('/api/v1/meals');
      
      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
      expect(res.body.count).toBe(2);
      expect(res.body.data).toHaveLength(2);
    });
  });

  describe('GET /api/v1/meals/:id', () => {
    it('should return meal by ID', async () => {
      const meal = MealModel.create({
        name: 'Test Meal',
        calories: 400,
        protein: 30,
        carbs: 50,
        fats: 10
      });

      const res = await request(app).get(`/api/v1/meals/${meal.id}`);
      
      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
      expect(res.body.data.name).toBe('Test Meal');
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
      const mealData = {
        name: 'Chicken Salad',
        calories: 350,
        protein: 40,
        carbs: 20,
        fats: 15,
        mealType: 'lunch'
      };

      const res = await request(app)
        .post('/api/v1/meals')
        .send(mealData);
      
      expect(res.status).toBe(HTTP_STATUS.CREATED);
      expect(res.body.success).toBe(true);
      expect(res.body.data.name).toBe('Chicken Salad');
      expect(res.body.data.calories).toBe(350);
      expect(res.body.data).toHaveProperty('id');
      expect(res.body.data).toHaveProperty('createdAt');
    });

    it('should return 400 when name is missing', async () => {
      const res = await request(app)
        .post('/api/v1/meals')
        .send({ calories: 300 });
      
      expect(res.status).toBe(HTTP_STATUS.BAD_REQUEST);
      expect(res.body.success).toBe(false);
    });

    it('should return 400 when calories is missing', async () => {
      const res = await request(app)
        .post('/api/v1/meals')
        .send({ name: 'Test Meal' });
      
      expect(res.status).toBe(HTTP_STATUS.BAD_REQUEST);
      expect(res.body.success).toBe(false);
    });

    it('should create meal with default values for optional fields', async () => {
      const res = await request(app)
        .post('/api/v1/meals')
        .send({
          name: 'Simple Meal',
          calories: 200
        });
      
      expect(res.status).toBe(HTTP_STATUS.CREATED);
      expect(res.body.data.protein).toBe(0);
      expect(res.body.data.carbs).toBe(0);
      expect(res.body.data.fats).toBe(0);
    });
  });

  describe('PUT /api/v1/meals/:id', () => {
    it('should update an existing meal', async () => {
      const meal = MealModel.create({
        name: 'Original Name',
        calories: 300
      });

      const res = await request(app)
        .put(`/api/v1/meals/${meal.id}`)
        .send({
          name: 'Updated Name',
          calories: 400
        });
      
      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
      expect(res.body.data.name).toBe('Updated Name');
      expect(res.body.data.calories).toBe(400);
    });

    it('should return 404 for non-existent meal', async () => {
      const res = await request(app)
        .put('/api/v1/meals/9999')
        .send({ name: 'Test' });
      
      expect(res.status).toBe(HTTP_STATUS.NOT_FOUND);
      expect(res.body.success).toBe(false);
    });
  });

  describe('DELETE /api/v1/meals/:id', () => {
    it('should delete an existing meal', async () => {
      const meal = MealModel.create({
        name: 'To Delete',
        calories: 300
      });

      const res = await request(app).delete(`/api/v1/meals/${meal.id}`);
      
      expect(res.status).toBe(HTTP_STATUS.NO_CONTENT);
      
      // Verify meal is deleted
      const meals = MealModel.findAll();
      expect(meals).toHaveLength(0);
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
      
      MealModel.create({
        name: 'Breakfast',
        calories: 300,
        protein: 20,
        carbs: 40,
        fats: 10,
        date
      });
      
      MealModel.create({
        name: 'Lunch',
        calories: 500,
        protein: 30,
        carbs: 60,
        fats: 20,
        date
      });

      const res = await request(app).get(`/api/v1/meals/summary/${date}`);
      
      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
      expect(res.body.data.totalCalories).toBe(800);
      expect(res.body.data.totalProtein).toBe(50);
      expect(res.body.data.totalCarbs).toBe(100);
      expect(res.body.data.totalFats).toBe(30);
      expect(res.body.data.mealCount).toBe(2);
    });

    it('should return empty summary for date with no meals', async () => {
      const res = await request(app).get('/api/v1/meals/summary/2024-01-01');
      
      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.data.totalCalories).toBe(0);
      expect(res.body.data.mealCount).toBe(0);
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
