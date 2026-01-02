# 🚀 Food Data Central - Implementation Plan

## 📋 Overview

Complete implementation plan for integrating Food Data Central foundation foods data into the diet app, including database migration, data import, and API endpoints.

---

## 🎯 Implementation Steps

### Phase 1: Database Setup & Migration

### Step 1.1: Create Database Migration Script

**File:** `backend/src/migrations/createFoodsTable.js`

**Purpose:** Create the `foods` table and FTS5 virtual table for full-text search.

**Key Points:**
- Use raw SQL for FTS5 (Sequelize doesn't support virtual tables well)
- Create indexes for performance
- Handle existing table gracefully

**Implementation:**
```javascript
import sequelize from '../config/database.js';

export async function createFoodsTable() {
  const queryInterface = sequelize.getQueryInterface();
  
  // Check if table exists
  const [results] = await sequelize.query(
    "SELECT name FROM sqlite_master WHERE type='table' AND name='foods'"
  );
  
  if (results.length > 0) {
    console.log('⚠️  Foods table already exists');
    return;
  }
  
  // Create foods table
  await sequelize.query(`
    CREATE TABLE foods (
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
  
  // Create FTS5 virtual table
  await sequelize.query(`
    CREATE VIRTUAL TABLE foods_fts USING fts5(
      description,
      food_category,
      scientific_name,
      content='foods',
      content_rowid='id'
    )
  `);
  
  // Create indexes
  await sequelize.query(`CREATE INDEX idx_foods_fdc_id ON foods(fdc_id)`);
  await sequelize.query(`CREATE INDEX idx_foods_category ON foods(food_category)`);
  await sequelize.query(`CREATE INDEX idx_foods_calories ON foods(calories)`);
  
  console.log('✅ Foods table and FTS5 index created');
}
```

---

### Step 1.2: Create Sequelize Model

**File:** `backend/src/models/Food.js`

**Purpose:** Define Sequelize model for type safety and easy queries.

**Implementation:**
```javascript
import { DataTypes } from 'sequelize';
import sequelize from '../config/database.js';

const Food = sequelize.define('Food', {
  id: {
    type: DataTypes.INTEGER,
    primaryKey: true,
    autoIncrement: true,
  },
  fdcId: {
    type: DataTypes.INTEGER,
    allowNull: false,
    unique: true,
    field: 'fdc_id',
  },
  ndbNumber: {
    type: DataTypes.INTEGER,
    field: 'ndb_number',
  },
  description: {
    type: DataTypes.TEXT,
    allowNull: false,
  },
  foodClass: {
    type: DataTypes.TEXT,
    field: 'food_class',
  },
  foodCategory: {
    type: DataTypes.TEXT,
    field: 'food_category',
  },
  scientificName: {
    type: DataTypes.TEXT,
    field: 'scientific_name',
  },
  calories: {
    type: DataTypes.REAL,
  },
  protein: {
    type: DataTypes.REAL,
  },
  carbs: {
    type: DataTypes.REAL,
  },
  fat: {
    type: DataTypes.REAL,
  },
  allNutrients: {
    type: DataTypes.TEXT,
    field: 'all_nutrients',
    get() {
      const value = this.getDataValue('allNutrients');
      return value ? JSON.parse(value) : null;
    },
    set(value) {
      this.setDataValue('allNutrients', value ? JSON.stringify(value) : null);
    },
  },
  foodPortions: {
    type: DataTypes.TEXT,
    field: 'food_portions',
    get() {
      const value = this.getDataValue('foodPortions');
      return value ? JSON.parse(value) : null;
    },
    set(value) {
      this.setDataValue('foodPortions', value ? JSON.stringify(value) : null);
    },
  },
  nutrientConversionFactors: {
    type: DataTypes.TEXT,
    field: 'nutrient_conversion_factors',
    get() {
      const value = this.getDataValue('nutrientConversionFactors');
      return value ? JSON.parse(value) : null;
    },
    set(value) {
      this.setDataValue('nutrientConversionFactors', value ? JSON.stringify(value) : null);
    },
  },
  dataType: {
    type: DataTypes.TEXT,
    defaultValue: 'Foundation',
    field: 'data_type',
  },
  publicationDate: {
    type: DataTypes.TEXT,
    field: 'publication_date',
  },
  isHistoricalReference: {
    type: DataTypes.BOOLEAN,
    defaultValue: false,
    field: 'is_historical_reference',
  },
}, {
  tableName: 'foods',
  timestamps: true,
  createdAt: 'created_at',
  updatedAt: 'updated_at',
  underscored: true,
});

export default Food;
```

---

### Phase 2: Data Import

### Step 2.1: Create Data Import Script

**File:** `backend/scripts/importFoodData.js`

**Purpose:** Import JSON data into database with progress tracking and error handling.

**Key Features:**
- Read large JSON file (6.5MB, single line)
- Extract common nutrients (calories, protein, carbs, fat)
- Parse and store JSON fields
- Update FTS5 index
- Progress tracking
- Error handling and resume capability

**Implementation Structure:**
```javascript
import fs from 'fs';
import { createReadStream } from 'fs';
import { pipeline } from 'stream/promises';
import { Transform } from 'stream';
import sequelize from '../src/config/database.js';
import Food from '../src/models/Food.js';

// Helper: Extract nutrient value by name/number
function extractNutrient(nutrients, targetName, targetNumber) {
  const nutrient = nutrients.find(n => 
    n.nutrient?.name === targetName || 
    n.nutrient?.number === targetNumber
  );
  return nutrient?.amount || null;
}

// Helper: Extract common nutrients
function extractCommonNutrients(nutrients) {
  return {
    calories: extractNutrient(nutrients, 'Energy', '208') || null,
    protein: extractNutrient(nutrients, 'Protein', '203') || null,
    carbs: extractNutrient(nutrients, 'Carbohydrate, by difference', '205') || null,
    fat: extractNutrient(nutrients, 'Total lipid (fat)', '204') || null,
  };
}

// Main import function
async function importFoodData(jsonFilePath) {
  console.log('📦 Starting food data import...');
  console.log(`📄 Reading file: ${jsonFilePath}`);
  
  // Read and parse JSON
  const fileContent = fs.readFileSync(jsonFilePath, 'utf8');
  const data = JSON.parse(fileContent);
  const foods = data.FoundationFoods;
  
  console.log(`📊 Found ${foods.length} foods to import`);
  
  let imported = 0;
  let errors = 0;
  const batchSize = 50; // Insert in batches for performance
  
  // Process in batches
  for (let i = 0; i < foods.length; i += batchSize) {
    const batch = foods.slice(i, i + batchSize);
    const foodRecords = [];
    
    for (const food of batch) {
      try {
        const commonNutrients = extractCommonNutrients(food.foodNutrients || []);
        
        const foodRecord = {
          fdcId: food.fdcId,
          ndbNumber: food.ndbNumber,
          description: food.description,
          foodClass: food.foodClass,
          foodCategory: food.foodCategory?.description || null,
          scientificName: food.scientificName || null,
          calories: commonNutrients.calories,
          protein: commonNutrients.protein,
          carbs: commonNutrients.carbs,
          fat: commonNutrients.fat,
          allNutrients: JSON.stringify(food.foodNutrients || []),
          foodPortions: JSON.stringify(food.foodPortions || []),
          nutrientConversionFactors: JSON.stringify(food.nutrientConversionFactors || []),
          dataType: food.dataType,
          publicationDate: food.publicationDate,
          isHistoricalReference: food.isHistoricalReference || false,
        };
        
        foodRecords.push(foodRecord);
      } catch (error) {
        console.error(`❌ Error processing food ${food.fdcId}:`, error.message);
        errors++;
      }
    }
    
    // Bulk insert
    try {
      await Food.bulkCreate(foodRecords, { ignoreDuplicates: true });
      imported += foodRecords.length;
      
      // Update FTS5 index
      for (const record of foodRecords) {
        await sequelize.query(`
          INSERT INTO foods_fts(rowid, description, food_category, scientific_name)
          VALUES (?, ?, ?, ?)
        `, {
          replacements: [
            record.id || (await Food.findOne({ where: { fdcId: record.fdcId } }))?.id,
            record.description,
            record.foodCategory,
            record.scientificName || ''
          ]
        });
      }
      
      console.log(`✅ Imported ${imported}/${foods.length} foods...`);
    } catch (error) {
      console.error(`❌ Batch insert error:`, error.message);
      errors += batch.length;
    }
  }
  
  console.log(`\n✨ Import complete!`);
  console.log(`   ✅ Imported: ${imported}`);
  console.log(`   ❌ Errors: ${errors}`);
}

// CLI usage
const jsonFilePath = process.argv[2] || 
  '/home/digit1024/Downloads/FoodData_Central_foundation_food_json_2025-12-18/FoodData_Central_foundation_food_json_2025-12-18.json';

importFoodData(jsonFilePath)
  .then(() => process.exit(0))
  .catch(error => {
    console.error('💥 Fatal error:', error);
    process.exit(1);
  });
```

**Note:** FTS5 index update needs to happen after record insertion. We'll need to query the inserted ID.

---

### Step 2.2: Add Import Script to package.json

**File:** `backend/package.json`

Add script:
```json
{
  "scripts": {
    "import:foods": "node scripts/importFoodData.js"
  }
}
```

**Usage:**
```bash
npm run import:foods [path/to/food-data.json]
```

---

### Phase 3: Repository Layer

### Step 3.1: Create Food Repository

**File:** `backend/src/repositories/FoodRepository.js`

**Purpose:** Data access layer for food queries, including FTS5 search.

**Key Methods:**
- `search(query, filters, pagination)` - Full-text search with filters
- `findById(id)` - Get food by ID
- `count(filters)` - Count foods matching filters

**Implementation:**
```javascript
import Food from '../models/Food.js';
import sequelize from '../config/database.js';

class FoodRepository {
  /**
   * Full-text search with filters
   */
  async search(query, filters = {}, pagination = {}) {
    const { minCalories, maxCalories } = filters;
    const { page = 1, limit = 20 } = pagination;
    const offset = (page - 1) * limit;
    
    // Build WHERE clause for filters
    const whereConditions = [];
    const replacements = [];
    
    if (minCalories !== undefined) {
      whereConditions.push('calories >= ?');
      replacements.push(minCalories);
    }
    if (maxCalories !== undefined) {
      whereConditions.push('calories <= ?');
      replacements.push(maxCalories);
    }
    
    const whereClause = whereConditions.length > 0 
      ? `AND ${whereConditions.join(' AND ')}`
      : '';
    
    // FTS5 search query
    const ftsQuery = `
      SELECT rowid FROM foods_fts 
      WHERE foods_fts MATCH ? 
      ORDER BY rank
      LIMIT ? OFFSET ?
    `;
    
    const searchTerm = query.replace(/"/g, '""'); // Escape quotes for FTS5
    
    // Get matching IDs from FTS5
    const [ftsResults] = await sequelize.query(ftsQuery, {
      replacements: [searchTerm, limit, offset]
    });
    
    const foodIds = ftsResults.map(r => r.rowid);
    
    if (foodIds.length === 0) {
      return [];
    }
    
    // Get full food records
    const foods = await Food.findAll({
      where: {
        id: foodIds,
        ...(whereConditions.length > 0 && {
          [sequelize.Op.and]: whereConditions.map((_, i) => {
            const condition = whereConditions[i];
            if (condition.includes('calories >=')) {
              return { calories: { [sequelize.Op.gte]: replacements[0] } };
            }
            if (condition.includes('calories <=')) {
              return { calories: { [sequelize.Op.lte]: replacements[1] || replacements[0] } };
            }
            return {};
          })
        })
      },
      order: [['id', 'ASC']],
      limit,
    });
    
    return foods;
  }
  
  /**
   * Count search results
   */
  async countSearch(query, filters = {}) {
    // Similar to search but with COUNT
    // Implementation details...
  }
  
  /**
   * Find food by ID
   */
  async findById(id) {
    return await Food.findByPk(id);
  }
}

export default new FoodRepository();
```

---

### Phase 4: Service Layer

### Step 4.1: Create Food Service

**File:** `backend/src/services/FoodService.js`

**Purpose:** Business logic layer.

**Implementation:**
```javascript
import FoodRepository from '../repositories/FoodRepository.js';
import { parsePaginationParams } from '../utils/pagination.js';

class FoodService {
  async searchFoods(query, filters = {}, paginationParams = {}) {
    const pagination = parsePaginationParams(paginationParams);
    const foods = await FoodRepository.search(query, filters, pagination);
    return foods;
  }
  
  async getFoodById(id) {
    return await FoodRepository.findById(id);
  }
  
  async countFoods(query, filters = {}) {
    return await FoodRepository.countSearch(query, filters);
  }
}

export default new FoodService();
```

---

### Phase 5: Controller Layer

### Step 5.1: Create Food Controller

**File:** `backend/src/controllers/foodController.js`

**Purpose:** Request handlers following existing pattern.

**Implementation:**
```javascript
import FoodService from '../services/FoodService.js';
import { HTTP_STATUS } from '../config/constants.js';
import { parsePaginationParams, getOffsetPaginationMeta } from '../utils/pagination.js';

export const searchFoods = async (req, res) => {
  try {
    const { q, minCalories, maxCalories } = req.query;
    
    if (!q) {
      return res.status(HTTP_STATUS.BAD_REQUEST).json({
        success: false,
        error: 'Search query (q) is required'
      });
    }
    
    const filters = {};
    if (minCalories) filters.minCalories = parseInt(minCalories);
    if (maxCalories) filters.maxCalories = parseInt(maxCalories);
    
    const paginationParams = parsePaginationParams(req.query);
    const foods = await FoodService.searchFoods(q, filters, paginationParams);
    
    // Get total count for pagination
    const total = await FoodService.countFoods(q, filters);
    const pagination = getOffsetPaginationMeta(
      paginationParams.page,
      paginationParams.limit,
      total
    );
    
    res.status(HTTP_STATUS.OK).json({
      success: true,
      count: foods.length,
      data: foods,
      pagination
    });
  } catch (error) {
    res.status(HTTP_STATUS.INTERNAL_SERVER_ERROR).json({
      success: false,
      error: error.message
    });
  }
};

export const getFoodById = async (req, res) => {
  try {
    const food = await FoodService.getFoodById(req.params.id);
    
    if (!food) {
      return res.status(HTTP_STATUS.NOT_FOUND).json({
        success: false,
        error: 'Food not found'
      });
    }
    
    res.status(HTTP_STATUS.OK).json({
      success: true,
      data: food
    });
  } catch (error) {
    res.status(HTTP_STATUS.INTERNAL_SERVER_ERROR).json({
      success: false,
      error: error.message
    });
  }
};
```

---

### Phase 6: Routes

### Step 6.1: Create Food Routes

**File:** `backend/src/routes/foodRoutes.js`

**Implementation:**
```javascript
import express from 'express';
import { searchFoods, getFoodById } from '../controllers/foodController.js';

const router = express.Router();

router.get('/search', searchFoods);
router.get('/:id', getFoodById);

export default router;
```

### Step 6.2: Register Routes in app.js

**File:** `backend/src/app.js`

Add:
```javascript
import foodRoutes from './routes/foodRoutes.js';

// ... existing code ...

app.use('/api/v1/foods', foodRoutes);
```

---

### Phase 7: Testing

### Step 7.1: Create Tests

**File:** `backend/tests/food.test.js`

Test cases:
- Search endpoint with various queries
- Get food by ID
- Pagination
- Filtering (calories)
- Error handling

---

## 📝 Implementation Checklist

### Database & Migration
- [ ] Create migration script (`createFoodsTable.js`)
- [ ] Test migration on clean database
- [ ] Create Sequelize model (`Food.js`)
- [ ] Verify FTS5 virtual table creation

### Data Import
- [ ] Create import script (`importFoodData.js`)
- [ ] Test with sample data
- [ ] Test with full dataset
- [ ] Add progress tracking
- [ ] Handle errors gracefully
- [ ] Add resume capability (optional)

### Repository Layer
- [ ] Create `FoodRepository.js`
- [ ] Implement FTS5 search method
- [ ] Implement count method
- [ ] Implement findById method
- [ ] Test repository methods

### Service Layer
- [ ] Create `FoodService.js`
- [ ] Implement search service
- [ ] Implement getById service
- [ ] Test service methods

### Controller Layer
- [ ] Create `foodController.js`
- [ ] Implement searchFoods controller
- [ ] Implement getFoodById controller
- [ ] Add input validation
- [ ] Add error handling

### Routes
- [ ] Create `foodRoutes.js`
- [ ] Register routes in `app.js`
- [ ] Add Swagger documentation

### Testing
- [ ] Write unit tests for repository
- [ ] Write unit tests for service
- [ ] Write integration tests for API endpoints
- [ ] Test FTS5 search functionality
- [ ] Test pagination
- [ ] Test filtering

### Documentation
- [ ] Update API documentation
- [ ] Add usage examples
- [ ] Document import process

---

## 🚨 Important Notes

### FTS5 Index Updates

**Challenge:** FTS5 virtual table needs to be updated when foods are inserted.

**Solution Options:**
1. **Manual sync:** Update FTS5 after each batch insert
2. **Trigger:** Create SQL trigger to auto-update FTS5 (more complex)
3. **Re-index:** Rebuild FTS5 index after import (slower but simpler)

**Recommended:** Manual sync during import, then verify FTS5 is populated.

### Nutrient Extraction

**Challenge:** Finding the right nutrient by name/number.

**Solution:** Create a mapping of common nutrients:
```javascript
const NUTRIENT_MAP = {
  calories: { name: 'Energy', number: '208' },
  protein: { name: 'Protein', number: '203' },
  carbs: { name: 'Carbohydrate, by difference', number: '205' },
  fat: { name: 'Total lipid (fat)', number: '204' },
};
```

### Performance Considerations

- **Batch inserts:** Use `bulkCreate` for better performance
- **FTS5 updates:** Update in batches, not one-by-one
- **Index creation:** Create indexes after data import (faster)
- **Memory:** Process large JSON in chunks if needed

---

## 🔄 Execution Order

1. **Run migration:**
   ```bash
   node -e "import('./src/migrations/createFoodsTable.js').then(m => m.createFoodsTable())"
   ```

2. **Import data:**
   ```bash
   npm run import:foods /path/to/food-data.json
   ```

3. **Verify import:**
   ```bash
   sqlite3 ~/diet.db "SELECT COUNT(*) FROM foods;"
   sqlite3 ~/diet.db "SELECT COUNT(*) FROM foods_fts;"
   ```

4. **Test API:**
   ```bash
   curl "http://localhost:5000/api/v1/foods/search?q=chicken"
   ```

---

## 📊 Expected Results

- **Database:** ~365 food records
- **FTS5 Index:** ~365 entries
- **Import Time:** ~30-60 seconds (depending on hardware)
- **Search Performance:** <100ms for typical queries

---

## 🐛 Troubleshooting

### FTS5 not working
- Check if virtual table exists: `SELECT name FROM sqlite_master WHERE type='table' AND name='foods_fts'`
- Verify FTS5 is enabled: SQLite must be compiled with FTS5 support

### Import fails
- Check JSON file path
- Verify database connection
- Check disk space
- Review error logs

### Search returns no results
- Verify FTS5 index is populated
- Check search query syntax
- Test with simple query first: `q=apple`

