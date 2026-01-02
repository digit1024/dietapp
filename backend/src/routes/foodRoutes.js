import express from 'express';
import { searchFoods, getFoodById } from '../controllers/foodController.js';

const router = express.Router();

/**
 * @swagger
 * /foods/search:
 *   get:
 *     summary: Search foods with full-text search
 *     description: |
 *       Search foods by name, description, or category using SQLite FTS5 full-text search.
 *       
 *       **Search Features:**
 *       - Simple terms: `chicken` - finds foods containing "chicken"
 *       - Multiple terms: `chicken breast` - finds foods containing both words
 *       - OR operator: `chicken OR turkey` - finds foods with either word
 *       - Phrase search: `"chicken breast"` - exact phrase match
 *       - Prefix search: `chick*` - finds words starting with "chick"
 *       
 *       **Filtering:**
 *       - Filter by calorie range using `minCalories` and `maxCalories`
 *       - All nutrient values are per 100g (standard FDC format)
 *       
 *       **Pagination:**
 *       - Default: 20 items per page (max 100)
 *       - Use `page` and `limit` query parameters
 *       
 *       **Response Fields:**
 *       - `allNutrients` is excluded by default for performance
 *       - Use `includeNutrients=true` to include all nutrients
 *     tags: [Foods]
 *     parameters:
 *       - in: query
 *         name: q
 *         required: true
 *         schema:
 *           type: string
 *         description: Search query string
 *         example: 'chicken'
 *       - in: query
 *         name: minCalories
 *         schema:
 *           type: number
 *         description: Minimum calories per 100g
 *         example: 100
 *       - in: query
 *         name: maxCalories
 *         schema:
 *           type: number
 *         description: Maximum calories per 100g
 *         example: 300
 *       - in: query
 *         name: page
 *         schema:
 *           type: integer
 *           minimum: 1
 *           default: 1
 *         description: Page number
 *         example: 1
 *       - in: query
 *         name: limit
 *         schema:
 *           type: integer
 *           minimum: 1
 *           maximum: 100
 *           default: 20
 *         description: Number of items per page
 *         example: 20
 *       - in: query
 *         name: includeNutrients
 *         schema:
 *           type: boolean
 *         description: "Include allNutrients field in response (default: false)"
 *         example: false
 *     responses:
 *       200:
 *         description: Successful search response
 *         content:
 *           application/json:
 *             schema:
 *               type: object
 *               properties:
 *                 success:
 *                   type: boolean
 *                   example: true
 *                 count:
 *                   type: integer
 *                   example: 15
 *                 data:
 *                   type: array
 *                   items:
 *                     $ref: '#/components/schemas/Food'
 *                 pagination:
 *                   $ref: '#/components/schemas/Pagination'
 *       400:
 *         $ref: '#/components/responses/BadRequest'
 *       500:
 *         $ref: '#/components/responses/InternalServerError'
 */
router.get('/search', searchFoods);

/**
 * @swagger
 * /foods/{id}:
 *   get:
 *     summary: Get food by ID
 *     description: Get complete details for a specific food by internal database ID. By default, allNutrients is excluded for performance. Use `includeNutrients=true` to include it.
 *     tags: [Foods]
 *     parameters:
 *       - in: path
 *         name: id
 *         required: true
 *         schema:
 *           type: integer
 *         description: Food ID
 *         example: 1
 *       - in: query
 *         name: includeNutrients
 *         schema:
 *           type: boolean
 *         description: "Include allNutrients field in response (default: false)"
 *         example: false
 *     responses:
 *       200:
 *         description: Successful response with food data
 *         content:
 *           application/json:
 *             schema:
 *               type: object
 *               properties:
 *                 success:
 *                   type: boolean
 *                   example: true
 *                 data:
 *                   $ref: '#/components/schemas/Food'
 *       404:
 *         $ref: '#/components/responses/NotFound'
 *       500:
 *         $ref: '#/components/responses/InternalServerError'
 */
router.get('/:id', getFoodById);

export default router;

