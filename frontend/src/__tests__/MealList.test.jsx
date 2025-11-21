import { describe, it, expect, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import MealList from '../components/meals/MealList';

describe('MealList', () => {
  const mockMeals = [
    {
      id: 1,
      name: 'Breakfast',
      calories: 300,
      protein: 20,
      carbs: 30,
      fats: 10,
      mealType: 'breakfast',
    },
    {
      id: 2,
      name: 'Lunch',
      calories: 500,
      protein: 40,
      carbs: 50,
      fats: 20,
      mealType: 'lunch',
    },
  ];

  const mockOnEdit = vi.fn();
  const mockOnDelete = vi.fn();

  it('should render all meals', () => {
    render(<MealList meals={mockMeals} loading={false} onEdit={mockOnEdit} onDelete={mockOnDelete} />);

    expect(screen.getByText('Breakfast')).toBeInTheDocument();
    expect(screen.getByText('Lunch')).toBeInTheDocument();
    expect(screen.getByText(/Today's Meals \(2\)/)).toBeInTheDocument();
  });

  it('should show loading state', () => {
    render(<MealList meals={[]} loading={true} onEdit={mockOnEdit} onDelete={mockOnDelete} />);

    expect(screen.getByText('Loading meals...')).toBeInTheDocument();
  });

  it('should show empty state when no meals', () => {
    render(<MealList meals={[]} loading={false} onEdit={mockOnEdit} onDelete={mockOnDelete} />);

    expect(screen.getByText('No meals logged for this day yet.')).toBeInTheDocument();
    expect(screen.getByText('Add your first meal above!')).toBeInTheDocument();
  });

  it('should show empty state when meals is null', () => {
    render(<MealList meals={null} loading={false} onEdit={mockOnEdit} onDelete={mockOnDelete} />);

    expect(screen.getByText('No meals logged for this day yet.')).toBeInTheDocument();
  });
});
