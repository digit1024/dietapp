# Frontend - Diet Tracker React App

Modern React application built with Vite, featuring component-based architecture, custom hooks, and comprehensive testing.

## 🏗️ Architecture

### Component Structure

```
src/
├── components/
│   ├── layout/          # Layout components
│   │   ├── Header
│   │   └── DateSelector
│   ├── meals/           # Meal-related components
│   │   ├── MealForm
│   │   ├── MealList
│   │   ├── MealItem
│   │   └── EditMealModal
│   └── summary/         # Summary components
│       └── SummaryCards
├── hooks/               # Custom React hooks
├── services/            # API service layer
├── utils/               # Utility functions
├── __tests__/          # Test files
├── App.jsx             # Main application
└── main.jsx            # Entry point
```

## 🚀 Quick Start

```bash
# Install dependencies
npm install

# Development server (port 3000)
npm run dev

# Build for production
npm run build

# Preview production build
npm run preview

# Run tests
npm test

# Run tests with UI
npm run test:ui

# Run tests with coverage
npm run test:coverage
```

## 🧩 Component Overview

### Layout Components

#### `Header`
Application header with title and subtitle.

```jsx
<Header />
```

#### `DateSelector`
Date navigation controls with prev/next buttons and date picker.

```jsx
<DateSelector 
  selectedDate={date} 
  onDateChange={handleDateChange} 
/>
```

**Props:**
- `selectedDate` (string) - Current date in YYYY-MM-DD format
- `onDateChange` (function) - Callback when date changes

### Summary Components

#### `SummaryCards`
Displays daily nutrition summary in card format.

```jsx
<SummaryCards summary={summaryData} />
```

**Props:**
- `summary` (object) - Summary data with totals

### Meal Components

#### `MealForm`
Form for adding new meals.

```jsx
<MealForm 
  onSubmit={handleSubmit} 
  onSuccess={showNotification} 
/>
```

**Props:**
- `onSubmit` (function) - Callback when form is submitted
- `onSuccess` (function) - Optional success callback

#### `MealList`
Container for displaying list of meals.

```jsx
<MealList 
  meals={meals}
  loading={loading}
  onEdit={handleEdit}
  onDelete={handleDelete}
/>
```

**Props:**
- `meals` (array) - Array of meal objects
- `loading` (boolean) - Loading state
- `onEdit` (function) - Edit callback
- `onDelete` (function) - Delete callback

#### `MealItem`
Individual meal display with actions.

```jsx
<MealItem 
  meal={mealData}
  onEdit={handleEdit}
  onDelete={handleDelete}
/>
```

**Props:**
- `meal` (object) - Meal data
- `onEdit` (function) - Edit callback
- `onDelete` (function) - Delete callback

#### `EditMealModal`
Modal for editing existing meals.

```jsx
<EditMealModal
  meal={meal}
  isOpen={isOpen}
  onClose={handleClose}
  onSubmit={handleSubmit}
/>
```

**Props:**
- `meal` (object) - Meal to edit
- `isOpen` (boolean) - Modal visibility
- `onClose` (function) - Close callback
- `onSubmit` (function) - Submit callback

## 🪝 Custom Hooks

### `useMeals`

Manages meal data and API operations.

```jsx
const {
  meals,
  summary,
  loading,
  error,
  createMeal,
  updateMeal,
  deleteMeal,
  refresh
} = useMeals(selectedDate);
```

**Parameters:**
- `selectedDate` (string) - Date to fetch meals for

**Returns:**
- `meals` (array) - Meals for selected date
- `summary` (object) - Daily summary
- `loading` (boolean) - Loading state
- `error` (string) - Error message if any
- `createMeal` (function) - Create meal function
- `updateMeal` (function) - Update meal function
- `deleteMeal` (function) - Delete meal function
- `refresh` (function) - Refresh data function

## 🔌 Services

### API Service (`services/api.js`)

Centralized API communication layer.

```javascript
import { getAllMeals, createMeal, updateMeal, deleteMeal, getDailySummary } from './services/api';

// Get all meals
const meals = await getAllMeals();

// Create meal
const newMeal = await createMeal(mealData);

// Update meal
const updated = await updateMeal(id, mealData);

// Delete meal
await deleteMeal(id);

// Get daily summary
const summary = await getDailySummary('2024-01-15');
```

## 🛠️ Utilities

### Date Utilities (`utils/dateUtils.js`)

```javascript
import { formatDate, getToday, addDays, formatDateDisplay } from './utils/dateUtils';

const today = getToday();              // "2024-01-15"
const tomorrow = addDays(today, 1);    // "2024-01-16"
const display = formatDateDisplay(today); // "Monday, January 15, 2024"
```

### Constants (`utils/constants.js`)

```javascript
import { MEAL_TYPES, MEAL_TYPE_LABELS, MEAL_TYPE_ICONS } from './utils/constants';

// Use in forms, filters, etc.
```

## 🧪 Testing

### Test Files

```
src/__tests__/
├── dateUtils.test.js        # Utility function tests
├── SummaryCards.test.jsx    # Component tests
├── MealItem.test.jsx
├── DateSelector.test.jsx
└── MealList.test.jsx
```

### Writing Tests

```jsx
import { render, screen, fireEvent } from '@testing-library/react';
import { describe, it, expect, vi } from 'vitest';
import MyComponent from '../components/MyComponent';

describe('MyComponent', () => {
  it('should render correctly', () => {
    render(<MyComponent />);
    expect(screen.getByText('Hello')).toBeInTheDocument();
  });

  it('should handle click', () => {
    const handleClick = vi.fn();
    render(<MyComponent onClick={handleClick} />);
    fireEvent.click(screen.getByRole('button'));
    expect(handleClick).toHaveBeenCalled();
  });
});
```

### Running Tests

```bash
# Run all tests
npm test

# Watch mode
npm run test:watch

# Coverage
npm run test:coverage

# UI mode
npm run test:ui
```

## 🎨 Styling

### CSS Architecture

- Component-specific CSS files
- Global styles in `App.css` and `index.css`
- CSS variables for theming
- Responsive design with media queries

### CSS Variables

```css
:root {
  --primary: #4CAF50;
  --primary-dark: #388E3C;
  --secondary: #2196F3;
  --danger: #f44336;
  --card-bg: #ffffff;
  --text: #333333;
  --shadow: rgba(0, 0, 0, 0.1);
}
```

## ⚙️ Configuration

### Vite Config (`vite.config.js`)

- React plugin
- Dev server on port 3000
- Proxy to backend API
- Vitest configuration

### Proxy Setup

```javascript
server: {
  port: 3000,
  proxy: {
    '/api': {
      target: 'http://localhost:5000',
      changeOrigin: true,
    }
  }
}
```

## 🚀 Building for Production

```bash
# Build
npm run build

# Preview
npm run preview
```

Output: `dist/` directory

## 🔧 Development Tips

### Component Creation Checklist

1. Create component file in appropriate directory
2. Create corresponding CSS file
3. Add PropTypes validation
4. Write component tests
5. Export from component
6. Update documentation

### Best Practices

✅ Use functional components with hooks  
✅ Add PropTypes for all props  
✅ Keep components small and focused  
✅ Extract reusable logic to custom hooks  
✅ Write descriptive test names  
✅ Use semantic HTML  
✅ Follow accessibility guidelines  

## 📱 Responsive Design

Breakpoints:
- Mobile: < 768px
- Tablet: 768px - 1024px
- Desktop: > 1024px

## 🐛 Debugging

```bash
# React Developer Tools
# Install browser extension

# Vite debug mode
DEBUG=vite:* npm run dev
```

## 📦 Dependencies

### Core
- `react` - UI library
- `react-dom` - React DOM renderer
- `prop-types` - Runtime type checking

### Development
- `vite` - Build tool
- `vitest` - Testing framework
- `@testing-library/react` - Component testing
- `@testing-library/jest-dom` - DOM matchers
- `@testing-library/user-event` - User interaction simulation

## 🔄 State Management

Currently using React hooks and component state. For larger apps, consider:
- Context API
- Zustand
- Redux Toolkit

## 📚 Resources

- [React Documentation](https://react.dev/)
- [Vite Documentation](https://vitejs.dev/)
- [Testing Library](https://testing-library.com/)
- [Vitest](https://vitest.dev/)

---

Built with React and Vite
