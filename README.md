# 🥗 Diet Tracker - Professional Full-Stack Application

A modern, production-ready full-stack application for tracking meals, calories, and macronutrients. Built with **Express.js** backend and **React** frontend, following industry best practices with comprehensive test coverage.

## ✨ Features

### 📊 Core Functionality
- **Daily Summary Dashboard** - Real-time tracking of calories, protein, carbs, and fats
- **CRUD Operations** - Full create, read, update, and delete functionality for meals
- **Date Navigation** - Browse meals across different days with intuitive controls
- **Meal Categories** - Organize meals by type (breakfast, lunch, dinner, snack)
- **Responsive Design** - Beautiful UI that works on all devices

### 🏗️ Architecture
- **Separation of Concerns** - Clean backend/frontend separation
- **MVC Pattern** - Proper Model-View-Controller architecture
- **Component-Based** - Reusable React components with proper prop validation
- **RESTful API** - Well-structured API endpoints following REST principles
- **Comprehensive Testing** - Both frontend and backend test suites

## 🛠️ Tech Stack

### Backend
- **Node.js** - Runtime environment
- **Express.js** - Web framework
- **ES Modules** - Modern JavaScript module system
- **Jest** - Testing framework
- **Supertest** - HTTP assertion library
- **Helmet** - Security middleware
- **Morgan** - HTTP request logger

### Frontend
- **React 19** - UI library
- **Vite** - Build tool and dev server
- **Vitest** - Testing framework
- **React Testing Library** - Component testing
- **CSS3** - Modern styling with Grid and Flexbox

## 📁 Project Structure

```
dietapp/
├── backend/                    # Backend API
│   ├── src/
│   │   ├── config/            # Configuration constants
│   │   ├── controllers/       # Business logic
│   │   ├── models/            # Data models
│   │   ├── routes/            # API routes
│   │   ├── middleware/        # Custom middleware
│   │   ├── utils/             # Utility functions
│   │   ├── app.js             # Express app setup
│   │   └── server.js          # Server entry point
│   ├── tests/                 # Backend tests
│   └── package.json
│
├── frontend/                   # React frontend
│   ├── src/
│   │   ├── components/        # React components
│   │   │   ├── layout/       # Layout components
│   │   │   ├── meals/        # Meal-related components
│   │   │   └── summary/      # Summary components
│   │   ├── hooks/             # Custom React hooks
│   │   ├── services/          # API service layer
│   │   ├── utils/             # Utility functions
│   │   ├── __tests__/         # Frontend tests
│   │   ├── App.jsx            # Main App component
│   │   └── main.jsx           # Entry point
│   ├── public/
│   ├── vite.config.js         # Vite configuration
│   └── package.json
│
└── README.md                   # This file
```

## 🚀 Getting Started

### Prerequisites
- Node.js (v18 or higher)
- npm or yarn

### Installation

1. **Clone the repository**
```bash
git clone <your-repo-url>
cd dietapp
```

2. **Install Backend Dependencies**
```bash
cd backend
npm install
```

3. **Install Frontend Dependencies**
```bash
cd ../frontend
npm install
```

### Running the Application

#### Development Mode

**Terminal 1 - Start Backend:**
```bash
cd backend
npm run dev
# Backend runs on http://localhost:5000
```

**Terminal 2 - Start Frontend:**
```bash
cd frontend
npm run dev
# Frontend runs on http://localhost:3000
```

Open [http://localhost:3000](http://localhost:3000) in your browser.

#### Production Mode

**Backend:**
```bash
cd backend
npm start
```

**Frontend:**
```bash
cd frontend
npm run build
npm run preview
```

## 🧪 Testing

### Backend Tests

```bash
cd backend

# Run all tests
npm test

# Run with coverage
npm run test:coverage

# Watch mode
npm run test:watch
```

### Frontend Tests

```bash
cd frontend

# Run all tests
npm test

# Run with coverage
npm run test:coverage

# Run with UI
npm run test:ui
```

## 📡 API Documentation

### Base URL
```
http://localhost:5000/api/v1
```

### Endpoints

#### Meals

| Method | Endpoint | Description |
|--------|----------|-------------|
| GET | `/meals` | Get all meals |
| GET | `/meals/:id` | Get meal by ID |
| POST | `/meals` | Create new meal |
| PUT | `/meals/:id` | Update meal |
| DELETE | `/meals/:id` | Delete meal |
| GET | `/meals/summary/:date` | Get daily summary |

### Request/Response Examples

**Create Meal:**
```bash
POST /api/v1/meals
Content-Type: application/json

{
  "name": "Chicken Salad",
  "calories": 350,
  "protein": 30,
  "carbs": 20,
  "fats": 15,
  "mealType": "lunch",
  "date": "2024-01-15"
}
```

**Response:**
```json
{
  "success": true,
  "data": {
    "id": 1,
    "name": "Chicken Salad",
    "calories": 350,
    "protein": 30,
    "carbs": 20,
    "fats": 15,
    "mealType": "lunch",
    "date": "2024-01-15",
    "createdAt": "2024-01-15T10:30:00.000Z",
    "updatedAt": "2024-01-15T10:30:00.000Z"
  }
}
```

**Get Daily Summary:**
```bash
GET /api/v1/meals/summary/2024-01-15
```

**Response:**
```json
{
  "success": true,
  "data": {
    "date": "2024-01-15",
    "totalCalories": 1500,
    "totalProtein": 100,
    "totalCarbs": 150,
    "totalFats": 50,
    "mealCount": 4,
    "meals": [...]
  }
}
```

## 🎨 Component Architecture

### Key Components

- **`App.jsx`** - Main application container with state management
- **`Header`** - Application header
- **`DateSelector`** - Date navigation controls
- **`SummaryCards`** - Daily nutrition summary display
- **`MealForm`** - Form for adding new meals
- **`MealList`** - List container for meals
- **`MealItem`** - Individual meal display
- **`EditMealModal`** - Modal for editing meals

### Custom Hooks

- **`useMeals`** - Manages meal data, API calls, and state

### Services

- **`api.js`** - Centralized API service with error handling

## 🔒 Security Features

- **Helmet** - Sets security HTTP headers
- **CORS** - Configurable cross-origin resource sharing
- **Input Validation** - Server-side validation for all inputs
- **Error Handling** - Proper error handling and user feedback

## 🎯 Best Practices Implemented

### Backend
✅ MVC architecture  
✅ Separation of concerns  
✅ RESTful API design  
✅ Middleware pattern  
✅ Error handling middleware  
✅ Input validation  
✅ Comprehensive unit tests  
✅ JSDoc documentation  

### Frontend
✅ Component-based architecture  
✅ Custom hooks for logic reuse  
✅ PropTypes validation  
✅ Service layer abstraction  
✅ Responsive design  
✅ Accessibility considerations  
✅ Comprehensive component tests  
✅ CSS modularity  

## 🔧 Configuration

### Backend Environment Variables

Create a `.env` file in the `backend` directory:

```env
PORT=5000
NODE_ENV=development
```

### Frontend Proxy

The frontend is configured to proxy API requests to the backend in development mode (see `vite.config.js`).

## 📊 Code Coverage

Both frontend and backend have comprehensive test coverage:

- Backend: Controllers, Models, Validators, Routes
- Frontend: Components, Hooks, Utilities

Run coverage reports:
```bash
# Backend
cd backend && npm run test:coverage

# Frontend
cd frontend && npm run test:coverage
```

## 🚧 Future Enhancements

- [ ] Database integration (MongoDB/PostgreSQL)
- [ ] User authentication and authorization
- [ ] Multi-user support
- [ ] Data export (CSV/PDF)
- [ ] Charts and visualizations
- [ ] Weekly/Monthly statistics
- [ ] Meal templates and favorites
- [ ] Food database integration
- [ ] Barcode scanning
- [ ] Progressive Web App (PWA)

## 📝 Development Guidelines

### Code Style
- Use ES6+ features
- Follow consistent naming conventions
- Write descriptive comments for complex logic
- Keep functions small and focused

### Git Workflow
- Write clear commit messages
- Create feature branches
- Submit pull requests for review

### Testing
- Write tests for new features
- Maintain test coverage above 70%
- Test edge cases

## 📄 License

MIT

## 🤝 Contributing

Contributions are welcome! Please follow these steps:

1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Write/update tests
5. Submit a pull request

## 👨‍💻 Author

Built with ❤️ using modern web technologies

---

**Happy Tracking! 🥗**
