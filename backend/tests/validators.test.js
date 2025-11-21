import { validateMealData } from '../src/utils/validators.js';
import { MEAL_TYPES } from '../src/config/constants.js';

describe('Meal Data Validators', () => {
  describe('validateMealData', () => {
    it('should pass validation with valid complete data', () => {
      const data = {
        name: 'Chicken Salad',
        calories: 350,
        protein: 30,
        carbs: 20,
        fats: 10,
        mealType: MEAL_TYPES.LUNCH,
        date: '2024-01-15'
      };

      const result = validateMealData(data);
      
      expect(result.isValid).toBe(true);
      expect(result.errors).toHaveLength(0);
    });

    it('should pass validation with minimal required data', () => {
      const data = {
        name: 'Simple Meal',
        calories: 200
      };

      const result = validateMealData(data);
      
      expect(result.isValid).toBe(true);
      expect(result.errors).toHaveLength(0);
    });

    it('should fail validation when name is missing', () => {
      const data = {
        calories: 300
      };

      const result = validateMealData(data);
      
      expect(result.isValid).toBe(false);
      expect(result.errors).toContain('Name is required and must be a non-empty string');
    });

    it('should fail validation when name is empty string', () => {
      const data = {
        name: '   ',
        calories: 300
      };

      const result = validateMealData(data);
      
      expect(result.isValid).toBe(false);
    });

    it('should fail validation when calories is missing', () => {
      const data = {
        name: 'Test Meal'
      };

      const result = validateMealData(data);
      
      expect(result.isValid).toBe(false);
      expect(result.errors).toContain('Calories is required');
    });

    it('should fail validation when calories is negative', () => {
      const data = {
        name: 'Test Meal',
        calories: -100
      };

      const result = validateMealData(data);
      
      expect(result.isValid).toBe(false);
      expect(result.errors).toContain('Calories must be a positive number');
    });

    it('should fail validation when protein is negative', () => {
      const data = {
        name: 'Test Meal',
        calories: 300,
        protein: -10
      };

      const result = validateMealData(data);
      
      expect(result.isValid).toBe(false);
      expect(result.errors).toContain('Protein must be a positive number');
    });

    it('should fail validation when carbs is negative', () => {
      const data = {
        name: 'Test Meal',
        calories: 300,
        carbs: -20
      };

      const result = validateMealData(data);
      
      expect(result.isValid).toBe(false);
    });

    it('should fail validation when fats is negative', () => {
      const data = {
        name: 'Test Meal',
        calories: 300,
        fats: -5
      };

      const result = validateMealData(data);
      
      expect(result.isValid).toBe(false);
    });

    it('should fail validation with invalid meal type', () => {
      const data = {
        name: 'Test Meal',
        calories: 300,
        mealType: 'invalid-type'
      };

      const result = validateMealData(data);
      
      expect(result.isValid).toBe(false);
      expect(result.errors.some(err => err.includes('Meal type must be one of'))).toBe(true);
    });

    it('should fail validation with invalid date format', () => {
      const data = {
        name: 'Test Meal',
        calories: 300,
        date: '01/15/2024' // Wrong format
      };

      const result = validateMealData(data);
      
      expect(result.isValid).toBe(false);
      expect(result.errors).toContain('Date must be in YYYY-MM-DD format');
    });

    it('should pass validation with valid date format', () => {
      const data = {
        name: 'Test Meal',
        calories: 300,
        date: '2024-01-15'
      };

      const result = validateMealData(data);
      
      expect(result.isValid).toBe(true);
    });

    it('should accept zero values for optional fields', () => {
      const data = {
        name: 'Test Meal',
        calories: 300,
        protein: 0,
        carbs: 0,
        fats: 0
      };

      const result = validateMealData(data);
      
      expect(result.isValid).toBe(true);
    });
  });
});
