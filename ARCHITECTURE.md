# 🏗️ Architecture Documentation

Complete technical architecture of the Diet Tracker application.

## 📊 System Overview

```
┌─────────────────────────────────────────────────────────────┐
│                         Browser                             │
│                  http://localhost:3000                      │
└────────────────────┬────────────────────────────────────────┘
                     │
                     │ HTTP Requests
                     │
┌────────────────────▼────────────────────────────────────────┐
│                    React Frontend                           │
│                       (Vite)                                │
│  ┌──────────────────────────────────────────────────────┐  │
│  │  Components Layer                                    │  │
│  │  - Header, DateSelector, SummaryCards                │  │
│  │  - MealForm, MealList, MealItem, EditMealModal      │  │
│  └──────────────────────────────────────────────────────┘  │
│  ┌──────────────────────────────────────────────────────┐  │
│  │  Hooks Layer                                         │  │
│  │  - useMeals (data management)                        │  │
│  └──────────────────────────────────────────────────────┘  │
│  ┌──────────────────────────────────────────────────────┐  │
│  │  Services Layer                                      │  │
│  │  - API Service (HTTP client)                         │  │
│  └──────────────────────────────────────────────────────┘  │
└────────────────────┬────────────────────────────────────────┘
                     │
                     │ /api/v1/* (Proxied by Vite)
                     │
┌────────────────────▼────────────────────────────────────────┐
│                   Express Backend                           │
│                 http://localhost:5000                       │
│  ┌──────────────────────────────────────────────────────┐  │
│  │  Middleware Layer                                    │  │
│  │  - Helmet (security), CORS, Body Parser              │  │
│  │  - Morgan (logging), Error Handler                   │  │
│  └──────────────────────────────────────────────────────┘  │
│  ┌──────────────────────────────────────────────────────┐  │
│  │  Routes Layer                                        │  │
│  │  - /api/v1/meals/*                                   │  │
│  └──────────────────────────────────────────────────────┘  │
│  ┌──────────────────────────────────────────────────────┐  │
│  │  Controllers Layer                                   │  │
│  │  - Business logic, request handling                  │  │
│  └──────────────────────────────────────────────────────┘  │
│  ┌──────────────────────────────────────────────────────┐  │
│  │  Models Layer                                        │  │
│  │  - Data access, CRUD operations                      │  │
│  └──────────────────────────────────────────────────────┘  │
│  ┌──────────────────────────────────────────────────────┐  │
│  │  Data Storage (In-Memory)                            │  │
│  │  - Meals array (replaceable with DB)                 │  │
│  └──────────────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────┘
```

## 📁 File Structure

```
dietapp/
│
├── 📄 README.md                    # Main documentation
├── 📄 QUICKSTART.md                # Quick setup guide
├── 📄 ARCHITECTURE.md              # This file
├── 📄 package.json                 # Root scripts
│
├── 📁 backend/                     # Express.js Backend
│   ├── 📄 package.json             # Backend dependencies
│   ├── 📄 jest.config.js           # Jest configuration
│   ├── 📄 .env.example             # Environment template
│   ├── 📄 .gitignore               # Git ignore rules
│   ├── 📄 README.md                # Backend documentation
│   │
│   ├── 📁 src/                     # Source code
│   │   ├── 📄 server.js            # Entry point
│   │   ├── 📄 app.js               # Express app setup
│   │   │
│   │   ├── 📁 config/              # Configuration
│   │   │   └── 📄 constants.js     # App constants
│   │   │
│   │   ├── 📁 controllers/         # Request handlers
│   │   │   └── 📄 mealController.js
│   │   │
│   │   ├── 📁 models/              # Data models
│   │   │   └── 📄 Meal.js
│   │   │
│   │   ├── 📁 routes/              # API routes
│   │   │   └── 📄 mealRoutes.js
│   │   │
│   │   ├── 📁 middleware/          # Custom middleware
│   │   │   ├── 📄 errorHandler.js
│   │   │   └── 📄 logger.js
│   │   │
│   │   └── 📁 utils/               # Utilities
│   │       └── 📄 validators.js
│   │
│   └── 📁 tests/                   # Test files
│       ├── 📄 meal.test.js
│       └── 📄 validators.test.js
│
└── 📁 frontend/                    # React Frontend
    ├── 📄 package.json             # Frontend dependencies
    ├── 📄 vite.config.js           # Vite configuration
    ├── 📄 .gitignore               # Git ignore rules
    ├── 📄 README.md                # Frontend documentation
    ├── 📄 index.html               # HTML entry
    │
    ├── 📁 public/                  # Static assets
    │
    └── 📁 src/                     # Source code
        ├── 📄 main.jsx             # Entry point
        ├── 📄 App.jsx              # Main component
        ├── 📄 App.css              # Global styles
        ├── 📄 index.css            # Base styles
        ├── 📄 setupTests.js        # Test setup
        │
        ├── 📁 components/          # React components
        │   ├── 📁 layout/
        │   │   ├── 📄 Header.jsx
        │   │   ├── 📄 Header.css
        │   │   ├── 📄 DateSelector.jsx
        │   │   └── 📄 DateSelector.css
        │   │
        │   ├── 📁 meals/
        │   │   ├── 📄 MealForm.jsx
        │   │   ├── 📄 MealForm.css
        │   │   ├── 📄 MealList.jsx
        │   │   ├── 📄 MealList.css
        │   │   ├── 📄 MealItem.jsx
        │   │   ├── 📄 MealItem.css
        │   │   ├── 📄 EditMealModal.jsx
        │   │   └── 📄 EditMealModal.css
        │   │
        │   └── 📁 summary/
        │       ├── 📄 SummaryCards.jsx
        │       └── 📄 SummaryCards.css
        │
        ├── 📁 hooks/               # Custom hooks
        │   └── 📄 useMeals.js
        │
        ├── 📁 services/            # API services
        │   └── 📄 api.js
        │
        ├── 📁 utils/               # Utilities
        │   ├── 📄 constants.js
        │   └── 📄 dateUtils.js
        │
        └── 📁 __tests__/          # Test files
            ├── 📄 dateUtils.test.js
            ├── 📄 DateSelector.test.jsx
            ├── 📄 MealItem.test.jsx
            ├── 📄 MealList.test.jsx
            └── 📄 SummaryCards.test.jsx
```

## 🔄 Data Flow

### Creating a Meal

```
User Input (MealForm)
        ↓
handleCreateMeal (App.jsx)
        ↓
createMeal (useMeals hook)
        ↓
createMeal (API service)
        ↓
POST /api/v1/meals (Vite proxy)
        ↓
mealRoutes (Express)
        ↓
createMeal (Controller)
        ↓
validateMealData (Validator)
        ↓
create (Model)
        ↓
Response ← Server
        ↓
Update State ← Hook
        ↓
Re-render ← React
        ↓
Show Notification ← App
```

### Reading Meals (Daily Summary)

```
Date Change (DateSelector)
        ↓
useEffect trigger (useMeals)
        ↓
getDailySummary (API service)
        ↓
GET /api/v1/meals/summary/:date
        ↓
mealRoutes
        ↓
getDailySummary (Controller)
        ↓
getDailySummary (Model)
        ↓
Response with aggregated data
        ↓
Update summary & meals state
        ↓
Re-render components
```

## 🧩 Component Hierarchy

```
App
├── Header
├── DateSelector
├── SummaryCards
├── MealForm
├── MealList
│   └── MealItem (multiple)
└── EditMealModal
```

## 🔌 API Endpoints

### RESTful API Design

| Endpoint | Method | Description | Request Body | Response |
|----------|--------|-------------|--------------|----------|
| `/api/v1/meals` | GET | Get all meals | - | `{ success, count, data: [meals] }` |
| `/api/v1/meals/:id` | GET | Get meal by ID | - | `{ success, data: meal }` |
| `/api/v1/meals` | POST | Create meal | `{ name, calories, ... }` | `{ success, data: meal }` |
| `/api/v1/meals/:id` | PUT | Update meal | `{ name, calories, ... }` | `{ success, data: meal }` |
| `/api/v1/meals/:id` | DELETE | Delete meal | - | `204 No Content` |
| `/api/v1/meals/summary/:date` | GET | Daily summary | - | `{ success, data: summary }` |
| `/health` | GET | Health check | - | `{ success, message, timestamp }` |

## 🎯 Design Patterns

### Backend Patterns

1. **MVC (Model-View-Controller)**
   - Models: Data access layer
   - Views: JSON responses
   - Controllers: Business logic

2. **Middleware Pattern**
   - Request processing pipeline
   - Error handling
   - Logging

3. **Repository Pattern**
   - Data access abstraction
   - Easy to swap storage

4. **Singleton Pattern**
   - Model instance

### Frontend Patterns

1. **Component Composition**
   - Reusable UI components
   - Props-based communication

2. **Container/Presentational**
   - Smart components (App)
   - Dumb components (UI)

3. **Custom Hooks**
   - Logic reuse
   - State management

4. **Service Layer**
   - API abstraction
   - Error handling

## 🔒 Security Measures

### Backend
- ✅ Helmet - HTTP security headers
- ✅ CORS - Cross-origin control
- ✅ Input validation
- ✅ Error sanitization
- ✅ No sensitive data in responses

### Frontend
- ✅ PropTypes validation
- ✅ User confirmations
- ✅ Error boundaries
- ✅ XSS prevention (React escaping)

## 📊 State Management

### Frontend State

```javascript
App Component State:
├── selectedDate      (string)     # Current viewing date
├── editingMeal       (object)     # Meal being edited
└── notification      (object)     # Notification message

useMeals Hook State:
├── meals            (array)      # Meals for selected date
├── summary          (object)     # Daily totals
├── loading          (boolean)    # Loading state
└── error            (string)     # Error message
```

### Backend State

```javascript
MealModel (In-Memory):
├── meals            (array)      # All meals
└── nextId           (number)     # ID counter
```

## 🧪 Testing Strategy

### Backend Tests (29 tests)

**Unit Tests:**
- ✅ Controller functions
- ✅ Validation functions
- ✅ Model CRUD operations

**Integration Tests:**
- ✅ API endpoints
- ✅ Request/response handling
- ✅ Error cases

### Frontend Tests (25 tests)

**Unit Tests:**
- ✅ Utility functions
- ✅ Date operations

**Component Tests:**
- ✅ Rendering
- ✅ User interactions
- ✅ Props validation
- ✅ State changes

## 🚀 Performance Considerations

### Frontend
- React's virtual DOM diffing
- Component memoization ready
- Lazy loading ready
- Code splitting ready

### Backend
- Efficient array operations
- Minimal middleware stack
- Single responsibility functions
- Ready for database optimization

## 📈 Scalability Path

### Current → Production

1. **Database Integration**
   ```
   In-Memory → MongoDB/PostgreSQL
   - Add connection pool
   - Implement indexes
   - Add transactions
   ```

2. **Caching Layer**
   ```
   Add Redis
   - Cache daily summaries
   - Session management
   ```

3. **Authentication**
   ```
   Add JWT or OAuth
   - User model
   - Auth middleware
   - Protected routes
   ```

4. **Advanced Frontend**
   ```
   - State management (Zustand/Redux)
   - Route management (React Router)
   - Progressive Web App
   ```

## 🔧 Configuration

### Environment Variables

**Backend (.env):**
```env
PORT=5000
NODE_ENV=development
DATABASE_URL=mongodb://...  # Future
JWT_SECRET=...              # Future
```

**Frontend:**
```javascript
// vite.config.js
server: {
  port: 3000,
  proxy: {
    '/api': 'http://localhost:5000'
  }
}
```

## 📚 Technology Stack Summary

### Backend
- **Runtime:** Node.js 18+
- **Framework:** Express.js 4
- **Testing:** Jest + Supertest
- **Security:** Helmet, CORS
- **Logging:** Morgan

### Frontend
- **Library:** React 19
- **Build Tool:** Vite 5
- **Testing:** Vitest + Testing Library
- **Styling:** CSS3 (Grid, Flexbox)
- **Type Checking:** PropTypes

### Development Tools
- **Package Manager:** npm
- **Version Control:** Git
- **Code Quality:** ESLint
- **Module System:** ES6 Modules

## 🎓 Best Practices Applied

✅ **Clean Code**
- Descriptive naming
- Single responsibility
- DRY principle
- Comments for complex logic

✅ **Architecture**
- Separation of concerns
- Layered structure
- Loose coupling
- High cohesion

✅ **Testing**
- High coverage
- Unit + Integration tests
- Meaningful test names
- Edge case handling

✅ **Documentation**
- README files
- Code comments
- API documentation
- Architecture docs

✅ **Version Control**
- .gitignore files
- Meaningful structure
- Separate concerns

---

**Built with best practices and scalability in mind 🏗️**
