import { validateMealData } from '../src/utils/validators.js';

const validMeal = {
  mealName: 'Chicken Salad',
  date: '2024-01-15',
  time: '12:30',
  quantity: 1,
  unit: 'serving',
  calories: 350,
  protein: 40,
  carbs: 20,
  fat: 15,
};

describe('Meal Data Validators', () => {
  describe('validateMealData', () => {
    it('should pass validation with valid complete data', () => {
      const result = validateMealData(validMeal);
      expect(result.isValid).toBe(true);
      expect(result.errors).toHaveLength(0);
    });

    it('should fail validation when mealName is missing', () => {
      const { mealName, ...data } = validMeal;
      const result = validateMealData(data);
      expect(result.isValid).toBe(false);
      expect(result.errors).toContain(
        'Meal name is required and must be a non-empty string'
      );
    });

    it('should fail validation when calories is missing', () => {
      const { calories, ...data } = validMeal;
      const result = validateMealData(data);
      expect(result.isValid).toBe(false);
      expect(result.errors).toContain(
        'Calories is required and must be a positive number'
      );
    });

    it('should fail validation with invalid date format', () => {
      const result = validateMealData({ ...validMeal, date: '15-01-2024' });
      expect(result.isValid).toBe(false);
      expect(result.errors).toContain(
        'Date is required and must be in YYYY-MM-DD format'
      );
    });

    it('should accept zero values for optional macros', () => {
      const result = validateMealData({
        ...validMeal,
        protein: 0,
        carbs: 0,
        fat: 0,
      });
      expect(result.isValid).toBe(true);
    });
  });
});
