import express from 'express';
import {
  getAllMeals,
  getMealById,
  createMeal,
  updateMeal,
  deleteMeal,
  getDailySummary,
  getWeeklySummary
} from '../controllers/mealController.js';

const router = express.Router();

/**
 * @swagger
 * /meals:
 *   get:
 *     summary: Get meals with filtering and pagination
 *     description: |
 *       Retrieve a list of meals with optional filtering by date and pagination support.
 *       
 *       **Pagination Methods:**
 *       - **Offset-based (page/limit)**: Use `page` and `limit` query parameters for traditional pagination
 *       - **Cursor-based (after/limit)**: Use `after` and `limit` query parameters for cursor-based pagination (better for large datasets)
 *       
 *       **Date Filtering:**
 *       - Use `date=YYYY-MM-DD` to filter meals by specific date
 *       - Use `date=today` to get today's meals
 *       - When date is specified without pagination, all meals for that date are returned (usually small dataset)
 *       
 *       **Default Behavior:**
 *       - Default limit is 20 items per page (max 100)
 *       - When no pagination parameters are provided with date filter, pagination is skipped
 *       - When no date filter is provided, all meals are returned (paginated by default)
 *     tags: [Meals]
 *     parameters:
 *       - in: query
 *         name: date
 *         schema:
 *           type: string
 *           format: date
 *         description: Filter meals by date. Use 'today' for current date or YYYY-MM-DD format
 *         example: '2024-01-15'
 *       - in: query
 *         name: page
 *         schema:
 *           type: integer
 *           minimum: 1
 *           default: 1
 *         description: Page number for offset-based pagination (use with limit)
 *         example: 1
 *       - in: query
 *         name: limit
 *         schema:
 *           type: integer
 *           minimum: 1
 *           maximum: 100
 *           default: 20
 *         description: Number of items per page (works with both page and after parameters)
 *         example: 20
 *       - in: query
 *         name: after
 *         schema:
 *           type: integer
 *         description: Cursor for cursor-based pagination. Use the ID from nextCursor in previous response (use with limit)
 *         example: 123
 *     responses:
 *       200:
 *         description: Successful response with list of meals and optional pagination metadata
 *         content:
 *           application/json:
 *             schema:
 *               $ref: '#/components/schemas/MealListResponse'
 *             examples:
 *               paginated:
 *                 summary: Paginated response (offset-based)
 *                 value:
 *                   success: true
 *                   count: 20
 *                   data: []
 *                   pagination:
 *                     page: 1
 *                     limit: 20
 *                     total: 150
 *                     totalPages: 8
 *                     hasNext: true
 *                     hasPrev: false
 *               cursor:
 *                 summary: Paginated response (cursor-based)
 *                 value:
 *                   success: true
 *                   count: 20
 *                   data: []
 *                   pagination:
 *                     limit: 20
 *                     hasNext: true
 *                     nextCursor: 123
 *               noPagination:
 *                 summary: Response without pagination (date filter only)
 *                 value:
 *                   success: true
 *                   count: 5
 *                   data: []
 *       400:
 *         $ref: '#/components/responses/BadRequest'
 *       500:
 *         $ref: '#/components/responses/InternalServerError'
 */
router.get('/', getAllMeals);

/**
 * @swagger
 * /meals/summary/{date}:
 *   get:
 *     summary: Get daily nutritional summary
 *     description: |
 *       Retrieve a comprehensive nutritional summary for a specific date, including:
 *       - Total calories, protein, carbohydrates, fat, fiber, and sugar consumed
 *       - Number of meals recorded
 *       - Complete list of meals for that date with meal types automatically assigned
 *       
 *       Meals are automatically categorized by time:
 *       - Breakfast: 6:00 AM - 10:59 AM
 *       - Lunch: 11:00 AM - 1:59 PM
 *       - Snack: 2:00 PM - 4:59 PM
 *       - Dinner: 5:00 PM - 8:59 PM
 *       - Other: 9:00 PM - 5:59 AM
 *     tags: [Summary]
 *     parameters:
 *       - in: path
 *         name: date
 *         required: true
 *         schema:
 *           type: string
 *           format: date
 *         description: Date in YYYY-MM-DD format
 *         example: '2024-01-15'
 *     responses:
 *       200:
 *         description: Successful response with daily summary
 *         content:
 *           application/json:
 *             schema:
 *               type: object
 *               properties:
 *                 success:
 *                   type: boolean
 *                   example: true
 *                 data:
 *                   $ref: '#/components/schemas/DailySummary'
 *       500:
 *         $ref: '#/components/responses/InternalServerError'
 */
router.get('/summary/weekly', getWeeklySummary);
router.get('/summary/:date', getDailySummary);

/**
 * @swagger
 * /meals/{id}:
 *   get:
 *     summary: Get a specific meal by ID
 *     description: Retrieve detailed information about a single meal using its unique identifier
 *     tags: [Meals]
 *     parameters:
 *       - in: path
 *         name: id
 *         required: true
 *         schema:
 *           type: integer
 *         description: Meal ID
 *         example: 1
 *     responses:
 *       200:
 *         description: Successful response with meal data
 *         content:
 *           application/json:
 *             schema:
 *               type: object
 *               properties:
 *                 success:
 *                   type: boolean
 *                   example: true
 *                 data:
 *                   $ref: '#/components/schemas/Meal'
 *       404:
 *         $ref: '#/components/responses/NotFound'
 *       500:
 *         $ref: '#/components/responses/InternalServerError'
 */
router.get('/:id', getMealById);

/**
 * @swagger
 * /meals:
 *   post:
 *     summary: Create a new meal entry
 *     description: |
 *       Create a new meal record with nutritional information. 
 *       The meal type (breakfast, lunch, dinner, snack, other) is automatically determined based on the time.
 *       
 *       **📌 Required Fields:**
 *       - `date` (string, format: YYYY-MM-DD) - Date when the meal was consumed
 *       - `time` (string, format: HH:MM:SS) - Time when the meal was consumed
 *       - `mealName` (string) - Name/description of the meal
 *       - `quantity` (number, float) - Amount of food consumed
 *       - `unit` (string) - **⚠️ RECOMMENDED: Always use "grams" for consistency and accurate tracking**
 *       - `calories` (integer) - Total caloric content
 *       
 *       **📊 Optional Nutritional Fields (all in grams):**
 *       - `protein` (number, float) - Protein content in grams
 *       - `carbs` (number, float) - Carbohydrate content in grams
 *       - `fat` (number, float) - Fat content in grams
 *       - `fiber` (number, float) - Fiber content in grams
 *       - `sugar` (number, float) - Sugar content in grams
 *       - `notes` (string) - Additional comments or observations
 *       
 *       **💡 Best Practices:**
 *       - Use "grams" as the unit for all food measurements to maintain consistency
 *       - Include all macronutrient values when possible for accurate tracking
 *       - Provide detailed meal names for better historical tracking
 *     tags: [Meals]
 *     requestBody:
 *       required: true
 *       content:
 *         application/json:
 *           schema:
 *             $ref: '#/components/schemas/MealInput'
 *           examples:
 *             breakfast:
 *               summary: 🍳 Breakfast - Scrambled eggs with toast
 *               value:
 *                 date: '2024-01-15'
 *                 time: '08:30:00'
 *                 mealName: 'Scrambled Eggs with Whole Wheat Toast'
 *                 quantity: 150
 *                 unit: 'grams'
 *                 calories: 320
 *                 protein: 22.5
 *                 carbs: 18.0
 *                 fat: 16.0
 *                 fiber: 3.5
 *                 sugar: 2.0
 *                 notes: 'Made with 2 eggs and butter, 2 slices of toast'
 *             lunch:
 *               summary: 🥗 Lunch - Grilled chicken salad
 *               value:
 *                 date: '2024-01-15'
 *                 time: '13:00:00'
 *                 mealName: 'Grilled Chicken Caesar Salad'
 *                 quantity: 350
 *                 unit: 'grams'
 *                 calories: 450
 *                 protein: 35.0
 *                 carbs: 25.0
 *                 fat: 22.0
 *                 fiber: 6.0
 *                 sugar: 4.5
 *                 notes: 'Light dressing, extra vegetables'
 *             snack:
 *               summary: 🍎 Snack - Apple with peanut butter
 *               value:
 *                 date: '2024-01-15'
 *                 time: '15:30:00'
 *                 mealName: 'Apple with Natural Peanut Butter'
 *                 quantity: 200
 *                 unit: 'grams'
 *                 calories: 280
 *                 protein: 8.5
 *                 carbs: 32.0
 *                 fat: 14.0
 *                 fiber: 5.5
 *                 sugar: 22.0
 *                 notes: '1 medium apple (180g) + 1 tbsp peanut butter (20g)'
 *             dinner:
 *               summary: 🍝 Dinner - Pasta with marinara
 *               value:
 *                 date: '2024-01-15'
 *                 time: '19:00:00'
 *                 mealName: 'Whole Wheat Pasta with Marinara Sauce'
 *                 quantity: 300
 *                 unit: 'grams'
 *                 calories: 420
 *                 protein: 16.0
 *                 carbs: 75.0
 *                 fat: 6.0
 *                 fiber: 9.0
 *                 sugar: 8.0
 *                 notes: 'Homemade marinara with vegetables'
 *             minimal:
 *               summary: ⚡ Minimal - Only required fields
 *               value:
 *                 date: '2024-01-15'
 *                 time: '10:00:00'
 *                 mealName: 'Protein Shake'
 *                 quantity: 250
 *                 unit: 'grams'
 *                 calories: 180
 *     responses:
 *       201:
 *         description: Meal created successfully
 *         content:
 *           application/json:
 *             schema:
 *               type: object
 *               properties:
 *                 success:
 *                   type: boolean
 *                   example: true
 *                 data:
 *                   $ref: '#/components/schemas/Meal'
 *             example:
 *               success: true
 *               data:
 *                 id: 42
 *                 date: '2024-01-15'
 *                 time: '08:30:00'
 *                 mealName: 'Scrambled Eggs with Whole Wheat Toast'
 *                 quantity: 150
 *                 unit: 'grams'
 *                 calories: 320
 *                 protein: 22.5
 *                 carbs: 18.0
 *                 fat: 16.0
 *                 fiber: 3.5
 *                 sugar: 2.0
 *                 notes: 'Made with 2 eggs and butter, 2 slices of toast'
 *                 created_at: '2024-01-15T08:30:00.000Z'
 *       400:
 *         $ref: '#/components/responses/BadRequest'
 *       500:
 *         $ref: '#/components/responses/InternalServerError'
 */
router.post('/', createMeal);

/**
 * @swagger
 * /meals/{id}:
 *   put:
 *     summary: Update an existing meal
 *     description: |
 *       Update one or more fields of an existing meal. 
 *       If the time is updated, the meal type will be automatically recalculated.
 *       Only provided fields will be updated; omitted fields remain unchanged.
 *       
 *       **📝 Updatable Fields:**
 *       - `date` (string, format: YYYY-MM-DD) - Date when the meal was consumed
 *       - `time` (string, format: HH:MM:SS) - Time when the meal was consumed (triggers meal type recalculation)
 *       - `mealName` (string) - Name/description of the meal
 *       - `quantity` (number, float) - Amount of food consumed
 *       - `unit` (string) - **⚠️ RECOMMENDED: Always use "grams" for consistency**
 *       - `calories` (integer) - Total caloric content
 *       - `protein` (number, float) - Protein content in grams
 *       - `carbs` (number, float) - Carbohydrate content in grams
 *       - `fat` (number, float) - Fat content in grams
 *       - `fiber` (number, float) - Fiber content in grams
 *       - `sugar` (number, float) - Sugar content in grams
 *       - `notes` (string) - Additional comments or observations
 *       
 *       **💡 Update Strategy:**
 *       - Partial updates are supported - send only the fields you want to change
 *       - All macronutrient values should be expressed in grams
 *       - Updating the time field will automatically recategorize the meal (breakfast/lunch/dinner/snack/other)
 *     tags: [Meals]
 *     parameters:
 *       - in: path
 *         name: id
 *         required: true
 *         schema:
 *           type: integer
 *         description: Meal ID
 *         example: 42
 *     requestBody:
 *       required: true
 *       content:
 *         application/json:
 *           schema:
 *             $ref: '#/components/schemas/MealInput'
 *           examples:
 *             updateNutrition:
 *               summary: 📊 Update nutritional values only
 *               value:
 *                 protein: 28.0
 *                 carbs: 22.0
 *                 fat: 18.5
 *                 fiber: 4.0
 *             updateQuantity:
 *               summary: ⚖️ Update quantity and recalculate calories
 *               value:
 *                 quantity: 200
 *                 unit: 'grams'
 *                 calories: 380
 *                 protein: 25.0
 *                 carbs: 20.0
 *                 fat: 18.0
 *             updateTime:
 *               summary: ⏰ Change meal time (triggers meal type recalculation)
 *               value:
 *                 time: '12:30:00'
 *                 notes: 'Moved from breakfast to lunch'
 *             fullUpdate:
 *               summary: 🔄 Complete meal update
 *               value:
 *                 date: '2024-01-15'
 *                 time: '13:15:00'
 *                 mealName: 'Grilled Salmon with Quinoa'
 *                 quantity: 400
 *                 unit: 'grams'
 *                 calories: 520
 *                 protein: 42.0
 *                 carbs: 38.0
 *                 fat: 20.0
 *                 fiber: 7.5
 *                 sugar: 3.0
 *                 notes: 'Fresh Atlantic salmon with steamed vegetables'
 *             addNotes:
 *               summary: 📝 Add notes to existing meal
 *               value:
 *                 notes: 'Added extra vegetables for more fiber'
 *     responses:
 *       200:
 *         description: Meal updated successfully
 *         content:
 *           application/json:
 *             schema:
 *               type: object
 *               properties:
 *                 success:
 *                   type: boolean
 *                   example: true
 *                 data:
 *                   $ref: '#/components/schemas/Meal'
 *             example:
 *               success: true
 *               data:
 *                 id: 42
 *                 date: '2024-01-15'
 *                 time: '13:15:00'
 *                 mealName: 'Grilled Salmon with Quinoa'
 *                 quantity: 400
 *                 unit: 'grams'
 *                 calories: 520
 *                 protein: 42.0
 *                 carbs: 38.0
 *                 fat: 20.0
 *                 fiber: 7.5
 *                 sugar: 3.0
 *                 notes: 'Fresh Atlantic salmon with steamed vegetables'
 *                 created_at: '2024-01-15T08:30:00.000Z'
 *       400:
 *         $ref: '#/components/responses/BadRequest'
 *       404:
 *         $ref: '#/components/responses/NotFound'
 *       500:
 *         $ref: '#/components/responses/InternalServerError'
 */
router.put('/:id', updateMeal);

/**
 * @swagger
 * /meals/{id}:
 *   delete:
 *     summary: Delete a meal entry
 *     description: Permanently delete a meal record from the database. This action cannot be undone.
 *     tags: [Meals]
 *     parameters:
 *       - in: path
 *         name: id
 *         required: true
 *         schema:
 *           type: integer
 *         description: Meal ID
 *         example: 1
 *     responses:
 *       204:
 *         description: Meal deleted successfully
 *       404:
 *         $ref: '#/components/responses/NotFound'
 *       500:
 *         $ref: '#/components/responses/InternalServerError'
 */
router.delete('/:id', deleteMeal);

export default router;
