import { describe, it, expect, vi } from 'vitest';
import { render, screen, fireEvent } from '@testing-library/react';
import DateSelector from '../components/layout/DateSelector';

describe('DateSelector', () => {
  const mockOnDateChange = vi.fn();
  const testDate = '2024-01-15';

  it('should render with correct date value', () => {
    render(<DateSelector selectedDate={testDate} onDateChange={mockOnDateChange} />);

    const dateInput = screen.getByDisplayValue(testDate);
    expect(dateInput).toBeInTheDocument();
  });

  it('should call onDateChange when date input changes', () => {
    render(<DateSelector selectedDate={testDate} onDateChange={mockOnDateChange} />);

    const dateInput = screen.getByDisplayValue(testDate);
    fireEvent.change(dateInput, { target: { value: '2024-01-20' } });

    expect(mockOnDateChange).toHaveBeenCalledWith('2024-01-20');
  });

  it('should call onDateChange with previous day when prev button clicked', () => {
    render(<DateSelector selectedDate={testDate} onDateChange={mockOnDateChange} />);

    const prevButton = screen.getByLabelText('Previous day');
    fireEvent.click(prevButton);

    expect(mockOnDateChange).toHaveBeenCalledWith('2024-01-14');
  });

  it('should call onDateChange with next day when next button clicked', () => {
    render(<DateSelector selectedDate={testDate} onDateChange={mockOnDateChange} />);

    const nextButton = screen.getByLabelText('Next day');
    fireEvent.click(nextButton);

    expect(mockOnDateChange).toHaveBeenCalledWith('2024-01-16');
  });

  it('should call onDateChange with today when Today button clicked', () => {
    render(<DateSelector selectedDate={testDate} onDateChange={mockOnDateChange} />);

    const todayButton = screen.getByText('Today');
    fireEvent.click(todayButton);

    expect(mockOnDateChange).toHaveBeenCalled();
    // Check if it's in YYYY-MM-DD format
    const calledDate = mockOnDateChange.mock.calls[0][0];
    expect(calledDate).toMatch(/^\d{4}-\d{2}-\d{2}$/);
  });
});
