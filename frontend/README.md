# Frontend - Diet Tracker React App

Modern React application built with Vite, featuring component-based architecture, custom hooks, and comprehensive testing.

## 🏗️ Architecture

### Component Structure

```
src/
├── auth/                # API key crypto, storage, AuthContext
├── components/
│   ├── auth/            # SetupScreen, UnlockScreen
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

## API key authentication

When the backend has `API_KEY_REQUIRED=true`, the app requires an API key before showing the diary.

### First-time setup

1. Issue a key on the server: `npm run auth:issue-key -- --label "Browser"`
2. Open the web app and enter the API key plus an **encryption password** (min 8 characters).
3. The key is encrypted and saved in `localStorage`. The password is never stored.

### Returning visits

- If credentials exist but the tab has no active session, enter your password to unlock.
- The decrypted key stays in `sessionStorage` until you close the tab or click **Lock** (encrypted blob remains in `localStorage`).

### Dev mode

If the server allows unauthenticated access (`API_KEY_REQUIRED=false`), setup offers **Continue without API key**. This is for local development only.

### Header actions

| Action | Effect |
|--------|--------|
| **Lock** | Clears session key; shows unlock screen |
| **Remove key** | Deletes encrypted credentials; shows setup |

### Security notes

- Encrypted `localStorage` deters casual inspection; `sessionStorage` holds the plaintext key while the tab is open.
- No password recovery — forgot password requires a new server key and setup again.
- XSS while unlocked can access the API as you.

### Environment variables

| Variable | Purpose |
|----------|---------|
| `VITE_API_BASE_URL` | API base (default `/api/v1`) |
| `VITE_API_KEY_REQUIRED` | Optional `true`/`false` to skip server probe in tests |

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

## State management

- **Auth:** `AuthContext` gates the app (setup / unlock / diary).
- **Data:** React hooks (`useMeals`, `useHistoricalCalories`) and component state.

## 📚 Resources

- [React Documentation](https://react.dev/)
- [Vite Documentation](https://vitejs.dev/)
- [Testing Library](https://testing-library.com/)
- [Vitest](https://vitest.dev/)

---

Built with React and Vite
