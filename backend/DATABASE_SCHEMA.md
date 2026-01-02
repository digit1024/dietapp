# 🗄️ Food Data Central - Database Schema Design

## 📋 Overview

Simple, practical schema for storing Food Data Central foundation foods with full-text search support.

## 🎯 Design Principles

- **Simplicity First** - Easy to query and maintain
- **Full-Text Search** - Fast search on food names/descriptions
- **Essential Nutrients Only** - Quick access to calories, protein, carbs, fat (the big 4)
- **Flexibility** - Store all nutrients as JSON for future needs

## 📊 Schema Design

### Option 1: Simple Denormalized (RECOMMENDED)

**Single `foods` table** - Everything in one place for easy queries.

```sql
CREATE TABLE foods (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  fdc_id INTEGER UNIQUE NOT NULL,           -- Food Data Central ID
  ndb_number INTEGER,                        -- NDB number
  description TEXT NOT NULL,                 -- Food name
  food_class TEXT,                           -- e.g., "FinalFood"
  food_category TEXT,                        -- e.g., "Vegetables and Vegetable Products"
  scientific_name TEXT,                      -- Optional scientific name
  
  -- Common nutrients (for fast queries - only the essentials!)
  calories REAL,                             -- Energy (kcal)
  protein REAL,                              -- Protein (g)
  carbs REAL,                                -- Carbohydrates (g)
  fat REAL,                                  -- Total fat (g)
  -- Note: fiber, sugar, sodium, etc. can be extracted from all_nutrients JSON when needed
  
  -- Full data (JSON for flexibility)
  all_nutrients TEXT,                        -- JSON array of all nutrients
  food_portions TEXT,                        -- JSON array of portion sizes
  nutrient_conversion_factors TEXT,          -- JSON array
  
  -- Metadata
  data_type TEXT DEFAULT 'Foundation',
  publication_date TEXT,
  is_historical_reference BOOLEAN DEFAULT 0,
  
  created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME DEFAULT CURRENT_TIMESTAMP
);

-- Full-text search index (SQLite FTS5)
CREATE VIRTUAL TABLE foods_fts USING fts5(
  description,
  food_category,
  scientific_name,
  content='foods',
  content_rowid='id'
);

-- Indexes for common queries
CREATE INDEX idx_foods_fdc_id ON foods(fdc_id);
CREATE INDEX idx_foods_category ON foods(food_category);
CREATE INDEX idx_foods_calories ON foods(calories);
```

**Pros:**
- ✅ Simple queries - everything in one table
- ✅ Fast full-text search
- ✅ Easy to join with meals
- ✅ Essential nutrients (calories, protein, carbs, fat) as columns for fast queries
- ✅ Everything else in JSON - extract when needed (fiber, sugar, sodium, etc.)

**Cons:**
- ⚠️ Larger table size
- ⚠️ Some data duplication

---

### Option 2: Normalized (More Complex)

**Two tables** - Separates nutrients for more flexibility.

```sql
CREATE TABLE foods (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  fdc_id INTEGER UNIQUE NOT NULL,
  ndb_number INTEGER,
  description TEXT NOT NULL,
  food_class TEXT,
  food_category TEXT,
  scientific_name TEXT,
  data_type TEXT DEFAULT 'Foundation',
  publication_date TEXT,
  is_historical_reference BOOLEAN DEFAULT 0,
  food_portions TEXT,                        -- JSON
  created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE food_nutrients (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  food_id INTEGER NOT NULL,                  -- FK to foods.id
  nutrient_id INTEGER,                        -- Nutrient ID from FDC
  nutrient_name TEXT NOT NULL,                -- e.g., "Energy", "Protein"
  nutrient_number TEXT,                       -- e.g., "208", "203"
  unit_name TEXT,                            -- e.g., "kcal", "g", "mg"
  amount REAL NOT NULL,
  data_points INTEGER,
  median REAL,
  min_value REAL,
  max_value REAL,
  derivation_code TEXT,
  derivation_description TEXT,
  created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
  FOREIGN KEY (food_id) REFERENCES foods(id) ON DELETE CASCADE
);

-- Full-text search
CREATE VIRTUAL TABLE foods_fts USING fts5(
  description,
  food_category,
  scientific_name,
  content='foods',
  content_rowid='id'
);

-- Indexes
CREATE INDEX idx_foods_fdc_id ON foods(fdc_id);
CREATE INDEX idx_food_nutrients_food_id ON food_nutrients(food_id);
CREATE INDEX idx_food_nutrients_name ON food_nutrients(nutrient_name);
```

**Pros:**
- ✅ Normalized structure
- ✅ Easy to add new nutrients
- ✅ Smaller main table

**Cons:**
- ⚠️ Requires JOINs for common queries
- ⚠️ More complex queries
- ⚠️ Slower for simple lookups

---

## 🎯 Recommendation: **Option 1 (Simple Denormalized)**

For your use case (diet tracking app), Option 1 is better because:
1. **Fast queries** - No JOINs needed for common nutrients
2. **Simple API** - One table to query
3. **Full-text search** - Works seamlessly with FTS5
4. **Easy integration** - Simple to link with your existing `Meal` model

## 🔍 Full-Text Search Strategy

SQLite FTS5 provides excellent full-text search:

```sql
-- Search example
SELECT * FROM foods 
WHERE id IN (
  SELECT rowid FROM foods_fts 
  WHERE foods_fts MATCH 'hummus OR chickpea'
)
ORDER BY rank;
```

## 🔗 Integration with Existing Meal Model

Your `Meal` model can reference foods:

```javascript
// Option: Add food_id to Meal model
foodId: {
  type: DataTypes.INTEGER,
  references: { model: 'foods', key: 'id' }
}
```

Or keep it simple - just use `fdc_id` or food name matching.

