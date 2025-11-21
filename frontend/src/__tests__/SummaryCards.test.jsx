import { describe, it, expect } from 'vitest';
import { render, screen } from '@testing-library/react';
import SummaryCards from '../components/summary/SummaryCards';

describe('SummaryCards', () => {
  it('should render all summary cards', () => {
    const summary = {
      totalCalories: 1500,
      totalProtein: 100,
      totalCarbs: 150,
      totalFats: 50,
    };

    render(<SummaryCards summary={summary} />);

    expect(screen.getByText('1500')).toBeInTheDocument();
    expect(screen.getByText('100g')).toBeInTheDocument();
    expect(screen.getByText('150g')).toBeInTheDocument();
    expect(screen.getByText('50g')).toBeInTheDocument();
    expect(screen.getByText('Calories')).toBeInTheDocument();
    expect(screen.getByText('Protein')).toBeInTheDocument();
    expect(screen.getByText('Carbs')).toBeInTheDocument();
    expect(screen.getByText('Fats')).toBeInTheDocument();
  });

  it('should round decimal values', () => {
    const summary = {
      totalCalories: 1523.7,
      totalProtein: 99.3,
      totalCarbs: 148.9,
      totalFats: 51.2,
    };

    render(<SummaryCards summary={summary} />);

    expect(screen.getByText('1524')).toBeInTheDocument();
    expect(screen.getByText('99g')).toBeInTheDocument();
    expect(screen.getByText('149g')).toBeInTheDocument();
    expect(screen.getByText('51g')).toBeInTheDocument();
  });

  it('should render nothing when summary is null', () => {
    const { container } = render(<SummaryCards summary={null} />);
    expect(container.firstChild).toBeNull();
  });

  it('should render zero values correctly', () => {
    const summary = {
      totalCalories: 0,
      totalProtein: 0,
      totalCarbs: 0,
      totalFats: 0,
    };

    render(<SummaryCards summary={summary} />);

    expect(screen.getByText('0')).toBeInTheDocument();
    expect(screen.getAllByText('0g')).toHaveLength(3);
  });
});
