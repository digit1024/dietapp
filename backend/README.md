# Backend API - Diet Tracker

Professional Express.js REST API with MVC architecture, comprehensive testing, and production-ready features.

## 🏗️ Architecture

### MVC Pattern

```
src/
├── config/          # Application configuration
├── controllers/     # Request handlers (Controller)
├── models/          # Data models (Model)
├── routes/          # Route definitions
├── middleware/      # Custom middleware
├── utils/           # Helper functions
├── app.js           # Express app setup
└── server.js        # Server entry point
```

### Key Principles

- **Separation of Concerns** - Each layer has a single responsibility
- **Dependency Injection** - Easy to test and modify
- **Error Handling** - Centralized error handling middleware
- **Validation** - Input validation before processing
- **Logging** - Request/response logging

## 🚀 Quick Start

```bash
# Install dependencies
npm install

# Development with auto-reload
npm run dev

# Production
npm start

# Run tests
npm test

# Run tests with coverage
npm run test:coverage
```

## 📁 File Structure

### Controllers (`src/controllers/`)
Handle business logic and orchestrate model operations.

Example: `mealController.js`
- `getAllMeals` - Fetch all meals
- `getMealById` - Fetch single meal
- `createMeal` - Create new meal
- `updateMeal` - Update existing meal
- `deleteMeal` - Delete meal
- `getDailySummary` - Get daily statistics

### Models (`src/models/`)
Define data structures and database operations.

Example: `Meal.js`
- CRUD operations
- Data validation
- Business logic

### Routes (`src/routes/`)
Define API endpoints and map to controllers.

Example: `mealRoutes.js`
```javascript
GET    /api/v1/meals
GET    /api/v1/meals/:id
POST   /api/v1/meals
PUT    /api/v1/meals/:id
DELETE /api/v1/meals/:id
GET    /api/v1/meals/summary/:date
```

### Middleware (`src/middleware/`)
- `errorHandler.js` - Global error handling
- `logger.js` - Request logging

### Utils (`src/utils/`)
- `validators.js` - Input validation functions

## 🧪 Testing

### Test Structure

```
tests/
├── meal.test.js        # Meal API endpoint tests
└── validators.test.js  # Validation function tests
```

### Running Tests

```bash
# Run all tests
npm test

# Watch mode
npm run test:watch

# Coverage report
npm run test:coverage
```

### Test Coverage

Current coverage targets:
- Branches: 70%
- Functions: 70%
- Lines: 70%
- Statements: 70%

## 🔒 Security

### Implemented Features

- **Helmet** - Security headers
- **CORS** - Cross-origin resource sharing
- **Input Validation** - Prevent malicious data
- **Error Sanitization** - No sensitive data in responses

### Environment Variables

```env
PORT=5000
NODE_ENV=development
```

## 📊 API Response Format

### Success Response
```json
{
  "success": true,
  "data": { ... }
}
```

### Error Response
```json
{
  "success": false,
  "error": "Error message"
}
```

## 🛠️ Development

### Adding New Endpoints

1. Create/update model in `src/models/`
2. Create controller in `src/controllers/`
3. Create route in `src/routes/`
4. Add validation in `src/utils/validators.js`
5. Write tests in `tests/`
6. Update documentation

### Code Style

- Use ES6+ modules
- Async/await for asynchronous operations
- JSDoc comments for functions
- Meaningful variable names
- Keep functions small and focused

## 🔄 Migration to Database

Currently using in-memory storage. To migrate to a database:

1. **Choose database** (MongoDB, PostgreSQL, etc.)
2. **Install driver**
   ```bash
   npm install mongoose  # For MongoDB
   # or
   npm install pg        # For PostgreSQL
   ```
3. **Update models** in `src/models/`
4. **Add connection** in `src/config/`
5. **Update tests** with test database

## 📝 Logging

Using Morgan for HTTP request logging:
- Development: 'dev' format (colored)
- Production: 'combined' format (detailed)

## 🐛 Debugging

```bash
# Enable debug logging
DEBUG=* npm run dev

# Node inspector
node --inspect src/server.js
```

## 📈 Performance

### Current Features
- In-memory data store (fast but not persistent)
- Efficient array operations
- Minimal middleware stack

### Production Recommendations
- Use database with indexes
- Implement caching (Redis)
- Add rate limiting
- Enable compression
- Use clustering for multi-core

## 🔗 Dependencies

### Production
- `express` - Web framework
- `cors` - CORS middleware
- `helmet` - Security middleware
- `morgan` - HTTP logger
- `dotenv` - Environment variables

### Development
- `nodemon` - Auto-reload
- `jest` - Testing framework
- `supertest` - HTTP testing

## 📚 Additional Resources

- [Express.js Documentation](https://expressjs.com/)
- [Jest Documentation](https://jestjs.io/)
- [REST API Best Practices](https://restfulapi.net/)

---

Built with Node.js and Express.js
