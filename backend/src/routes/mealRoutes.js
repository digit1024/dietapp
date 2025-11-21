import express from 'express';
import {
  getAllMeals,
  getMealById,
  createMeal,
  updateMeal,
  deleteMeal,
  getDailySummary
} from '../controllers/mealController.js';

const router = express.Router();

/**
 * @route   GET /api/v1/meals
 * @desc    Get all meals
 * @access  Public
 */
router.get('/', getAllMeals);

/**
 * @route   GET /api/v1/meals/:id
 * @desc    Get meal by ID
 * @access  Public
 */
router.get('/:id', getMealById);

/**
 * @route   POST /api/v1/meals
 * @desc    Create new meal
 * @access  Public
 */
router.post('/', createMeal);

/**
 * @route   PUT /api/v1/meals/:id
 * @desc    Update meal
 * @access  Public
 */
router.put('/:id', updateMeal);

/**
 * @route   DELETE /api/v1/meals/:id
 * @desc    Delete meal
 * @access  Public
 */
router.delete('/:id', deleteMeal);

/**
 * @route   GET /api/v1/meals/summary/:date
 * @desc    Get daily summary
 * @access  Public
 */
router.get('/summary/:date', getDailySummary);

export default router;
