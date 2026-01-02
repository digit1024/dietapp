# 🍎 Food Data Central - Implementation Guide

## ✅ Implementation Complete

All components have been implemented and are ready to use.

---

## 🚀 Quick Start

### 1. Run Database Migration

Create the `foods` table and FTS5 virtual table:

```bash
cd backend
npm run migrate:foods
```

### 2. Import Food Data

Import the Food Data Central JSON file:

```bash
npm run import:foods [path/to/food-data.json]
```

**Default path:** `/home/digit1024/Downloads/FoodData_Central_foundation_food_json_2025-12-18/FoodData_Central_foundation_food_json_2025-12-18.json`

**Example:**
```bash
npm run import:foods
# or with custom path
npm run import:foods /path/to/your/food-data.json
```

### 3. Verify Import

Check that data was imported:

```bash
sqlite3 ~/diet.db "SELECT COUNT(*) FROM foods;"
sqlite3 ~/diet.db "SELECT COUNT(*) FROM foods_fts;"
```

Expected: ~365 foods

### 4. Test API

Start the server and test the endpoints:

```bash
npm run dev
```

**Test search:**
```bash
curl "http://localhost:5000/api/v1/foods/search?q=chicken"
```

**Test get by ID:**
```bash
curl "http://localhost:5000/api/v1/foods/1"
```

---

## 📁 Files Created

### Database & Models
- `src/migrations/createFoodsTable.js` - Database migration script
- `src/models/Food.js` - Sequelize Food model

### Data Import
- `scripts/importFoodData.js` - Data import script

### Application Layers
- `src/repositories/FoodRepository.js` - Data access layer with FTS5 search
- `src/services/FoodService.js` - Business logic layer
- `src/controllers/foodController.js` - Request handlers
- `src/routes/foodRoutes.js` - API routes

### Tests
- `tests/food.test.js` - API endpoint tests

### Configuration
- `package.json` - Added `migrate:foods` and `import:foods` scripts
- `src/app.js` - Registered food routes

---

## 🔌 API Endpoints

### Search Foods
```
GET /api/v1/foods/search?q={query}&minCalories={min}&maxCalories={max}&page={page}&limit={limit}
```

**Query Parameters:**
- `q` (required) - Search query string
- `minCalories` (optional) - Minimum calories per 100g
- `maxCalories` (optional) - Maximum calories per 100g
- `page` (optional) - Page number (default: 1)
- `limit` (optional) - Items per page (default: 20, max: 100)

**Example:**
```bash
GET /api/v1/foods/search?q=chicken&minCalories=100&maxCalories=300&page=1&limit=20
```

### Get Food by ID
```
GET /api/v1/foods/:id
```

**Example:**
```bash
GET /api/v1/foods/1
```

---

## 🔍 Full-Text Search Features

The search uses SQLite FTS5, which supports:

- **Simple terms**: `chicken` - finds foods containing "chicken"
- **Multiple terms**: `chicken breast` - finds foods containing both words
- **OR operator**: `chicken OR turkey` - finds foods with either word
- **Phrase search**: `"chicken breast"` - exact phrase match
- **Prefix search**: `chick*` - finds words starting with "chick"

---

## 📊 Database Schema

### `foods` Table
- `id` - Primary key
- `fdc_id` - Food Data Central ID (unique)
- `ndb_number` - NDB number
- `description` - Food name/description
- `food_category` - Category name
- `calories`, `protein`, `carbs`, `fat` - Common nutrients (per 100g)
- `all_nutrients` - JSON array of all nutrients
- `food_portions` - JSON array of portion sizes
- `nutrient_conversion_factors` - JSON array
- `created_at`, `updated_at` - Timestamps

### `foods_fts` Virtual Table
- FTS5 virtual table for full-text search
- Indexes: `description`, `food_category`, `scientific_name`

---

## 🧪 Testing

Run tests:

```bash
npm test
```

Run food-specific tests:

```bash
npm test -- food.test.js
```

---

## 🐛 Troubleshooting

### Migration fails
- Check if table already exists
- Verify SQLite FTS5 is enabled
- Check database permissions

### Import fails
- Verify JSON file path is correct
- Check file permissions
- Ensure database migration ran successfully
- Check disk space

### Search returns no results
- Verify FTS5 index is populated: `SELECT COUNT(*) FROM foods_fts;`
- Test with simple query: `q=apple`
- Check if foods table has data: `SELECT COUNT(*) FROM foods;`

### FTS5 not working
- Verify FTS5 is enabled in SQLite: `SELECT sqlite_version();`
- Check if virtual table exists: `SELECT name FROM sqlite_master WHERE type='table' AND name='foods_fts';`
- Re-run migration if needed

---

## 📝 Notes

- All nutrient values are **per 100g** (standard FDC format)
- FTS5 index is updated during import
- Import script handles duplicates gracefully
- Search is case-insensitive
- Pagination defaults: 20 items per page, max 100

---

## 🔄 Re-importing Data

To re-import data:

1. Clear existing data (optional):
   ```sql
   DELETE FROM foods;
   DELETE FROM foods_fts;
   ```

2. Run import script again:
   ```bash
   npm run import:foods
   ```

---

## 📚 Next Steps

1. **Frontend Integration**: Connect frontend to food search API
2. **Meal Linking**: Optionally link meals to foods via `fdcId`
3. **Caching**: Consider caching popular searches
4. **Advanced Filters**: Add more filter options (protein range, etc.)

---

## ✨ Features Implemented

- ✅ Database migration with FTS5 support
- ✅ Data import script with progress tracking
- ✅ Full-text search with SQLite FTS5
- ✅ Calorie range filtering
- ✅ Pagination support
- ✅ Error handling and validation
- ✅ API documentation (Swagger)
- ✅ Comprehensive tests
- ✅ Clean architecture (Repository → Service → Controller → Routes)

