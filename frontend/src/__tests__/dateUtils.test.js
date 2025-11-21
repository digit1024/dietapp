import { describe, it, expect } from 'vitest';
import { formatDate, getToday, addDays, formatDateDisplay } from '../utils/dateUtils';

describe('dateUtils', () => {
  describe('formatDate', () => {
    it('should format date to YYYY-MM-DD', () => {
      const date = new Date('2024-01-15T10:30:00');
      expect(formatDate(date)).toBe('2024-01-15');
    });
  });

  describe('getToday', () => {
    it('should return today in YYYY-MM-DD format', () => {
      const today = getToday();
      expect(today).toMatch(/^\d{4}-\d{2}-\d{2}$/);
    });
  });

  describe('addDays', () => {
    it('should add positive days', () => {
      expect(addDays('2024-01-15', 5)).toBe('2024-01-20');
    });

    it('should subtract days with negative input', () => {
      expect(addDays('2024-01-15', -5)).toBe('2024-01-10');
    });

    it('should handle month boundaries', () => {
      expect(addDays('2024-01-31', 1)).toBe('2024-02-01');
    });

    it('should handle year boundaries', () => {
      expect(addDays('2023-12-31', 1)).toBe('2024-01-01');
    });
  });

  describe('formatDateDisplay', () => {
    it('should format date for display', () => {
      const formatted = formatDateDisplay('2024-01-15');
      expect(formatted).toContain('2024');
      expect(formatted).toContain('January');
    });
  });
});
