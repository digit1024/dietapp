import request from 'supertest';
import app from '../src/app.js';
import Food from '../src/models/Food.js';
import sequelize from '../src/config/database.js';
import { HTTP_STATUS } from '../src/config/constants.js';

describe('Food API Endpoints', () => {
  // Setup: Create test foods before tests
  beforeAll(async () => {
    // Ensure foods table exists
    try {
      await sequelize.query(`
        CREATE TABLE IF NOT EXISTS foods (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          fdc_id INTEGER UNIQUE NOT NULL,
          ndb_number INTEGER,
          description TEXT NOT NULL,
          food_class TEXT,
          food_category TEXT,
          scientific_name TEXT,
          calories REAL,
          protein REAL,
          carbs REAL,
          fat REAL,
          all_nutrients TEXT,
          food_portions TEXT,
          nutrient_conversion_factors TEXT,
          data_type TEXT DEFAULT 'Foundation',
          publication_date TEXT,
          is_historical_reference BOOLEAN DEFAULT 0,
          created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
          updated_at DATETIME DEFAULT CURRENT_TIMESTAMP
        )
      `);
    } catch (error) {
      // Table might already exist, that's okay
    }

    // Create test foods
    await Food.bulkCreate([
      {
        fdcId: 1001,
        ndbNumber: 1001,
        description: 'Chicken breast, raw',
        foodCategory: 'Poultry Products',
        calories: 165.0,
        protein: 31.0,
        carbs: 0.0,
        fat: 3.6,
        allNutrients: JSON.stringify([]),
        foodPortions: JSON.stringify([]),
        nutrientConversionFactors: JSON.stringify([]),
        dataType: 'Foundation'
      },
      {
        fdcId: 1002,
        ndbNumber: 1002,
        description: 'Apple, raw',
        foodCategory: 'Fruits and Fruit Juices',
        calories: 52.0,
        protein: 0.3,
        carbs: 14.0,
        fat: 0.2,
        allNutrients: JSON.stringify([]),
        foodPortions: JSON.stringify([]),
        nutrientConversionFactors: JSON.stringify([]),
        dataType: 'Foundation'
      },
      {
        fdcId: 1003,
        ndbNumber: 1003,
        description: 'Salmon, raw',
        foodCategory: 'Finfish and Shellfish Products',
        calories: 208.0,
        protein: 20.0,
        carbs: 0.0,
        fat: 12.0,
        allNutrients: JSON.stringify([]),
        foodPortions: JSON.stringify([]),
        nutrientConversionFactors: JSON.stringify([]),
        dataType: 'Foundation'
      }
    ]);

    // Create FTS5 index if it doesn't exist
    try {
      await sequelize.query(`
        CREATE VIRTUAL TABLE IF NOT EXISTS foods_fts USING fts5(
          description,
          food_category,
          scientific_name,
          content='foods',
          content_rowid='id'
        )
      `);
    } catch (error) {
      // FTS5 might already exist, that's okay
    }

    // Populate FTS5 index
    const foods = await Food.findAll();
    for (const food of foods) {
      try {
        await sequelize.query(`
          INSERT OR REPLACE INTO foods_fts(rowid, description, food_category, scientific_name)
          VALUES (?, ?, ?, ?)
        `, {
          replacements: [
            food.id,
            food.description,
            food.foodCategory || '',
            food.scientificName || ''
          ]
        });
      } catch (error) {
        // Ignore FTS5 errors in test setup
      }
    }
  });

  // Cleanup: Remove test foods after all tests
  afterAll(async () => {
    await Food.destroy({ where: { fdcId: [1001, 1002, 1003] } });
    await sequelize.query('DELETE FROM foods_fts WHERE rowid IN (SELECT id FROM foods WHERE fdc_id IN (1001, 1002, 1003))');
  });

  describe('GET /api/v1/foods/search', () => {
    it('should return 400 when query parameter is missing', async () => {
      const res = await request(app).get('/api/v1/foods/search');
      
      expect(res.status).toBe(HTTP_STATUS.BAD_REQUEST);
      expect(res.body.success).toBe(false);
      expect(res.body.error).toContain('required');
    });

    it('should return 400 when query is empty', async () => {
      const res = await request(app).get('/api/v1/foods/search?q=');
      
      expect(res.status).toBe(HTTP_STATUS.BAD_REQUEST);
      expect(res.body.success).toBe(false);
    });

    it('should search foods by description', async () => {
      const res = await request(app).get('/api/v1/foods/search?q=chicken');
      
      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
      expect(res.body.data).toBeInstanceOf(Array);
      expect(res.body.count).toBeGreaterThanOrEqual(0);
      expect(res.body).toHaveProperty('pagination');
    });

    it('should return pagination metadata', async () => {
      const res = await request(app).get('/api/v1/foods/search?q=apple&page=1&limit=10');
      
      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
      expect(res.body.pagination).toHaveProperty('page');
      expect(res.body.pagination).toHaveProperty('limit');
      expect(res.body.pagination).toHaveProperty('total');
      expect(res.body.pagination).toHaveProperty('totalPages');
    });

    it('should filter by minCalories', async () => {
      const res = await request(app).get('/api/v1/foods/search?q=*&minCalories=100');
      
      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
      
      // All returned foods should have calories >= 100
      res.body.data.forEach(food => {
        if (food.calories !== null) {
          expect(food.calories).toBeGreaterThanOrEqual(100);
        }
      });
    });

    it('should filter by maxCalories', async () => {
      const res = await request(app).get('/api/v1/foods/search?q=*&maxCalories=100');
      
      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(res.body.success).toBe(true);
      
      // All returned foods should have calories <= 100
      res.body.data.forEach(food => {
        if (food.calories !== null) {
          expect(food.calories).toBeLessThanOrEqual(100);
        }
      });
    });

    it('should return 400 when minCalories > maxCalories', async () => {
      const res = await request(app).get('/api/v1/foods/search?q=*&minCalories=200&maxCalories=100');
      
      expect(res.status).toBe(HTTP_STATUS.BAD_REQUEST);
      expect(res.body.success).toBe(false);
    });

    it('should return 400 when minCalories is not a number', async () => {
      const res = await request(app).get('/api/v1/foods/search?q=*&minCalories=abc');
      
      expect(res.status).toBe(HTTP_STATUS.BAD_REQUEST);
      expect(res.body.success).toBe(false);
    });
  });

  describe('GET /api/v1/foods/:id', () => {
    it('should return food by ID', async () => {
      // Get a food ID from the database
      const food = await Food.findOne({ where: { fdcId: 1001 } });
      
      if (food) {
        const res = await request(app).get(`/api/v1/foods/${food.id}`);
        
        expect(res.status).toBe(HTTP_STATUS.OK);
        expect(res.body.success).toBe(true);
        expect(res.body.data).toHaveProperty('id');
        expect(res.body.data).toHaveProperty('description');
        expect(res.body.data).toHaveProperty('calories');
        expect(Array.isArray(res.body.data.foodPortions)).toBe(true);
      }
    });

    it('should return foodPortions as array when stored double-encoded', async () => {
      const food = await Food.create({
        fdcId: 999001,
        description: 'Double-encoded portions test',
        calories: 100,
        foodPortions: [],
      });
      await sequelize.query(
        'UPDATE foods SET food_portions = ? WHERE id = ?',
        {
          replacements: [
            JSON.stringify(JSON.stringify([
              { id: 1, amount: 1, gramWeight: 100, modifier: 'cup' },
            ])),
            food.id,
          ],
        },
      );
      food.setDataValue('foodPortions', null);

      const res = await request(app).get(`/api/v1/foods/${food.id}`);
      expect(res.status).toBe(HTTP_STATUS.OK);
      expect(Array.isArray(res.body.data.foodPortions)).toBe(true);
      expect(res.body.data.foodPortions[0].gramWeight).toBe(100);

      await food.destroy();
    });

    it('should return 404 for non-existent food', async () => {
      const res = await request(app).get('/api/v1/foods/99999');
      
      expect(res.status).toBe(HTTP_STATUS.NOT_FOUND);
      expect(res.body.success).toBe(false);
      expect(res.body.error).toBe('Food not found');
    });

    it('should return 400 for invalid ID', async () => {
      const res = await request(app).get('/api/v1/foods/abc');
      
      expect(res.status).toBe(HTTP_STATUS.BAD_REQUEST);
      expect(res.body.success).toBe(false);
    });
  });
});

