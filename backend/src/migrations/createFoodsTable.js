/**
 * Database migration: Create foods table and FTS5 virtual table
 * 
 * This migration creates:
 * - foods table with all food data
 * - foods_fts virtual table for full-text search (FTS5)
 * - Indexes for performance
 */

import sequelize from '../config/database.js';

/**
 * Create foods table and FTS5 index
 */
export async function createFoodsTable() {
  try {
    console.log('🔄 Starting foods table migration...');

    // Check if table exists
    const [results] = await sequelize.query(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='foods'"
    );

    if (results.length > 0) {
      console.log('⚠️  Foods table already exists. Skipping migration.');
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
    console.log('✅ Foods table created');

    // Create FTS5 virtual table for full-text search
    await sequelize.query(`
      CREATE VIRTUAL TABLE foods_fts USING fts5(
        description,
        food_category,
        scientific_name,
        content='foods',
        content_rowid='id'
      )
    `);
    console.log('✅ FTS5 virtual table created');

    // Create indexes for performance
    await sequelize.query(`CREATE INDEX idx_foods_fdc_id ON foods(fdc_id)`);
    await sequelize.query(`CREATE INDEX idx_foods_category ON foods(food_category)`);
    await sequelize.query(`CREATE INDEX idx_foods_calories ON foods(calories)`);
    console.log('✅ Indexes created');

    console.log('✨ Migration completed successfully!');
  } catch (error) {
    console.error('❌ Migration failed:', error.message);
    throw error;
  }
}

// Run migration if called directly
if (import.meta.url === `file://${process.argv[1]}`) {
  createFoodsTable()
    .then(() => {
      console.log('✅ Migration script completed');
      process.exit(0);
    })
    .catch((error) => {
      console.error('💥 Migration script failed:', error);
      process.exit(1);
    });
}

