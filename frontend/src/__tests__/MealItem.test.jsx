import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, fireEvent } from '@testing-library/react';
import MealItem from '../components/meals/MealItem';

describe('MealItem', () => {
  const mockMeal = {
    id: 1,
    name: 'Chicken Salad',
    calories: 350,
    protein: 30,
    carbs: 20,
    fats: 15,
    mealType: 'lunch',
  };

  let mockOnEdit;
  let mockOnDelete;

  beforeEach(() => {
    mockOnEdit = vi.fn();
    mockOnDelete = vi.fn();
  });

  it('should render meal information correctly', () => {
    render(<MealItem meal={mockMeal} onEdit={mockOnEdit} onDelete={mockOnDelete} />);

    expect(screen.getByText('Chicken Salad')).toBeInTheDocument();
    expect(screen.getByText(/350 cal/)).toBeInTheDocument();
    expect(screen.getByText(/30g/)).toBeInTheDocument();
    expect(screen.getByText(/20g/)).toBeInTheDocument();
    expect(screen.getByText(/15g/)).toBeInTheDocument();
  });

  it('should call onEdit when edit button is clicked', () => {
    render(<MealItem meal={mockMeal} onEdit={mockOnEdit} onDelete={mockOnDelete} />);

    const editButton = screen.getByText(/Edit/);
    fireEvent.click(editButton);

    expect(mockOnEdit).toHaveBeenCalledWith(mockMeal);
  });

  it('should call onDelete when delete button is clicked and confirmed', () => {
    // Mock window.confirm
    window.confirm = vi.fn(() => true);

    render(<MealItem meal={mockMeal} onEdit={mockOnEdit} onDelete={mockOnDelete} />);

    const deleteButton = screen.getByText(/Delete/);
    fireEvent.click(deleteButton);

    expect(window.confirm).toHaveBeenCalled();
    expect(mockOnDelete).toHaveBeenCalledWith(1);
  });

  it('should not call onDelete when deletion is cancelled', () => {
    window.confirm = vi.fn(() => false);

    render(<MealItem meal={mockMeal} onEdit={mockOnEdit} onDelete={mockOnDelete} />);

    const deleteButton = screen.getByText(/Delete/);
    fireEvent.click(deleteButton);

    expect(window.confirm).toHaveBeenCalled();
    expect(mockOnDelete).not.toHaveBeenCalled();
  });

  it('should round decimal values', () => {
    const mealWithDecimals = {
      ...mockMeal,
      calories: 350.7,
      protein: 29.3,
      carbs: 19.8,
      fats: 14.6,
    };

    render(<MealItem meal={mealWithDecimals} onEdit={mockOnEdit} onDelete={mockOnDelete} />);

    expect(screen.getByText(/351 cal/)).toBeInTheDocument();
    expect(screen.getByText(/29g/)).toBeInTheDocument();
    expect(screen.getByText(/20g/)).toBeInTheDocument();
    expect(screen.getByText(/15g/)).toBeInTheDocument();
  });
});
