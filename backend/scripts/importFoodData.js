/**
 * Food Data Import Script
 * 
 * Imports Food Data Central foods JSON data into the database.
 * Supports both Foundation Foods and Survey Foods formats.
 * 
 * Usage:
 *   node scripts/importFoodData.js [path/to/food-data.json]
 * 
 * Default path: /home/digit1024/Downloads/FoodData_Central_foundation_food_json_2025-12-18/FoodData_Central_foundation_food_json_2025-12-18.json
 */

import fs from 'fs';
import sequelize from '../src/config/database.js';
import Food from '../src/models/Food.js';

// Nutrient mapping: nutrient number -> field name
const NUTRIENT_MAP = {
  '208': 'calories',      // Energy (kcal)
  '203': 'protein',       // Protein
  '205': 'carbs',         // Carbohydrate, by difference
  '204': 'fat',           // Total lipid (fat)
};

/**
 * Extract nutrient value by number
 * @param {Array} nutrients - Array of nutrient objects
 * @param {string} nutrientNumber - Nutrient number to find
 * @returns {number|null} - Nutrient amount or null
 */
function extractNutrient(nutrients, nutrientNumber) {
  const nutrient = nutrients.find(n => 
    n.nutrient?.number === nutrientNumber || 
    n.nutrient?.number?.toString() === nutrientNumber
  );
  return nutrient?.amount ?? null;
}

/**
 * Extract common nutrients from food nutrients array
 * @param {Array} nutrients - Array of nutrient objects
 * @returns {Object} - Object with calories, protein, carbs, fat
 */
function extractCommonNutrients(nutrients) {
  if (!nutrients || !Array.isArray(nutrients)) {
    return { calories: null, protein: null, carbs: null, fat: null };
  }

  return {
    calories: extractNutrient(nutrients, '208'),
    protein: extractNutrient(nutrients, '203'),
    carbs: extractNutrient(nutrients, '205'),
    fat: extractNutrient(nutrients, '204'),
  };
}

/**
 * Import food data from JSON file
 * @param {string} jsonFilePath - Path to JSON file
 */
async function importFoodData(jsonFilePath) {
  console.log('📦 Starting food data import...');
  console.log(`📄 Reading file: ${jsonFilePath}`);

  // Check if file exists
  if (!fs.existsSync(jsonFilePath)) {
    throw new Error(`File not found: ${jsonFilePath}`);
  }

  // Read and parse JSON
  let data;
  try {
    const fileContent = fs.readFileSync(jsonFilePath, 'utf8');
    data = JSON.parse(fileContent);
  } catch (error) {
    throw new Error(`Failed to parse JSON file: ${error.message}`);
  }

  // Detect format: Foundation Foods or Survey Foods
  let foods;
  let dataType;
  let formatName;
  
  if (data.FoundationFoods && Array.isArray(data.FoundationFoods)) {
    foods = data.FoundationFoods;
    formatName = 'Foundation Foods';
    dataType = 'Foundation';
  } else if (data.SurveyFoods && Array.isArray(data.SurveyFoods)) {
    foods = data.SurveyFoods;
    formatName = 'Survey Foods';
    dataType = 'Survey (FNDDS)';
  } else {
    throw new Error('Invalid JSON structure: Neither FoundationFoods nor SurveyFoods array found');
  }

  console.log(`📊 Detected format: ${formatName}`);
  console.log(`📊 Found ${foods.length} foods to import\n`);

  let imported = 0;
  let skipped = 0;
  let errors = 0;
  const batchSize = 50; // Insert in batches for performance

  // Process in batches
  for (let i = 0; i < foods.length; i += batchSize) {
    const batch = foods.slice(i, i + batchSize);
    const foodRecords = [];

    for (const food of batch) {
      try {
        // Extract common nutrients
        const commonNutrients = extractCommonNutrients(food.foodNutrients || []);

        // Handle category - Foundation uses foodCategory, Survey uses wweiaFoodCategory
        let foodCategory = null;
        if (food.foodCategory?.description) {
          foodCategory = food.foodCategory.description;
        } else if (food.wweiaFoodCategory?.wweiaFoodCategoryDescription) {
          foodCategory = food.wweiaFoodCategory.wweiaFoodCategoryDescription;
        }

        // Build food record
        const foodRecord = {
          fdcId: food.fdcId,
          ndbNumber: food.ndbNumber || null, // Survey foods don't have ndbNumber
          description: food.description || '',
          foodClass: food.foodClass || null,
          foodCategory: foodCategory,
          scientificName: food.scientificName || null,
          calories: commonNutrients.calories,
          protein: commonNutrients.protein,
          carbs: commonNutrients.carbs,
          fat: commonNutrients.fat,
          allNutrients: JSON.stringify(food.foodNutrients || []),
          foodPortions: JSON.stringify(food.foodPortions || []),
          nutrientConversionFactors: JSON.stringify(food.nutrientConversionFactors || []),
          dataType: food.dataType || dataType, // Use detected dataType as fallback
          publicationDate: food.publicationDate || null,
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
      const created = await Food.bulkCreate(foodRecords, {
        ignoreDuplicates: true,
      });
      imported += created.length;
      skipped += (foodRecords.length - created.length);

      // Update FTS5 index for each created record
      // Note: bulkCreate doesn't return created records in SQLite, so we need to query them
      const createdFdcIds = created.map(r => r.fdcId);
      if (createdFdcIds.length > 0) {
        const createdFoods = await Food.findAll({
          where: { fdcId: createdFdcIds }
        });

        for (const food of createdFoods) {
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
          } catch (ftsError) {
            // FTS5 insert might fail, log but continue
            console.error(`⚠️  FTS5 update error for food ${food.id}:`, ftsError.message);
          }
        }
      }

      const progress = ((i + batch.length) / foods.length * 100).toFixed(1);
      console.log(`✅ Progress: ${progress}% - Imported ${imported}, Skipped ${skipped}, Errors ${errors}`);
    } catch (error) {
      console.error(`❌ Batch insert error:`, error.message);
      errors += batch.length;
    }
  }

  console.log(`\n✨ Import complete!`);
  console.log(`   ✅ Imported: ${imported}`);
  console.log(`   ⏭️  Skipped: ${skipped}`);
  console.log(`   ❌ Errors: ${errors}`);
  console.log(`   📊 Total: ${foods.length}`);

  // Verify FTS5 index
  try {
    const [ftsCount] = await sequelize.query('SELECT COUNT(*) as count FROM foods_fts');
    console.log(`\n🔍 FTS5 index contains ${ftsCount[0].count} entries`);
  } catch (error) {
    console.warn(`⚠️  Could not verify FTS5 index: ${error.message}`);
  }
}

// Main execution
const jsonFilePath = process.argv[2] || 
  '/home/digit1024/Downloads/FoodData_Central_foundation_food_json_2025-12-18/FoodData_Central_foundation_food_json_2025-12-18.json';

importFoodData(jsonFilePath)
  .then(() => {
    console.log('\n✅ Import script completed successfully');
    process.exit(0);
  })
  .catch((error) => {
    console.error('\n💥 Fatal error:', error.message);
    console.error(error.stack);
    process.exit(1);
  });

